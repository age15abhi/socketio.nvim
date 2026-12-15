local H = dofile("tests/harness.lua")

local config = require("socketio.config")
local json = require("socketio.json")
local ndjson = require("socketio.ndjson")
local profiles = require("socketio.profiles")
local state = require("socketio.state")
local sio = require("socketio")

local function make_tmp_dir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  return dir
end

local function write_text(path, text)
  local ok, err = pcall(vim.fn.writefile, vim.split(text, "\n", { plain = true }), path)
  if not ok then
    error("failed to write " .. path .. ": " .. tostring(err))
  end
end

local function cleanup_dir(dir)
  if dir and dir ~= "" then
    pcall(vim.fn.delete, dir, "rf")
  end
end

local saved_env = {}
local function set_env(name, value)
  if saved_env[name] == nil then
    saved_env[name] = vim.env[name] == nil and vim.NIL or vim.env[name]
  end
  vim.env[name] = value
end
local function restore_env()
  for name, value in pairs(saved_env) do
    if value == vim.NIL then
      vim.env[name] = nil
    else
      vim.env[name] = value
    end
  end
end

H.suite("config")

H.test("defaults are sensible", function()
  config.reset()
  local c = config.get()
  H.eq(c.url, "http://localhost:3000")
  H.eq(c.namespace, "/")
  H.eq(c.path, "/socket.io")
  H.eq(c.transports, { "websocket" })
  H.eq(c.reconnection, true)
  H.eq(c.ack_timeout, 5000)
  H.eq(c.on_any, true)
  H.eq(c.log_limit, 1000)
  H.eq(c.history_limit, 100)
  H.eq(c.profiles.project_file, ".socketio.json")
  H.eq(c.profiles.user_file, "~/.socketio.json")
  H.eq(c.bridge.node, "node")
  local resolved = config.resolve_bridge()
  H.ok(resolved.script:match("bridge/index%.js$"), "bridge script should auto-resolve")
  H.ok(vim.fn.filereadable(resolved.script) == 1, "resolved bridge script must exist")
  H.ok(resolved.cwd:match("bridge$"), "bridge cwd should be the bridge directory")
end)

H.test("setup merges nested options over defaults", function()
  config.reset()
  config.setup({
    url = "http://example.test:4000",
    ack_timeout = 1234,
    transports = { "polling", "websocket" },
    extraHeaders = { Authorization = "Bearer abc" },
    ui = { border = "single" },
    bridge = { node = "node-custom" },
  })
  local c = config.get()
  H.eq(c.url, "http://example.test:4000")
  H.eq(c.ack_timeout, 1234)
  H.eq(c.transports, { "polling", "websocket" }, "lists should replace, not concatenate")
  H.eq(c.extra_headers, { Authorization = "Bearer abc" })
  H.eq(c.ui.border, "single")
  H.eq(c.ui.emitter_ratio, 0.42, "unspecified nested defaults must survive")
  H.eq(c.bridge.node, "node-custom")
  H.eq(c.bridge.startup_timeout, 5000, "unspecified bridge defaults must survive")
  H.eq(c.profiles.project_file, ".socketio.json")
  H.eq(c.namespace, "/")
end)

H.test("camelCase aliases normalize", function()
  config.reset()
  config.setup({
    onAny = false,
    ackTimeout = 777,
    extraHeaders = { X = "1" },
    defaultProfile = "local",
    reconnectionAttempts = 4,
    profiles = { projectFile = "custom.json" },
  })
  local c = config.get()
  H.eq(c.on_any, false)
  H.eq(c.ack_timeout, 777)
  H.eq(c.extra_headers, { X = "1" })
  H.eq(c.default_profile, "local")
  H.eq(c.reconnection_attempts, 4)
  H.eq(c.profiles.project_file, "custom.json")
end)

H.test("deep_merge is recursive and list-replacing", function()
  local merged = config.deep_merge(
    { a = { b = 1, c = 2 }, list = { 1, 2, 3 }, keep = "yes" },
    { a = { c = 3, d = 4 }, list = { 9 } }
  )
  H.eq(merged.a, { b = 1, c = 3, d = 4 })
  H.eq(merged.list, { 9 })
  H.eq(merged.keep, "yes")
  config.reset()
  H.eq(config.get().url, "http://localhost:3000")
end)

H.suite("json validation and formatting")

H.test("valid JSON values are accepted", function()
  H.ok(json.validate('{"a":1}'))
  H.ok(json.validate(" [1, 2, 3] "))
  H.ok(json.validate('"hello"'))
  H.ok(json.validate("123"))
  H.ok(json.validate("1e5"))
  H.ok(json.validate("-2.5E-3"))
  H.ok(json.validate("true"))
  H.ok(json.validate("false"))
  H.ok(json.validate("null"))
  local ok, value = json.validate('{"text":"NaN inside a string"}')
  H.ok(ok)
  H.eq(value.text, "NaN inside a string")
end)

H.test("invalid JSON payloads are rejected", function()
  local cases = {
    "{bad",
    '{"a":}',
    "[1,2",
    "",
    "   ",
    "NaN",
    "Infinity",
    "undefined",
    "{'a':1}",
    '{"a":1} trailing',
  }
  for _, text in ipairs(cases) do
    local ok, _, err = json.validate(text)
    H.eq(ok, false, "expected rejection for: " .. text)
    H.ok(type(err) == "string" and err ~= "", "expected error message for: " .. text)
  end
  local ok_empty = json.validate("", { allow_empty = true })
  H.ok(ok_empty)
end)

H.test("pretty prints nested JSON with two-space indentation", function()
  local raw = '{"a":1,"b":[1,2,{"c":"x"}],"empty":{},"none":[]}'
  local pretty = json.pretty(raw)
  local expected = table.concat({
    "{",
    '  "a": 1,',
    '  "b": [',
    "    1,",
    "    2,",
    "    {",
    '      "c": "x"',
    "    }",
    "  ],",
    '  "empty": {},',
    '  "none": []',
    "}",
  }, "\n")
  H.eq(pretty, expected)
  H.eq(json.pretty("{}"), "{}")
  H.eq(json.pretty("[]"), "[]")
  H.eq(json.pretty("null"), "null")
  H.eq(json.pretty('"a,b:{c}"'), '"a,b:{c}"')
  H.eq(json.pretty("not json"), "not json")
end)

H.test("streaming compact preserves string whitespace and re-validates", function()
  H.eq(json.compact('{ "text" : "a  b\\n c" , "n" : 1 }'), '{"text":"a  b\\n c","n":1}')
  H.eq(json.compact('{\n  "a": [1, 2]\n}'), '{"a":[1,2]}')
  H.eq(json.compact('{"a":1}'), '{"a":1}')
  H.eq(json.compact("not json"), "not json")
end)

H.test("strict JSON rejects non-RFC numbers, escapes, controls, and trailing commas", function()
  local cases = {
    "01",
    "-01",
    "1.",
    ".5",
    "1e",
    "1e+",
    '"bad\\x20escape"',
    '"bad\\u12G4"',
    '"raw\ncontrol"',
    "[1,]",
    '{"a":1,}',
    '{"a" 1}',
    '{"a":1 "b":2}',
    "[1 2]",
    "tru",
    "+1",
    string.rep("[", 520) .. string.rep("]", 520),
  }
  for _, text in ipairs(cases) do
    local ok, _, err = json.validate(text)
    H.eq(ok, false, "expected strict rejection for: " .. text:sub(1, 40))
    H.ok(type(err) == "string" and err ~= "", "expected validation error for: " .. text:sub(1, 40))
  end
  H.ok(json.validate("0"), "zero is valid")
  H.ok(json.validate("-0.25e+2"), "signed decimal exponent is valid")
  H.ok(json.validate('"\\u00e9\\/\\b\\f\\n\\r\\t"'), "valid escapes are accepted")
  H.ok(json.validate("[0,1,-1,2.5e10]"), "number array is valid")
end)

H.suite("ndjson line buffering")

H.test("reassembles split chunks and multiple packets per chunk", function()
  local lines = {}
  local reader = ndjson.new_line_reader(function(line)
    lines[#lines + 1] = line
  end)
  reader:feed('{"type":"a",')
  reader:feed('"n":1}\n{"type":"b"}\n{"ty')
  H.eq(#lines, 2)
  H.eq(ndjson.decode(lines[1]).type, "a")
  H.eq(ndjson.decode(lines[2]).type, "b")
  reader:feed('pe":"c","text":"line1\\nline2"}\r\n')
  H.eq(#lines, 3)
  local decoded = ndjson.decode(lines[3])
  H.eq(decoded.type, "c")
  H.eq(decoded.text, "line1\nline2")
  H.eq(reader:pending(), "")
end)

H.test("ignores empty lines, flushes trailing data, resets", function()
  local lines = {}
  local reader = ndjson.new_line_reader(function(line)
    lines[#lines + 1] = line
  end)
  reader:feed("\n\n{\"x\":1}\n\r\n")
  H.eq(#lines, 1)
  reader:feed('{"partial":true}')
  H.eq(#lines, 1)
  reader:flush()
  H.eq(#lines, 2)
  H.eq(ndjson.decode(lines[2]).partial, true)
  reader:feed("leftover")
  reader:reset()
  H.eq(reader:pending(), "")
  reader:flush()
  H.eq(#lines, 2)
end)

H.test("handles UTF-8 split across chunk boundaries", function()
  local lines = {}
  local reader = ndjson.new_line_reader(function(line)
    lines[#lines + 1] = line
  end)
  local encoded = '{"text":"héllo ✓"}\n'
  local cut = encoded:find("é") + 1
  reader:feed(encoded:sub(1, cut))
  reader:feed(encoded:sub(cut + 1))
  H.eq(#lines, 1)
  H.eq(ndjson.decode(lines[1]).text, "héllo ✓")
end)

H.test("encode always yields a single line", function()
  local line = ndjson.encode({ type = "event", payload = "a\nb\r\nc" })
  H.ok(line ~= nil)
  H.eq(line:find("\n", 1, true), nil)
  H.eq(line:find("\r", 1, true), nil)
  local decoded = ndjson.decode(line)
  H.eq(decoded.payload, "a\nb\r\nc")
end)

H.suite("profiles")

H.test("loads user and project profiles, merges, and interpolates env", function()
  local dir = make_tmp_dir()
  local user_path = dir .. "/user.json"
  local project_path = dir .. "/project.json"
  set_env("UNIT_USER_TOKEN", "user-secret")
  set_env("UNIT_USER_HEADER", "user-header")
  set_env("UNIT_PROJECT_TOKEN", "project-secret")
  write_text(
    user_path,
    [[{
  "default_profile": "local",
  "profiles": {
    "local": {
      "url": "http://localhost:3000",
      "auth": { "token": "${UNIT_USER_TOKEN}" },
      "extraHeaders": { "X-User": "${UNIT_USER_HEADER}" }
    },
    "shared": { "url": "http://user.example", "namespace": "/user" }
  },
  "events": {
    "ping": { "event": "health:ping", "payload": { "v": 1 } },
    "user-event": { "event": "user:event" }
  }
}]]
  )
  write_text(
    project_path,
    [[{
  "default_profile": "project-default",
  "profiles": {
    "project-default": {
      "url": "http://127.0.0.1:4000",
      "namespace": "chat",
      "path": "socket.io",
      "auth": { "token": "${UNIT_PROJECT_TOKEN}" },
      "extraHeaders": { "X-Project": "yes" },
      "query": { "client": "nvim", "room": "dev" },
      "transports": ["polling", "websocket"],
      "reconnection": false,
      "reconnectionAttempts": 3,
      "reconnectionDelay": 250
    },
    "shared": { "url": "http://project.example", "namespace": "/chat" }
  },
  "events": {
    "chat": { "event": "chat:message", "payload": { "text": "hello" }, "ack": true },
    "ping": { "event": "health:ping", "payload": { "v": 2 } }
  }
}]]
  )
  config.setup({
    profiles = { user_file = user_path, project_file = project_path, search_parents = false },
  })
  local result = profiles.load()
  H.eq(result.errors, {})
  H.eq(result.missing_env, {})
  H.eq(vim.fs.normalize(result.files.user), vim.fs.normalize(vim.fn.fnamemodify(user_path, ":p")))
  H.eq(vim.fs.normalize(result.files.project), vim.fs.normalize(vim.fn.fnamemodify(project_path, ":p")))
  H.eq(result.default_profile, "project-default")
  local local_profile = result.profiles["local"]
  H.eq(local_profile.url, "http://localhost:3000")
  H.eq(local_profile.auth.token, "user-secret")
  H.eq(local_profile.extra_headers["X-User"], "user-header")
  H.eq(local_profile._source, "user")
  H.eq(result.profiles.shared.url, "http://project.example", "project profile overrides user profile")
  H.eq(result.profiles.shared.namespace, "/chat")
  local pd = result.profiles["project-default"]
  H.eq(pd.url, "http://127.0.0.1:4000")
  H.eq(pd.namespace, "/chat")
  H.eq(pd.path, "/socket.io")
  H.eq(pd.auth.token, "project-secret")
  H.eq(pd.extra_headers, { ["X-Project"] = "yes" })
  H.eq(pd.query, { client = "nvim", room = "dev" })
  H.eq(pd.transports, { "polling", "websocket" })
  H.eq(pd.reconnection, false)
  H.eq(pd.reconnection_attempts, 3)
  H.eq(pd.reconnection_delay, 250)
  H.eq(pd._source, "project")
  H.eq(result.events.chat.event, "chat:message")
  H.eq(result.events.chat.ack, true)
  H.eq(json.decode(result.events.chat.payload_raw), { text = "hello" })
  H.eq(json.decode(result.events.ping.payload_raw), { v = 2 }, "project event template overrides user template")
  H.eq(result.events["user-event"].event, "user:event")
  H.eq(result.events["user-event"].payload_raw, nil)
  cleanup_dir(dir)
end)

H.test("reports missing env vars and substitutes empty strings", function()
  local dir = make_tmp_dir()
  local path = dir .. "/missing.json"
  set_env("UNIT_PRESENT", "ok")
  write_text(
    path,
    [[{
  "profiles": {
    "p": { "url": "http://x", "auth": { "token": "${UNIT_ABSENT_TOKEN}", "known": "${UNIT_PRESENT}" } }
  }
}]]
  )
  config.setup({ profiles = { user_file = dir .. "/none.json", project_file = path, search_parents = false } })
  local result = profiles.load()
  H.eq(result.profiles.p.auth.token, "")
  H.eq(result.profiles.p.auth.known, "ok")
  H.eq(result.missing_env, { "UNIT_ABSENT_TOKEN" })
  cleanup_dir(dir)
end)

H.test("handles invalid profile files without crashing", function()
  local dir = make_tmp_dir()
  local bad = dir .. "/bad.json"
  write_text(bad, "{ this is not json")
  config.setup({ profiles = { user_file = dir .. "/missing.json", project_file = bad, search_parents = false } })
  local result = profiles.load()
  H.ok(#result.errors >= 1, "expected a profile parse error")
  H.ok(result.errors[1]:find("Invalid JSON", 1, true), "error should mention invalid JSON")
  H.eq(result.profiles, {})
  write_text(bad, '{"profiles":{"x":"not-an-object"}}')
  local result2 = profiles.load()
  H.ok(#result2.errors >= 1)
  cleanup_dir(dir)
end)

H.test("supports saved event list form and payload_raw", function()
  local dir = make_tmp_dir()
  local path = dir .. "/events.json"
  write_text(
    path,
    [[{
  "events": [
    { "name": "listTpl", "event": "list:event", "payload": [1, 2], "ack": true },
    { "name": "rawTpl", "event": "raw:event", "payloadRaw": "{\"raw\":true}" },
    { "name": "bare", "event": "bare:event" }
  ]
}]]
  )
  config.setup({ profiles = { user_file = dir .. "/none.json", project_file = path, search_parents = false } })
  local result = profiles.load()
  H.eq(result.errors, {})
  H.eq(result.events.listTpl.event, "list:event")
  H.eq(result.events.listTpl.payload_raw, "[1,2]")
  H.eq(result.events.listTpl.ack, true)
  H.eq(result.events.rawTpl.payload_raw, '{"raw":true}')
  H.eq(result.events.bare.event, "bare:event")
  H.eq(result.events.bare.payload_raw, nil)
  cleanup_dir(dir)
end)

H.test("empty object payloads remain objects through interpolation", function()
  local dir = make_tmp_dir()
  local path = dir .. "/empty.json"
  write_text(
    path,
    [[{
  "profiles": {
    "p": { "url": "http://x", "auth": { "meta": {} } }
  },
  "events": {
    "empty": { "event": "empty", "payload": {}, "ack": true }
  }
}]]
  )
  config.setup({ profiles = { user_file = dir .. "/none.json", project_file = path, search_parents = false } })
  local result = profiles.load()
  H.eq(result.errors, {})
  H.eq(result.events.empty.payload_raw, "{}", "empty payload object must not serialize as []")
  H.eq(result.events.empty.ack, true)
  cleanup_dir(dir)
end)

H.test("finds a project .socketio.json in parent directories", function()
  local dir = make_tmp_dir()
  local nested = dir .. "/a/b/c"
  vim.fn.mkdir(nested, "p")
  write_text(
    dir .. "/.socketio.json",
    [[{ "profiles": { "found": { "url": "http://found.example" } } }]]
  )
  local original_cwd = vim.fn.getcwd()
  local ok, err = pcall(function()
    vim.fn.chdir(nested)
    config.setup({
      profiles = { user_file = dir .. "/none.json", project_file = ".socketio.json", search_parents = true },
    })
    local result = profiles.load()
    H.eq(result.profiles.found.url, "http://found.example")
    H.eq(vim.fs.normalize(result.files.project), vim.fs.normalize(vim.fn.fnamemodify(dir .. "/.socketio.json", ":p")))
  end)
  vim.fn.chdir(original_cwd)
  cleanup_dir(dir)
  if not ok then
    error(err)
  end
end)

H.suite("state store")

H.test("status transitions update fields and notify subscribers", function()
  config.setup({ listeners = { "preset" }, on_any = true, log_limit = 50, history_limit = 5 })
  state.reset()
  local notifications = 0
  local unsubscribe = state.subscribe(function()
    notifications = notifications + 1
  end)
  local s = state.get()
  H.eq(s.status, "disconnected")
  H.eq(s.listeners, { "preset" })
  H.eq(s.on_any, true)
  H.eq(s.socket_id, nil)

  state.set_status("connecting", { url = "http://x", namespace = "/chat" })
  H.eq(s.status, "connecting")
  H.eq(s.url, "http://x")
  H.eq(s.namespace, "/chat")
  H.eq(s.socket_id, nil)
  H.eq(s.last_error, nil)

  state.set_status("connected", { socket_id = "abc123", transport = "websocket" })
  H.eq(s.status, "connected")
  H.eq(s.socket_id, "abc123")
  H.eq(s.transport, "websocket")
  H.eq(s.last_error, nil)

  state.set_error("boom")
  H.eq(s.last_error, "boom")
  state.set_status("reconnecting", { error = "transport close" })
  H.eq(s.status, "reconnecting")
  H.eq(s.socket_id, nil)
  H.eq(s.transport, nil)
  H.eq(s.last_error, "transport close")

  state.set_status("connected", { socket_id = "def456", transport = "polling" })
  H.eq(s.status, "connected")
  H.eq(s.last_error, nil, "successful connect clears prior errors")
  H.eq(s.transport, "polling")

  state.set_status("disconnected", {})
  H.eq(s.status, "disconnected")
  H.eq(s.socket_id, nil)
  H.eq(s.transport, nil)
  H.eq(s.last_error, nil)

  state.set_status("disconnected", { error = "invalid token" })
  H.eq(s.last_error, "invalid token")
  state.set_status("connecting", {})
  H.eq(s.last_error, nil, "connecting clears stale errors")
  H.ok(notifications > 5, "subscribers should be notified")
  unsubscribe()
  local before = notifications
  state.set_on_any(false)
  H.eq(notifications, before, "unsubscribe stops notifications")
  H.eq(s.on_any, false)
  local ok_invalid = pcall(state.set_status, "bogus")
  H.eq(ok_invalid, false)
end)

H.test("listener bookkeeping preserves insertion order and dedupes", function()
  config.setup({ listeners = { "preset" } })
  state.reset()
  H.eq(state.get_listeners(), { "preset" })
  H.eq(state.has_listener("preset"), true)
  H.eq(state.add_listener("chat:message"), true)
  H.eq(state.add_listener("chat:message"), false)
  H.eq(state.add_listener("tick"), true)
  H.eq(state.get_listeners(), { "preset", "chat:message", "tick" })
  H.eq(state.remove_listener("chat:message"), true)
  H.eq(state.remove_listener("missing"), false)
  H.eq(state.get_listeners(), { "preset", "tick" })
  state.set_listeners({ "a", "b", "a", "", "c" })
  H.eq(state.get_listeners(), { "a", "b", "c" })
  H.eq(state.has_listener("b"), true)
  H.eq(state.has_listener("z"), false)
end)

H.test("event log formatting includes timestamp, badge, event and pretty payload", function()
  config.setup({ log_limit = 100 })
  state.reset()
  local ts = os.time({ year = 2026, month = 1, day = 2, hour = 3, min = 4, sec = 5 }) * 1000 + 678
  H.eq(state.format_time(ts), "03:04:05.678")
  local entry = state.add_log({
    dir = "IN",
    event = "chat:message",
    payload = '{"text":"hi","n":1}',
    ts = ts,
  })
  local lines, highlights = state.render_entry(entry)
  H.eq(lines[1], "03:04:05.678 IN  chat:message")
  H.eq(highlights[1], "SocketIOIn")
  H.eq(lines[2], "  {")
  H.eq(lines[3], '    "text": "hi",')
  H.eq(lines[4], '    "n": 1')
  H.eq(lines[5], "  }")
  H.eq(highlights[5], "SocketIOPayload")
  local formatted = state.format_entry(entry)
  H.contains(formatted, "03:04:05.678 IN  chat:message")
  H.contains(formatted, '"text": "hi"')

  local err = state.add_log({ dir = "ERR", event = "ack:ping", message = "ack timeout after 500ms", ts = ts })
  local err_lines = state.render_entry(err)
  H.eq(err_lines[1], "03:04:05.678 ERR ack:ping - ack timeout after 500ms")
  local sys = state.add_log({ dir = "SYS", message = "Connected (id=abc, transport=websocket)", ts = ts })
  H.eq(state.render_entry(sys)[1], "03:04:05.678 SYS Connected (id=abc, transport=websocket)")
  local out = state.add_log({ dir = "OUT", event = "echo", payload = '"hello"', ts = ts })
  H.eq(state.render_entry(out)[1], '03:04:05.678 OUT echo')
  H.contains(state.format_entry(out), '  "hello"')
  local ack = state.add_log({ dir = "ACK", event = "ack:ping", payload = '{"ok":true}', ts = ts })
  H.eq(state.render_entry(ack)[1], "03:04:05.678 ACK ack:ping")
  local ack_latency = state.add_log({
    dir = "ACK",
    event = "ack:ping",
    payload = '{"ok":true}',
    ts = ts,
    meta = { latency_ms = 12 },
  })
  H.eq(state.render_entry(ack_latency)[1], "03:04:05.678 ACK ack:ping (12ms)")
  H.eq(state.DIR_HL.ACK, "SocketIOAck")
  H.eq(state.DIR_HL.ERR, "SocketIOErr")
  H.eq(state.DIR_HL.OUT, "SocketIOOut")
  H.eq(state.DIR_HL.SYS, "SocketIOSys")
end)

H.test("log filtering, rendering, clearing, and limit trimming", function()
  config.setup({ log_limit = 100 })
  state.reset()
  local in_entry = state.add_log({ dir = "IN", event = "chat:message", payload = '{"text":"hi"}' })
  local out_entry = state.add_log({ dir = "OUT", event = "chat:message", payload = '{"text":"yo"}' })
  local ack_entry = state.add_log({ dir = "ACK", event = "chat:message", payload = '{"ok":true}' })
  local err_entry = state.add_log({ dir = "ERR", event = "other:event", message = "not connected" })
  local sys_entry = state.add_log({ dir = "SYS", message = "Connected" })

  H.eq(#state.get_logs(), 5)
  H.eq(state.get_logs({ filter = "" }), { in_entry, out_entry, ack_entry, err_entry, sys_entry })
  H.eq(state.get_logs({ filter = "chat" }), { in_entry, out_entry, ack_entry })
  H.eq(state.get_logs({ filter = "CHAT:MESSAGE" }), { in_entry, out_entry, ack_entry })
  H.eq(state.get_logs({ filter = "other" }), { err_entry })
  H.eq(state.get_logs({ filter = "zzz" }), {})
  local lines, highlights, row_entries, entries = state.render_log("chat")
  H.eq(#entries, 3)
  H.eq(#row_entries, #lines)
  H.eq(row_entries[1], in_entry)
  H.eq(highlights[1], "SocketIOIn")
  H.eq(row_entries[#row_entries], ack_entry)
  H.eq(highlights[#highlights], "SocketIOPayload")

  state.clear_logs()
  H.eq(#state.get_logs(), 0)

  config.setup({ log_limit = 3 })
  state.reset()
  for index = 1, 5 do
    state.add_log({ dir = "SYS", message = "entry " .. index })
  end
  local limited = state.get_logs()
  H.eq(#limited, 3)
  H.eq(limited[1].message, "entry 3")
  H.eq(limited[3].message, "entry 5")
  H.eq(limited[3].id, 5)
end)

H.test("history and saved events are bounded and sorted", function()
  config.setup({ history_limit = 2 })
  state.reset()
  H.eq(state.add_history({ event = "a", payload = "1" }).event, "a")
  state.add_history({ event = "b", payload = "2", ack = true })
  state.add_history({ event = "c", payload = "3" })
  local history = state.get_history()
  H.eq(#history, 2)
  H.eq(history[1].event, "b")
  H.eq(history[1].ack, true)
  H.eq(history[2].event, "c")
  H.eq(state.last_history().event, "c")
  H.eq(state.add_history({ event = "" }), nil)
  state.set_saved_events({ zeta = { event = "z" }, alpha = { event = "a" } })
  H.eq(state.saved_event_names(), { "alpha", "zeta" })
  H.eq(state.get_saved_events().alpha.event, "a")
end)

H.test("history persists to the configured file and reloads on reset", function()
  local dir = make_tmp_dir()
  local path = dir .. "/history.json"
  config.setup({ history_file = path, history_limit = 2 })
  state.reset()
  H.eq(state.get_history(), {})
  state.add_history({ event = "a", payload = "1" })
  state.add_history({ event = "b", payload = "2", ack = true })
  H.eq(vim.fn.filereadable(path), 1, "history file should be written")
  state.reset()
  local loaded = state.get_history()
  H.eq(#loaded, 2)
  H.eq(loaded[1].event, "a")
  H.eq(loaded[2].event, "b")
  H.eq(loaded[2].payload, "2")
  H.eq(loaded[2].ack, true)
  H.ok(type(loaded[2].ts) == "number")

  state.add_history({ event = "c", payload = "3" })
  state.reset()
  loaded = state.get_history()
  H.eq(#loaded, 2)
  H.eq(loaded[1].event, "b")
  H.eq(loaded[2].event, "c")

  state.clear_history()
  state.reset()
  H.eq(state.get_history(), {}, "cleared history should persist")

  state.add_history({ event = "d" })
  config.setup({ history_file = false })
  state.reset()
  H.eq(state.get_history(), {}, "history_file=false disables loading")
  state.add_history({ event = "e" })
  state.reset()
  H.eq(state.get_history(), {}, "history_file=false disables saving")
  config.reset()
  cleanup_dir(dir)
  state.reset()
end)

H.test("state.reset restores defaults from config", function()
  config.setup({ url = "http://abc", namespace = "/chat", on_any = false, listeners = {} })
  state.reset()
  local s = state.get()
  H.eq(s.url, "http://abc")
  H.eq(s.namespace, "/chat")
  H.eq(s.on_any, false)
  H.eq(s.status, "disconnected")
  H.eq(s.logs, {})
end)

H.suite("init validation and option resolution")

H.test("invalid emit payloads are rejected without starting a bridge", function()
  local dir = make_tmp_dir()
  config.reset()
  sio.setup({
    url = "http://127.0.0.1:9",
    profiles = { user_file = dir .. "/none.json", project_file = dir .. "/none.json", search_parents = false },
  })
  state.clear_logs()
  local id, err = sio.emit("chat:message", "{definitely not json")
  H.eq(id, nil)
  H.ok(type(err) == "string" and err:find("Invalid JSON", 1, true), "error should mention invalid JSON: " .. tostring(err))
  local err_logs = {}
  for _, entry in ipairs(state.get_logs()) do
    if entry.dir == "ERR" then
      err_logs[#err_logs + 1] = entry
    end
  end
  H.eq(#err_logs, 1)
  H.eq(err_logs[1].event, "chat:message")
  H.contains(err_logs[1].message, "Invalid JSON")
  H.eq(sio._debug().session_pid, nil)
  H.eq(state.get().status, "disconnected")

  local ack_id, ack_err = sio.emit("chat:message", "[1,2", { ack = true })
  H.eq(ack_id, nil)
  H.contains(ack_err, "Invalid JSON")

  local empty_id, empty_err = sio.emit("   ", "{}")
  H.eq(empty_id, nil)
  H.contains(empty_err, "Event name")

  local disconnected_id, disconnected_err = sio.emit("chat:message", '{"valid":true}')
  H.eq(disconnected_id, nil)
  H.contains(disconnected_err, "Not connected")

  local listen_ok, listen_err = sio.listen("")
  H.eq(listen_ok, nil)
  H.contains(listen_err, "Event name")
  local unlisten_ok, unlisten_err = sio.unlisten("  ")
  H.eq(unlisten_ok, nil)
  H.contains(unlisten_err, "Event name")
  cleanup_dir(dir)
end)

H.test("connect options resolve profiles, URLs, and tables", function()
  local dir = make_tmp_dir()
  local project_path = dir .. "/project.json"
  set_env("UNIT_CONNECT_TOKEN", "connect-secret")
  write_text(
    project_path,
    [[{
  "default_profile": "local",
  "profiles": {
    "local": {
      "url": "http://localhost:3000",
      "namespace": "chat",
      "auth": { "token": "${UNIT_CONNECT_TOKEN}" },
      "transports": ["polling", "websocket"],
      "reconnection": false
    }
  }
}]]
  )
  config.reset()
  sio.setup({
    url = "http://fallback:1234",
    profiles = { user_file = dir .. "/none.json", project_file = project_path, search_parents = false },
  })
  local opts, err = sio._resolve_connect_options(nil)
  H.eq(err, nil)
  H.eq(opts.profile, "local")
  H.eq(opts.url, "http://localhost:3000")
  H.eq(opts.namespace, "/chat")
  H.eq(opts.auth.token, "connect-secret")
  H.eq(opts.transports, { "polling", "websocket" })
  H.eq(opts.reconnection, false)
  H.eq(opts.path, "/socket.io")

  local url_opts, url_err = sio._resolve_connect_options("http://127.0.0.1:5555")
  H.eq(url_err, nil)
  H.eq(url_opts.url, "http://127.0.0.1:5555")
  H.eq(url_opts.profile, nil)
  H.eq(url_opts.namespace, "/")
  H.eq(url_opts.auth, {})

  local table_opts, table_err = sio._resolve_connect_options({
    profile = "local",
    url = "http://override:9999",
    namespace = "admin",
    auth = { token = "override" },
    listeners = { "a", "b" },
    onAny = false,
  })
  H.eq(table_err, nil)
  H.eq(table_opts.profile, "local")
  H.eq(table_opts.url, "http://override:9999")
  H.eq(table_opts.namespace, "/admin")
  H.eq(table_opts.auth, { token = "override" })
  H.eq(table_opts.listeners, { "a", "b" })
  H.eq(table_opts.on_any, false)

  local bad, bad_err = sio._resolve_connect_options("nonexistent-profile")
  H.eq(bad, nil)
  H.contains(bad_err, "Unknown profile")
  H.eq(sio.complete_profiles("lo"), { "local" })
  cleanup_dir(dir)
end)

H.test("URL detection accepts common endpoints and endpoint_label avoids doubled namespaces", function()
  local dir = make_tmp_dir()
  config.reset()
  sio.setup({
    url = "http://fallback:1234",
    profiles = { user_file = dir .. "/none.json", project_file = dir .. "/none.json", search_parents = false },
  })
  for _, target in ipairs({
    "http://example.test:4000",
    "https://example.test",
    "ws://example.test:4000",
    "localhost",
    "localhost:3000",
    "localhost/path",
    "LOCALHOST:3000",
    "[::1]:3000",
    ":3000",
    "127.0.0.1:3001",
    "example.test:4000",
  }) do
    local opts, err = sio._resolve_connect_options(target)
    H.eq(err, nil, "expected URL detection for: " .. target)
    H.ok(opts ~= nil and opts.url ~= "", "URL options should resolve for: " .. target)
  end
  local bad, bad_err = sio._resolve_connect_options("not-a-profile")
  H.eq(bad, nil)
  H.contains(bad_err, "Unknown profile")

  H.eq(config.endpoint_label("http://example.test/chat", "/chat"), "http://example.test/chat")
  H.eq(config.endpoint_label("http://example.test", "/chat"), "http://example.test/chat")
  H.eq(config.endpoint_label("http://example.test/", "/chat"), "http://example.test/chat")
  H.eq(config.endpoint_label("http://example.test", "/"), "http://example.test")
  H.eq(config.endpoint_label("http://example.test/chat/", "chat"), "http://example.test/chat")

  local node = config.resolve_executable("node")
  H.ok(type(node) == "string" and node ~= "", "node should resolve via the shared resolver")
  H.eq(config.resolve_executable("socketio-definitely-missing-binary"), nil)

  config.setup({
    listeners = { "one", "two", "one", "" },
    on_any = false,
    profiles = { user_file = dir .. "/none.json", project_file = dir .. "/none.json", search_parents = false },
  })
  sio.setup({
    listeners = { "one", "two", "one", "" },
    on_any = false,
    profiles = { user_file = dir .. "/none.json", project_file = dir .. "/none.json", search_parents = false },
  })
  local opts = sio._resolve_connect_options("http://example.test")
  H.eq(opts.listeners, { "one", "two" })
  H.eq(opts.on_any, false)
  cleanup_dir(dir)
end)

H.test("reload_profiles_and_notify logs errors and missing env variables", function()
  local dir = make_tmp_dir()
  local user_path = dir .. "/user.json"
  local project_path = dir .. "/project.json"
  set_env("UNIT_RELOAD_ABSENT", nil)
  write_text(
    user_path,
    [[{
  "profiles": {
    "p": { "url": "http://x", "auth": { "token": "${UNIT_RELOAD_ABSENT}" } }
  }
}]]
  )
  write_text(project_path, "{ broken json")
  sio.setup({
    profiles = { user_file = user_path, project_file = project_path, search_parents = false },
  })
  state.clear_logs()
  local notified = {}
  local original_notify = vim.notify
  vim.notify = function(message, level)
    notified[#notified + 1] = { message = tostring(message), level = level }
  end
  local ok, data = pcall(sio.reload_profiles_and_notify)
  vim.notify = original_notify
  H.ok(ok, "reload_profiles_and_notify should not throw: " .. tostring(data))
  H.ok(type(data) == "table")
  H.eq(data.missing_env, { "UNIT_RELOAD_ABSENT" })
  H.ok(#data.errors >= 1, "invalid project file should be reported")
  H.ok(#notified >= 1, "profile errors/missing env should notify")
  H.contains(notified[1].message, "Missing environment variables")
  H.contains(notified[1].message, "UNIT_RELOAD_ABSENT")
  local found_missing = false
  local found_error = false
  for _, entry in ipairs(state.get_logs()) do
    if entry.dir == "ERR" and entry.message then
      if entry.message:find("Missing environment variables", 1, true) then
        found_missing = true
      end
      if entry.message:find("Invalid JSON", 1, true) then
        found_error = true
      end
    end
  end
  H.ok(found_missing, "missing env should be logged")
  H.ok(found_error, "profile parse error should be logged")
  cleanup_dir(dir)
end)

H.suite("sio_file parser and statusline")

H.test("parses .sio files with variables, dividers, headers, and dynamic tokens", function()
  local sio_file = require("socketio.sio_file")
  set_env("UNIT_SIO_TOKEN", "sio-secret-99")
  local content = table.concat({
    "# top comment",
    "@url = http://127.0.0.1:4100",
    "@namespace = /chat",
    "@token = ${UNIT_SIO_TOKEN}",
    "@auth = { \"token\": \"{{token}}\" }",
    "@headers = { \"x-client\": \"sio\" }",
    "",
    "### Send message",
    "EMIT chat:message",
    "Timeout: 1200",
    "{",
    '  "ts": {{$timestamp}},',
    '  "id": "{{$uuid}}",',
    '  "text": "hello"',
    "}",
    "",
    "### Ack ping",
    "ACK ping",
    "Headers: { \"x-block\": \"yes\" }",
    "{ \"n\": {{$randomInt}} }",
    "",
    "### Listen event",
    "LISTEN server:event",
  }, "\n")

  local doc = sio_file.parse(content)
  H.eq(#doc.blocks, 3)
  H.eq(doc.vars.url, "http://127.0.0.1:4100")

  local b1 = sio_file.block_at_line(content, 11)
  H.eq(b1.title, "Send message")
  local r1, err1 = sio_file.resolve_block(b1, doc)
  H.eq(err1, nil)
  H.eq(r1.action, "emit")
  H.eq(r1.event, "chat:message")
  H.eq(r1.ack, false)
  H.eq(r1.timeout, 1200)
  H.eq(r1.connection.url, "http://127.0.0.1:4100")
  H.eq(r1.connection.namespace, "/chat")
  H.eq(r1.connection.auth, { token = "sio-secret-99" })
  H.eq(r1.connection.extra_headers, { ["x-client"] = "sio" })
  local ok_json, decoded_payload = json.validate(r1.payload)
  H.ok(ok_json, "resolved payload should be valid JSON: " .. tostring(r1.payload))
  H.ok(type(decoded_payload.ts) == "number")
  H.matches(decoded_payload.id, "^%x%x%x%x%x%x%x%x%-%x%x%x%x%-4%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$")

  local b2 = sio_file.block_at_line(content, 19)
  local r2, err2 = sio_file.resolve_block(b2, doc)
  H.eq(err2, nil)
  H.eq(r2.action, "ack")
  H.eq(r2.ack, true)
  H.eq(r2.connection.extra_headers, { ["x-block"] = "yes" })
  local ok_json2, d2 = json.validate(r2.payload)
  H.ok(ok_json2)
  H.ok(type(d2.n) == "number")

  local b3 = sio_file.block_at_line(content, 23)
  local r3, err3 = sio_file.resolve_block(b3, doc)
  H.eq(err3, nil)
  H.eq(r3.action, "listen")
  H.eq(r3.event, "server:event")
  H.eq(r3.payload, nil)
end)

H.test("parses single-block .sio file without ### dividers and builds auth from @token", function()
  local sio_file = require("socketio.sio_file")
  local content = table.concat({
    "@url = http://localhost:3000",
    "@token = quick-token",
    "",
    "EMIT echo",
    '{"ok":true}',
  }, "\n")
  local doc = sio_file.parse(content)
  H.eq(#doc.blocks, 1)
  local b, d = sio_file.block_at_line(content, 5)
  local r, err = sio_file.resolve_block(b, d)
  H.eq(err, nil)
  H.eq(r.action, "emit")
  H.eq(r.event, "echo")
  H.eq(r.connection.url, "http://localhost:3000")
  H.eq(r.connection.auth, { token = "quick-token" })
  H.eq(r.payload, '{"ok":true}')
end)

H.test("statusline formats disconnected, connecting, and connected states", function()
  local dir = make_tmp_dir()
  sio.setup({
    url = "http://localhost:3000",
    profiles = { user_file = dir .. "/none.json", project_file = dir .. "/none.json", search_parents = false },
  })
  H.eq(sio.statusline(), "SIO [DISCONNECTED]")
  H.eq(sio.statusline({ hide_disconnected = true }), "")
  state.set_status("connected", { url = "http://localhost:3000", namespace = "/chat", socket_id = "s1", transport = "websocket" })
  H.eq(sio.statusline(), "SIO [CONNECTED] http://localhost:3000/chat")
  state.set_status("disconnected", {})
  cleanup_dir(dir)
end)

restore_env()
H.finish("Unit tests")
