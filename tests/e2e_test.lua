local H = dofile("tests/harness.lua")

local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(source, ":p:h:h")
local server_script = root .. "/tests/e2e_server.js"
local token = "e2e-secret"

local original_cwd = vim.fn.getcwd()
local old_token = vim.env.SOCKETIO_E2E_TOKEN
local tmpdir = nil
local server_proc = nil
local server_port = nil
local server_pid = nil
local server_stdout_buf = ""
local server_stderr = ""
local server_exit = nil
local sio = nil
local ui = nil
local state = nil
local step_count = 0

local function fail(fmt, ...)
  error(string.format(fmt, ...), 2)
end

local function eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error((message or "equality assertion failed") .. "\n  expected: " .. vim.inspect(expected) .. "\n  actual:   " .. vim.inspect(actual), 2)
  end
end

local function ok(value, message)
  if not value then
    error(message or "expected truthy value", 2)
  end
  return value
end

local function contains(haystack, needle, message)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    error((message or "expected substring") .. "\n  haystack: " .. vim.inspect(haystack) .. "\n  needle:   " .. vim.inspect(needle), 2)
  end
end

local function not_contains(haystack, needle, message)
  if type(haystack) == "string" and haystack:find(needle, 1, true) then
    error((message or "expected substring to be absent") .. "\n  haystack: " .. vim.inspect(haystack) .. "\n  needle:   " .. vim.inspect(needle), 2)
  end
end

local function wait_for(predicate, label, timeout)
  local limit = timeout or 6000
  local result = vim.wait(limit, function()
    local ok_call, value = pcall(predicate)
    return ok_call and value == true
  end, 20)
  if result ~= true then
    fail("Timed out after %dms waiting for %s", limit, label)
  end
end

local function feed(keys)
  local encoded = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(encoded, "x", false)
end

local function pid_alive(pid)
  if not pid then
    return false
  end
  if vim.fn.has("win32") == 1 then
    local query = tostring(pid)
    local out = vim.fn.system({ "tasklist", "/FI", "PID eq " .. query, "/NH", "/FO", "CSV" })
    return vim.v.shell_error == 0 and out:find('"' .. query .. '"', 1, true) ~= nil
  end
  local ok_kill, err = pcall(vim.uv.kill, pid, 0)
  if ok_kill then
    return true
  end
  return not tostring(err):find("ESRCH", 1, true)
end

local function log_mark()
  return state.get().log_seq
end

local function logs_after(mark, predicate)
  local out = {}
  for _, entry in ipairs(state.get_logs()) do
    if entry.id > mark and (predicate == nil or predicate(entry)) then
      out[#out + 1] = entry
    end
  end
  return out
end

local function find_after(mark, predicate)
  for _, entry in ipairs(logs_after(mark, predicate)) do
    return entry
  end
  return nil
end

local function wait_after(mark, predicate, label, timeout)
  wait_for(function()
    return find_after(mark, predicate) ~= nil
  end, label, timeout)
  return find_after(mark, predicate)
end

local function header_text()
  local buf = ui.buffers().header
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return ""
  end
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, 1, false), "\n")
end

local function ui_log_text()
  local lines = ui._debug().rendered_lines
  return table.concat(lines, "\n")
end

local function buffer_log_text()
  local buf = ui.buffers().log
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return ""
  end
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
end

local function extmarks(buf, namespace)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return {}
  end
  local ns = vim.api.nvim_get_namespaces()[namespace]
  if not ns then
    return {}
  end
  return vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
end

local function keymaps_for(buf, mode)
  local maps = {}
  for _, item in ipairs(vim.api.nvim_buf_get_keymap(buf, mode)) do
    maps[item.lhs] = item
    maps[item.lhs:lower()] = item
  end
  return maps
end

local function write_file(path, text)
  local ok_write, err = pcall(vim.fn.writefile, vim.split(text, "\n", { plain = true }), path)
  if not ok_write then
    fail("failed to write %s: %s", path, tostring(err))
  end
end

local function start_server()
  vim.env.SOCKETIO_E2E_TOKEN = token
  local node = vim.fn.exepath("node")
  if node == "" then
    node = "node"
  end
  server_proc = vim.system({ node, server_script }, {
    cwd = root,
    stdin = true,
    stdout = function(_, data)
      if not data or data == "" then
        return
      end
      server_stdout_buf = server_stdout_buf .. data
      while true do
        local index = server_stdout_buf:find("\n", 1, true)
        if not index then
          break
        end
        local line = server_stdout_buf:sub(1, index - 1):gsub("\r$", "")
        server_stdout_buf = server_stdout_buf:sub(index + 1)
        local port = tonumber(line:match('"port"%s*:%s*(%d+)'))
        if port then
          server_port = port
        end
        local pid = tonumber(line:match('"pid"%s*:%s*(%d+)'))
        if pid then
          server_pid = pid
        end
      end
    end,
    stderr = function(_, data)
      if data and data ~= "" then
        server_stderr = server_stderr .. data
      end
    end,
  }, function(result)
    server_exit = result
  end)
  wait_for(function()
    return server_port ~= nil and server_pid ~= nil
  end, "E2E server listening" .. (server_stderr ~= "" and (" (stderr: " .. server_stderr .. ")") or ""), 5000)
  ok(pid_alive(server_pid), "E2E server process should be alive")
end

local function cleanup()
  if sio then
    pcall(sio._on_vim_leave)
  end
  if ui then
    pcall(function()
      if ui.is_open() then
        ui.close()
      end
    end)
  end
  if server_proc then
    pcall(function()
      server_proc:write('{"cmd":"shutdown"}\n')
    end)
    local waited = vim.wait(1500, function()
      return server_exit ~= nil
    end, 20)
    if not waited or server_exit == nil then
      pcall(function()
        server_proc:kill("sigkill")
      end)
      vim.wait(500, function()
        return server_exit ~= nil
      end, 20)
    end
  end
  if server_pid and pid_alive(server_pid) then
    pcall(vim.uv.kill, server_pid, "sigkill")
  end
  pcall(vim.fn.chdir, original_cwd)
  if old_token == nil then
    vim.env.SOCKETIO_E2E_TOKEN = nil
  else
    vim.env.SOCKETIO_E2E_TOKEN = old_token
  end
  if tmpdir and tmpdir ~= "" then
    pcall(vim.fn.delete, tmpdir, "rf")
  end
end

local function step(name, fn)
  local ok_step, err = xpcall(fn, debug.traceback)
  if not ok_step then
    io.stdout:write("  FAIL  " .. name .. "\n" .. tostring(err) .. "\n")
    io.stdout:flush()
    error(err, 0)
  end
  step_count = step_count + 1
  io.stdout:write("  PASS  " .. name .. "\n")
  io.stdout:flush()
end

local function main()
  start_server()

  tmpdir = vim.fn.tempname()
  vim.fn.mkdir(tmpdir, "p")
  local profile = string.format(
    [[{
  "default_profile": "e2e",
  "profiles": {
    "e2e": {
      "url": "http://127.0.0.1:%d",
      "namespace": "/",
      "auth": { "token": "${SOCKETIO_E2E_TOKEN}" },
      "transports": ["websocket"],
      "reconnection": false,
      "ack_timeout": 300,
      "query": { "client": "nvim-e2e" }
    },
    "bad": {
      "url": "http://127.0.0.1:%d",
      "namespace": "/",
      "auth": { "token": "wrong-token" },
      "transports": ["websocket"],
      "reconnection": false,
      "timeout": 2000
    }
  },
  "events": {
    "echo": { "event": "echo", "payload": { "hello": "world" }, "description": "Echo a payload" },
    "ping": { "event": "ack:ping", "payload": { "n": 1 }, "ack": true, "description": "Ack ping" }
  }
}]],
    server_port,
    server_port
  )
  write_file(tmpdir .. "/.socketio.json", profile)
  vim.fn.chdir(tmpdir)
  vim.opt.runtimepath:prepend(root)

  vim.cmd("runtime! plugin/socketio.lua")
  sio = require("socketio")
  state = require("socketio.state")
  ui = require("socketio.ui")

  vim.cmd("silent! messages clear")
  sio.setup({
    profiles = {
      user_file = tmpdir .. "/no-user.json",
      project_file = ".socketio.json",
      search_parents = false,
    },
    bridge = { startup_timeout = 5000, shutdown_timeout = 1500 },
    ui = { border = "rounded" },
  })

  io.stdout:write("\n== End-to-end (headless Neovim) ==\n")

  local first_pid = nil
  local first_socket_id = nil

  step("registers all commands, loads profiles, interpolates env, exposes completions", function()
    for _, name in ipairs({
      "SocketIO",
      "SocketIORun",
      "SocketIONew",
      "SocketIOReloadProfiles",
      "SocketIOOpen",
      "SocketIOClose",
      "SocketIOToggle",
      "SocketIOConnect",
      "SocketIODisconnect",
      "SocketIOEmit",
      "SocketIOEmitAck",
      "SocketIOEmitSelection",
      "SocketIOListen",
      "SocketIOUnlisten",
      "SocketIOOnAny",
      "SocketIOClear",
      "SocketIOStatus",
      "SocketIOInstall",
      "SocketIOProfiles",
    }) do
      eq(vim.fn.exists(":" .. name), 2, "missing command :" .. name)
    end
    local data = sio.reload_profiles()
    eq(data.errors, {})
    eq(data.missing_env, {})
    eq(data.default_profile, "e2e")
    eq(data.profiles.e2e.auth.token, token)
    eq(data.profiles.e2e.ack_timeout, 300)
    eq(data.profiles.e2e.query.client, "nvim-e2e")
    eq(data.profiles.bad.auth.token, "wrong-token")
    eq(state.saved_event_names(), { "echo", "ping" })
    eq(sio.complete_profiles("e"), { "e2e" })
    eq(sio.complete_profiles("b"), { "bad" })
    eq(vim.fn.getcompletion("SocketIOConnect e", "cmdline"), { "e2e" })
    eq(vim.fn.getcompletion("SocketIOEmit a", "cmdline"), { "ack:ping" })
    eq(vim.fn.getcompletion("SocketIOEmit ec", "cmdline"), { "echo" })
    local text = sio.show_profiles()
    contains(text, "Socket.IO profiles:")
    contains(text, "e2e [default]")
    contains(text, "http://127.0.0.1:" .. server_port)
    contains(text, "Saved events: echo, ping")
    vim.cmd("SocketIOProfiles")
  end)

  step("connects with profile via :SocketIOConnect and logs handshake + server hello", function()
    local mark = log_mark()
    vim.cmd("SocketIOConnect e2e")
    wait_for(function()
      return sio.is_connected()
    end, "connected via :SocketIOConnect")
    local st = state.get()
    eq(st.profile, "e2e")
    eq(st.namespace, "/")
    eq(st.transport, "websocket")
    eq(st.last_error, nil)
    ok(type(st.socket_id) == "string" and #st.socket_id > 0, "socket id should be present")
    local dbg = sio._debug()
    ok(type(dbg.session_pid) == "number", "bridge pid should be present")
    ok(dbg.session_running == true, "bridge should be running")
    first_pid = dbg.session_pid
    first_socket_id = st.socket_id
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Connecting to http://127.0.0.1:" .. server_port .. " (profile: e2e)"
    end, "connecting log")
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Connected (id=" .. st.socket_id .. ", transport=websocket)"
    end, "connected log")
    local hello = wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "server:hello"
    end, "server:hello event")
    contains(hello.payload_pretty, '"client": "nvim-e2e"')
    contains(hello.payload_pretty, '"namespace": "/"')
    eq(find_after(mark, function(e)
      return e.dir == "ERR"
    end), nil, "unexpected error logs during connect")
  end)

  step("opens UI with header, emitter, payload, and log panes and renders state/log", function()
    vim.cmd("SocketIOOpen")
    ok(ui.is_open(), "UI should be open")
    eq(vim.api.nvim_get_current_win(), ui.windows().log, "log pane should be focused on open")
    local wins = ui.windows()
    local bufs = ui.buffers()
    for _, name in ipairs({ "header", "event", "payload", "log" }) do
      ok(wins[name] and vim.api.nvim_win_is_valid(wins[name]), name .. " window should be valid")
      ok(bufs[name] and vim.api.nvim_buf_is_valid(bufs[name]), name .. " buffer should be valid")
      local cfg = vim.api.nvim_win_get_config(wins[name])
      eq(cfg.relative, "editor", name .. " should be an editor float")
    end
    eq(vim.bo[bufs.header].filetype, "socketio-header")
    eq(vim.bo[bufs.event].filetype, "socketio-event")
    eq(vim.bo[bufs.payload].filetype, "json")
    eq(vim.bo[bufs.log].filetype, "socketio-log")
    for _, name in ipairs({ "header", "event", "payload", "log" }) do
      eq(vim.bo[bufs[name]].buftype, "nofile", name .. " buftype")
      eq(vim.bo[bufs[name]].swapfile, false, name .. " swapfile")
    end
    eq(vim.bo[bufs.header].modifiable, false)
    eq(vim.bo[bufs.log].modifiable, false)
    eq(vim.bo[bufs.log].readonly, true)
    eq(vim.wo[wins.log].wrap, false)
    eq(vim.wo[wins.log].number, false)
    eq(vim.wo[wins.log].signcolumn, "no")
    eq(vim.wo[wins.log].cursorline, true)
    local st = state.get()
    local header = header_text()
    contains(header, "[CONNECTED]")
    contains(header, "http://127.0.0.1:" .. server_port)
    contains(header, "profile=e2e")
    contains(header, "id=" .. st.socket_id)
    contains(header, "transport=websocket")
    contains(header, "listeners=0")
    contains(header, "onAny=on")
    local header_marks = extmarks(bufs.header, "socketio-header")
    ok(#header_marks >= 2, "header should carry title and badge extmarks")
    local has_connected_hl = false
    for _, mark_item in ipairs(header_marks) do
      local details = mark_item[4]
      if details and details.hl_group == "SocketIOConnected" then
        has_connected_hl = true
      end
    end
    ok(has_connected_hl, "header badge should use SocketIOConnected highlight")
    ok(#extmarks(bufs.log, "socketio-log") >= 1, "log should have extmarks")
    for _, group in ipairs({
      "SocketIOIn",
      "SocketIOOut",
      "SocketIOAck",
      "SocketIOSys",
      "SocketIOErr",
      "SocketIOPayload",
      "SocketIOHeader",
      "SocketIOConnected",
      "SocketIOConnecting",
      "SocketIOReconnecting",
      "SocketIODisconnected",
      "SocketIOHint",
      "SocketIOErrorText",
    }) do
      eq(vim.fn.hlexists(group), 1, "missing highlight group " .. group)
    end
    local text = buffer_log_text()
    contains(text, "SYS Connecting to")
    contains(text, "SYS Connected (id=" .. st.socket_id .. ", transport=websocket)")
    contains(text, "IN  server:hello")
    contains(text, '"client": "nvim-e2e"')
    local dbg = ui._debug()
    eq(dbg.open, true)
    eq(dbg.popup_open, false)
    eq(dbg.line_count, #vim.api.nvim_buf_get_lines(bufs.log, 0, -1, false))
  end)

  step("emits from the event pane with <CR> and renders OUT and IN logs", function()
    local mark = log_mark()
    ui.load_emitter("echo", '{"text":"hello"}')
    eq(vim.api.nvim_buf_get_lines(ui.buffers().event, 0, 1, false)[1], "echo")
    ui.focus("event")
    feed("<CR>")
    local out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT echo")
    eq(out.payload, '{"text":"hello"}')
    contains(out.payload_pretty, '"text": "hello"')
    local incoming = wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply"
    end, "IN echo:reply")
    contains(incoming.payload_pretty, '"echoed": true')
    contains(incoming.payload_pretty, '"text": "hello"')
    wait_for(function()
      local text = ui_log_text()
      return text:find("OUT echo", 1, true) ~= nil
        and text:find("IN  echo:reply", 1, true) ~= nil
        and text:find('"text": "hello"', 1, true) ~= nil
    end, "UI log renders echo roundtrip")
    ok(out.id < incoming.id, "OUT should be logged before IN reply")
  end)

  step("emits with acknowledgement via <C-a> and reports ack timeout", function()
    local mark = log_mark()
    ui.load_emitter("ack:ping", '{"n":7}')
    ui.focus("payload")
    feed("<C-a>")
    local out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "ack:ping"
    end, "OUT ack:ping")
    eq(out.meta and out.meta.ack, true)
    eq(out.meta and out.meta.timeout, 300)
    local ack = wait_after(mark, function(e)
      return e.dir == "ACK" and e.event == "ack:ping"
    end, "ACK ack:ping")
    contains(ack.payload_pretty, '"ok": true')
    contains(ack.payload_pretty, '"n": 7')
    ok(out.id < ack.id, "OUT should precede ACK")
    wait_for(function()
      local text = ui_log_text()
      return text:find("ACK ack:ping", 1, true) ~= nil and text:find('"pong": {', 1, true) ~= nil
    end, "UI log renders ack")

    mark = log_mark()
    ui.load_emitter("no:ack", "{}")
    ui.focus("event")
    feed("<C-a>")
    local err = wait_after(mark, function(e)
      return e.dir == "ERR" and e.event == "no:ack"
    end, "ack timeout ERR", 2500)
    eq(err.message, "ack timeout after 300ms")
    local timeout_out = find_after(mark, function(e)
      return e.dir == "OUT" and e.event == "no:ack"
    end)
    ok(timeout_out and timeout_out.meta and timeout_out.meta.ack == true)
    ok(timeout_out.id < err.id, "OUT should precede timeout ERR")
    eq(ui._debug().inline_error, nil, "timeout errors belong in the log, not inline")
    wait_for(function()
      return ui_log_text():find("ERR no:ack - ack timeout after 300ms", 1, true) ~= nil
    end, "UI log renders ack timeout")
  end)

  step("rejects invalid JSON and empty event names with inline errors and no OUT entry", function()
    local ns_inline = vim.api.nvim_get_namespaces()["socketio-inline"]
    local mark = log_mark()
    ui.load_emitter("echo", "{bad json")
    ui.focus("payload")
    feed("<CR>")
    wait_for(function()
      return ui._debug().inline_error ~= nil
    end, "inline error for invalid JSON")
    contains(ui._debug().inline_error, "Invalid JSON payload")
    local err = wait_after(mark, function(e)
      return e.dir == "ERR" and e.event == "echo"
    end, "invalid JSON ERR")
    contains(err.message, "Invalid JSON payload")
    eq(#logs_after(mark, function(e)
      return e.dir == "OUT"
    end), 0, "invalid payload must not emit")
    wait_for(function()
      return #extmarks(ui.buffers().payload, "socketio-inline") >= 1
    end, "inline error extmark")
    local marks = extmarks(ui.buffers().payload, "socketio-inline")
    local details = marks[1][4]
    ok(details and details.virt_text and details.virt_text[1], "inline extmark should have virt_text")
    contains(details.virt_text[1][1], "  ERROR: ")
    contains(details.virt_text[1][1], "Invalid JSON payload")
    eq(details.virt_text[1][2], "SocketIOErrorText")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().payload, 0, -1, false), { "{bad json" })

    mark = log_mark()
    ui.load_emitter("", "{}")
    eq(ui._debug().inline_error, nil, "load_emitter should clear inline errors")
    eq(#extmarks(ui.buffers().payload, "socketio-inline"), 0)
    ui.focus("event")
    feed("<CR>")
    wait_for(function()
      return ui._debug().inline_error == "Event name must be a non-empty string"
    end, "inline error for empty event")
    local empty_err = find_after(mark, function(e)
      return e.dir == "ERR" and e.message == "Event name must be a non-empty string"
    end)
    ok(empty_err, "empty event should be logged as ERR")
    eq(empty_err.event, nil)
    eq(#logs_after(mark, function(e)
      return e.dir == "OUT"
    end), 0)

    mark = log_mark()
    ui.load_emitter("echo", '{"valid":true}')
    eq(ui._debug().inline_error, nil)
    eq(#extmarks(ui.buffers().payload, "socketio-inline"), 0, "valid load clears inline error extmarks")
    ui.focus("event")
    feed("<CR>")
    local valid_in = wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply"
    end, "valid emit after errors")
    contains(valid_in.payload_pretty, '"valid": true')
    eq(ui._debug().inline_error, nil)
  end)

  step("supports :SocketIOEmit, re-emit last with H, and history picker with h", function()
    local mark = log_mark()
    vim.cmd('SocketIOEmit echo {"cmd":true}')
    local out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT from :SocketIOEmit")
    eq(out.payload, '{"cmd":true}')
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"cmd": true', 1, true) ~= nil
    end, "IN from :SocketIOEmit")

    mark = log_mark()
    pcall(vim.cmd, "SocketIOEmit echo {oops")
    wait_after(mark, function(e)
      return e.dir == "ERR" and e.event == "echo" and e.message:find("Invalid JSON payload", 1, true) ~= nil
    end, "ERR from invalid :SocketIOEmit")
    eq(#logs_after(mark, function(e)
      return e.dir == "OUT"
    end), 0, "invalid command payload must not add OUT")
    local last = state.last_history()
    eq(last.event, "echo")
    eq(last.payload, '{"cmd":true}')

    mark = log_mark()
    ui.focus("log")
    feed("H")
    local h_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT from H")
    eq(h_out.payload, '{"cmd":true}')
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply"
    end, "IN from H")

    mark = log_mark()
    feed("h")
    wait_for(function()
      return ui.is_popup_open()
    end, "history picker open")
    local popup_win = ui.windows().popup
    local popup_cfg = vim.api.nvim_win_get_config(popup_win)
    eq(popup_cfg.relative, "editor")
    eq(vim.api.nvim_get_current_win(), popup_win)
    local popup_buf = vim.api.nvim_win_get_buf(popup_win)
    eq(vim.bo[popup_buf].filetype, "socketio-picker")
    local lines = vim.api.nvim_buf_get_lines(popup_buf, 0, -1, false)
    ok(#lines >= 3, "history should contain several entries")
    contains(lines[1], "echo")
    contains(lines[1], '{"cmd":true}')
    feed("<CR>")
    wait_for(function()
      return not ui.is_popup_open()
    end, "history picker closed after selection")
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"cmd":true}'
    end, "OUT from history picker")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"cmd": true', 1, true) ~= nil
    end, "IN from history picker")
  end)

  step("loads saved event templates with e, emits with <C-s> in normal and insert modes", function()
    ui.focus("log")
    feed("e")
    wait_for(function()
      return ui.is_popup_open()
    end, "saved event picker open")
    local popup_win = ui.windows().popup
    local popup_buf = vim.api.nvim_win_get_buf(popup_win)
    local lines = vim.api.nvim_buf_get_lines(popup_buf, 0, -1, false)
    eq(#lines, 2)
    contains(lines[1], "echo")
    contains(lines[1], '{"hello":"world"}')
    contains(lines[2], "ping")
    contains(lines[2], "ack:ping")
    contains(lines[2], "[ack]")
    eq(vim.api.nvim_win_get_cursor(popup_win)[1], 1)
    feed("<CR>")
    wait_for(function()
      return not ui.is_popup_open()
    end, "saved event picker closed")
    eq(vim.api.nvim_get_current_win(), ui.windows().payload, "saved selection focuses payload pane")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().event, 0, 1, false)[1], "echo")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().payload, 0, -1, false), { "{", '  "hello": "world"', "}" })

    local mark = log_mark()
    ui.focus("payload")
    feed("<C-s>")
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"hello":"world"}'
    end, "OUT from normal <C-s>")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply"
    end, "IN from normal <C-s>")

    mark = log_mark()
    ui.focus("payload")
    feed("i<C-s><Esc>")
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"hello":"world"}'
    end, "OUT from insert <C-s>")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply"
    end, "IN from insert <C-s>")
    eq(vim.api.nvim_get_mode().mode, "n", "insert-mode emit should return to normal mode")

    local payload_maps_i = keymaps_for(ui.buffers().payload, "i")
    local event_maps_i = keymaps_for(ui.buffers().event, "i")
    ok(payload_maps_i["<c-s>"] and payload_maps_i["<c-a>"], "payload insert maps should exist")
    ok(event_maps_i["<c-s>"] and event_maps_i["<c-a>"] and event_maps_i["<cr>"], "event insert maps should exist")
  end)

  step("yanks payloads and messages under the cursor with y", function()
    ui.set_filter("")
    local lines, _, row_entries = state.render_log("")
    wait_for(function()
      return #vim.api.nvim_buf_get_lines(ui.buffers().log, 0, -1, false) == #lines
    end, "log buffer matches rendered state")
    local payload_row = nil
    local payload_entry = nil
    local message_row = nil
    local message_entry = nil
    for row = 1, #lines do
      local entry = row_entries[row]
      if entry then
        if not payload_row and entry.dir == "IN" and entry.event == "echo:reply" and entry.payload ~= nil then
          payload_row = row
          payload_entry = entry
        end
        if not message_row and entry.dir == "SYS" and entry.payload == nil and entry.message ~= nil then
          message_row = row
          message_entry = entry
        end
      end
    end
    ok(payload_row and message_row, "expected payload and message log rows")
    ui.focus("log")
    vim.api.nvim_win_set_cursor(ui.windows().log, { payload_row, 0 })
    eq(ui.entry_under_cursor(), payload_entry)
    vim.fn.setreg('"', "previous")
    feed("y")
    eq(vim.fn.getreg('"'), payload_entry.payload)
    eq(vim.fn.getreg("0"), payload_entry.payload)
    ok(ui.entry_under_cursor() ~= nil)

    vim.api.nvim_win_set_cursor(ui.windows().log, { message_row, 0 })
    eq(ui.entry_under_cursor(), message_entry)
    feed("y")
    eq(vim.fn.getreg('"'), message_entry.message)
  end)

  step("filters the log by event name, shows a no-match hint, and clears the filter", function()
    local log_maps = keymaps_for(ui.buffers().log, "n")
    ok(log_maps["f"] and log_maps["f"].desc, "f keymap should be documented")
    ui.set_filter("echo")
    eq(ui.get_filter(), "echo")
    wait_for(function()
      local lines = ui._debug().rendered_lines
      local text = table.concat(lines, "\n")
      return text:find("echo:reply", 1, true) ~= nil
        and text:find("ack:ping", 1, true) == nil
        and text:find("server:hello", 1, true) == nil
        and text:find("SYS ", 1, true) == nil
    end, "filtered log render")
    contains(header_text(), "filter=echo")
    local _, _, _, entries = state.render_log("echo")
    ok(#entries > 0, "filtered state should include entries")
    for _, entry in ipairs(entries) do
      ok(entry.event and entry.event:lower():find("echo", 1, true) ~= nil, "filtered entries must match")
    end

    ui.set_filter("zzz-no-match")
    wait_for(function()
      local lines = ui._debug().rendered_lines
      return #lines == 1 and lines[1] == "No events match filter 'zzz-no-match'. Press f to change the filter."
    end, "no-match hint")
    contains(header_text(), "filter=zzz-no-match")
    local filtered_lines, _, _, filtered_entries = state.render_log("zzz-no-match")
    eq(#filtered_lines, 0)
    eq(#filtered_entries, 0)

    ui.set_filter("")
    eq(ui.get_filter(), "")
    wait_for(function()
      local text = ui_log_text()
      return text:find("echo:reply", 1, true) ~= nil and text:find("ack:ping", 1, true) ~= nil
    end, "filter cleared")
    not_contains(header_text(), "filter=")
  end)

  step("clears the log with x and re-renders new entries", function()
    ui.focus("log")
    feed("x")
    wait_for(function()
      eq(#state.get_logs(), 0)
      local lines = ui._debug().rendered_lines
      return #lines == 1 and lines[1] == "No events yet. Press ? for help."
    end, "clear log via x")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().log, 0, -1, false), { "No events yet. Press ? for help." })
    local mark = log_mark()
    vim.cmd('SocketIOEmit echo {"after":"clear"}')
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT after clear")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"after": "clear"', 1, true) ~= nil
    end, "IN after clear")
    wait_for(function()
      local text = ui_log_text()
      return text:find("OUT echo", 1, true) ~= nil and text:find("IN  echo:reply", 1, true) ~= nil
    end, "log repopulated after clear")
    wait_for(function()
      return #extmarks(ui.buffers().log, "socketio-log") > 0
    end, "log extmarks re-rendered")
  end)

  step("toggles onAny with o and controls listener events with :SocketIOListen/:SocketIOUnlisten", function()
    eq(state.get().on_any, true)
    eq(state.get_listeners(), {})
    ui.focus("log")
    feed("o")
    wait_for(function()
      return state.get().on_any == false
    end, "onAny disabled")
    wait_for(function()
      return header_text():find("onAny=off", 1, true) ~= nil and ui_log_text():find("onAny disabled", 1, true) ~= nil
    end, "onAny off reflected in UI")

    local mark = log_mark()
    vim.cmd('SocketIOEmit trigger ["alpha",{"n":1}]')
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "trigger"
    end, "trigger emit with onAny off")
    vim.wait(250)
    eq(find_after(mark, function(e)
      return e.dir == "IN" and e.event == "alpha"
    end), nil, "unlisted alpha must be ignored when onAny is off")

    vim.cmd("SocketIOListen alpha")
    wait_for(function()
      return state.has_listener("alpha")
    end, "alpha listener registered")
    eq(sio.complete_listeners("a"), { "alpha" })
    eq(vim.fn.getcompletion("SocketIOUnlisten a", "cmdline"), { "alpha" })
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Listening for event: alpha"
    end, "listening log")
    vim.cmd('SocketIOEmit trigger ["alpha",{"n":1}]')
    local alpha = wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "alpha"
    end, "alpha delivered to listener")
    contains(alpha.payload_pretty, '"n": 1')

    vim.cmd('SocketIOEmit trigger ["beta",{"n":2}]')
    vim.wait(250)
    eq(find_after(mark, function(e)
      return e.dir == "IN" and e.event == "beta"
    end), nil, "beta must not arrive when only alpha is listened")

    vim.cmd("SocketIOUnlisten alpha")
    wait_for(function()
      return not state.has_listener("alpha")
    end, "alpha listener removed")
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Stopped listening for event: alpha"
    end, "unlisten log")
    vim.cmd('SocketIOEmit trigger ["alpha",{"n":3}]')
    vim.wait(250)
    eq(#logs_after(mark, function(e)
      return e.dir == "IN" and e.event == "alpha"
    end), 1, "alpha must not arrive after unlisten")

    ui.focus("log")
    feed("o")
    wait_for(function()
      return state.get().on_any == true
    end, "onAny re-enabled")
    wait_for(function()
      return header_text():find("onAny=on", 1, true) ~= nil and ui_log_text():find("onAny enabled", 1, true) ~= nil
    end, "onAny on reflected in UI")
    vim.cmd('SocketIOEmit trigger ["alpha",{"n":4}]')
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "alpha" and e.payload_pretty:find('"n": 4', 1, true) ~= nil
    end, "alpha delivered with onAny re-enabled")
    eq(#logs_after(mark, function(e)
      return e.dir == "IN" and e.event == "alpha"
    end), 2, "alpha should be delivered exactly once per emit with onAny on")
    vim.cmd('SocketIOEmit trigger ["beta",{"n":2}]')
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "beta"
    end, "beta delivered with onAny re-enabled")
  end)

  step("shows help with ?, cycles panes with Tab/S-Tab, closes with q, and toggles UI", function()
    local log_maps = keymaps_for(ui.buffers().log, "n")
    for _, lhs in ipairs({ "f", "o", "x", "y", "p", "e", "h", "H", "c", "d", "?", "q", "<Tab>", "<S-Tab>" }) do
      ok(log_maps[lhs] and log_maps[lhs].desc and log_maps[lhs].desc ~= "", "log keymap missing: " .. lhs)
    end
    for _, pane in ipairs({ "event", "payload" }) do
      local maps = keymaps_for(ui.buffers()[pane], "n")
      ok(maps["<c-s>"] and maps["<c-a>"] and maps["<cr>"] and maps["q"] and maps["?"], pane .. " normal keymaps missing")
    end

    ui.focus("log")
    feed("?")
    wait_for(function()
      return ui.is_popup_open()
    end, "help popup open")
    local popup_win = ui.windows().popup
    local popup_buf = vim.api.nvim_win_get_buf(popup_win)
    eq(vim.bo[popup_buf].filetype, "socketio-picker")
    eq(vim.bo[popup_buf].modifiable, false)
    local help_text = table.concat(vim.api.nvim_buf_get_lines(popup_buf, 0, -1, false), "\n")
    contains(help_text, "socketio.nvim - interactive Socket.IO client")
    contains(help_text, "Filter log by event name")
    contains(help_text, "Emit the event and wait for an acknowledgement")
    feed("q")
    wait_for(function()
      return not ui.is_popup_open()
    end, "help popup closed by q")
    ok(ui.is_open(), "closing help must not close the UI")

    ui.focus("log")
    feed("<Tab>")
    eq(vim.api.nvim_get_current_win(), ui.windows().event)
    feed("<Tab>")
    eq(vim.api.nvim_get_current_win(), ui.windows().payload)
    feed("<Tab>")
    eq(vim.api.nvim_get_current_win(), ui.windows().log)
    feed("<S-Tab>")
    eq(vim.api.nvim_get_current_win(), ui.windows().payload)
    feed("<S-Tab>")
    eq(vim.api.nvim_get_current_win(), ui.windows().event)

    ui.load_emitter("echo", '{"hello":"world"}')
    local old_bufs = ui.buffers()
    local old_wins = ui.windows()
    ui.focus("log")
    feed("q")
    wait_for(function()
      return not ui.is_open()
    end, "UI closed by q")
    for _, name in ipairs({ "header", "event", "payload", "log" }) do
      ok(not vim.api.nvim_win_is_valid(old_wins[name]), name .. " old window should be invalid after close")
      ok(not vim.api.nvim_buf_is_valid(old_bufs[name]), name .. " old buffer should be deleted after close")
    end

    vim.cmd("SocketIOToggle")
    ok(ui.is_open(), ":SocketIOToggle should reopen UI")
    eq(header_text():find("[CONNECTED]", 1, true) ~= nil, true)
    eq(vim.api.nvim_buf_get_lines(ui.buffers().event, 0, 1, false)[1], "echo", "emitter event should persist across close/open")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().payload, 0, -1, false), { "{", '  "hello": "world"', "}" }, "emitter payload should persist")
    wait_for(function()
      return ui_log_text():find("echo:reply", 1, true) ~= nil
    end, "log persists across close/open")
    vim.cmd("SocketIOToggle")
    ok(not ui.is_open(), ":SocketIOToggle should close UI")
    vim.cmd("SocketIOOpen")
    ok(ui.is_open(), ":SocketIOOpen should open UI")
    vim.cmd("SocketIOClose")
    ok(not ui.is_open(), ":SocketIOClose should close UI")
    vim.cmd("SocketIOClose")
    ok(not ui.is_open(), ":SocketIOClose on closed UI should be safe")
    vim.cmd("SocketIOOpen")
    ok(ui.is_open())
  end)

  step("relayouts on VimResized for narrow and wide terminals", function()
    local saved_columns = vim.o.columns
    local saved_lines = vim.o.lines
    vim.o.columns = 50
    vim.o.lines = 30
    vim.cmd("doautocmd VimResized")
    wait_for(function()
      local wins = ui.windows()
      for _, name in ipairs({ "header", "event", "payload", "log" }) do
        if not wins[name] or not vim.api.nvim_win_is_valid(wins[name]) then
          return false
        end
      end
      local event_cfg = vim.api.nvim_win_get_config(wins.event)
      local log_cfg = vim.api.nvim_win_get_config(wins.log)
      return log_cfg.row > event_cfg.row and log_cfg.col == event_cfg.col
    end, "vertical relayout at 50 columns")
    eq(vim.api.nvim_win_get_config(ui.windows().header).width, 50)

    vim.o.columns = 110
    vim.o.lines = 40
    vim.cmd("doautocmd VimResized")
    wait_for(function()
      local wins = ui.windows()
      for _, name in ipairs({ "header", "event", "payload", "log" }) do
        if not wins[name] or not vim.api.nvim_win_is_valid(wins[name]) then
          return false
        end
      end
      local event_cfg = vim.api.nvim_win_get_config(wins.event)
      local log_cfg = vim.api.nvim_win_get_config(wins.log)
      return log_cfg.col > event_cfg.col and log_cfg.row == event_cfg.row
    end, "horizontal relayout at 110 columns")
    eq(vim.api.nvim_win_get_config(ui.windows().header).width, 110)
    eq(vim.api.nvim_get_current_win(), ui.windows().log, "relayout should preserve focused pane")
    ok(ui.is_open())
    eq(ui._debug().popup_open, false)

    vim.o.columns = saved_columns
    vim.o.lines = saved_lines
    vim.cmd("doautocmd VimResized")
    wait_for(function()
      local wins = ui.windows()
      local event_cfg = vim.api.nvim_win_get_config(wins.event)
      local log_cfg = vim.api.nvim_win_get_config(wins.log)
      return log_cfg.col > event_cfg.col and log_cfg.row == event_cfg.row
    end, "restored wide layout")
  end)

  step("supports ack mode, payload formatting, new commands, listeners, pause, replay, and compact layout", function()
    local function title_text(name)
      local win = ui.windows()[name]
      local cfg = vim.api.nvim_win_get_config(win)
      local title = cfg.title
      if type(title) == "table" and title[1] then
        return title[1][1] or ""
      end
      return ""
    end

    for _, command in ipairs({
      "SocketIOEmitAck",
      "SocketIOEmitSelection",
      "SocketIOOnAny",
      "SocketIOClear",
      "SocketIOStatus",
      "SocketIOInstall",
    }) do
      eq(vim.fn.exists(":" .. command), 2, command .. " should be registered")
    end
    eq(vim.fn.getcompletion("SocketIOEmit echo ", "cmdline"), {}, "emit completion only applies to the event argument")

    ui.load_emitter("echo", '{"compact":"yes"}')
    ui.focus("payload")
    eq(ui.is_ack_mode(), false)
    local payload_maps = keymaps_for(ui.buffers().payload, "n")
    ok(payload_maps["A"] and payload_maps["="], "payload pane should map A and =")
    feed("A")
    eq(ui.is_ack_mode(), true)
    contains(title_text("event"), "[ACK]")
    contains(title_text("payload"), "[ACK]")
    feed("A")
    eq(ui.is_ack_mode(), false)
    not_contains(title_text("event"), "[ACK]")
    not_contains(title_text("payload"), "[ACK]")

    vim.api.nvim_buf_set_lines(ui.buffers().payload, 0, -1, false, { '{"compact" : "yes"}' })
    feed("=")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().payload, 0, -1, false), { "{", '  "compact": "yes"', "}" })
    local mark = log_mark()
    feed("<CR>")
    local compact_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"compact":"yes"}'
    end, "compact emitted payload after formatting")
    ok(compact_out, "formatted payload should emit compact JSON")

    vim.api.nvim_buf_set_lines(ui.buffers().payload, 0, -1, false, { "{bad" })
    ui.focus("payload")
    feed("=")
    ok(ui._debug().inline_error ~= nil, "formatting invalid JSON should show an inline error")
    contains(ui._debug().inline_error, "Invalid JSON")

    ui.focus("log")
    feed("e")
    wait_for(function()
      return ui.is_popup_open()
    end, "saved event picker open for ack ping")
    vim.api.nvim_win_set_cursor(ui.windows().popup, { 2, 0 })
    feed("<CR>")
    wait_for(function()
      return not ui.is_popup_open()
    end, "saved ack event picker closed")
    eq(ui.is_ack_mode(), true)
    contains(title_text("event"), "[ACK]")
    contains(title_text("payload"), "[ACK]")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().event, 0, 1, false)[1], "ack:ping")
    eq(vim.api.nvim_buf_get_lines(ui.buffers().payload, 0, -1, false), { "{", '  "n": 1', "}" })
    mark = log_mark()
    ui.focus("payload")
    feed("<CR>")
    local ack_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "ack:ping"
    end, "OUT from saved ack ping")
    eq(ack_out.payload, '{"n":1}')
    eq(ack_out.meta and ack_out.meta.ack, true)
    local ack_entry = wait_after(mark, function(e)
      return e.dir == "ACK" and e.event == "ack:ping"
    end, "ACK from saved ack ping")
    ok(type(ack_entry.meta and ack_entry.meta.latency_ms) == "number", "ACK entry should include latency")
    wait_for(function()
      return ui_log_text():find("ACK ack:ping %(%d+ms%)") ~= nil
    end, "ACK latency rendered in log")
    ui.set_ack_mode(false)

    contains(sio.status_text(), "[CONNECTED]")
    contains(sio.status_text(), "onAny=on")
    vim.cmd("SocketIOOnAny off")
    wait_for(function()
      return state.get().on_any == false and header_text():find("onAny=off", 1, true) ~= nil
    end, "onAny off via command")
    vim.cmd("SocketIOOnAny toggle")
    wait_for(function()
      return state.get().on_any == true and header_text():find("onAny=on", 1, true) ~= nil
    end, "onAny toggle via command")

    mark = log_mark()
    vim.cmd('SocketIOEmit! ack:ping {"n":2}')
    local bang_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "ack:ping"
    end, "OUT from :SocketIOEmit!")
    eq(bang_out.payload, '{"n":2}')
    eq(bang_out.meta and bang_out.meta.ack, true)
    wait_after(mark, function(e)
      return e.dir == "ACK" and e.event == "ack:ping"
    end, "ACK from :SocketIOEmit!")

    mark = log_mark()
    vim.cmd('SocketIOEmitAck ack:ping {"n":3}')
    local ack_command_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "ack:ping"
    end, "OUT from :SocketIOEmitAck")
    eq(ack_command_out.meta and ack_command_out.meta.ack, true)
    wait_after(mark, function(e)
      return e.dir == "ACK" and e.event == "ack:ping"
    end, "ACK from :SocketIOEmitAck")

    ok(#state.get_history() > 0)
    vim.cmd("SocketIOClear history")
    eq(#state.get_history(), 0)

    local scratch = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(scratch, 0, -1, false, { '{"from":"selection"}', '{"ignored":true}' })
    mark = log_mark()
    vim.api.nvim_buf_call(scratch, function()
      vim.cmd("1SocketIOEmitSelection echo")
    end)
    vim.api.nvim_buf_delete(scratch, { force = true })
    local selection_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT from :SocketIOEmitSelection")
    eq(selection_out.payload, '{"from":"selection"}')
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"from": "selection"', 1, true) ~= nil
    end, "IN from :SocketIOEmitSelection")

    local original_input = vim.ui.input
    local input_value = "prompt:event"
    vim.ui.input = function(_, callback)
      callback(input_value)
    end
    ui.focus("log")
    feed("l")
    wait_for(function()
      return state.has_listener("prompt:event")
    end, "listener added via l prompt")
    feed("L")
    wait_for(function()
      return not state.has_listener("prompt:event")
    end, "listener removed via L prompt")
    vim.ui.input = function(_, callback)
      callback(nil)
    end
    feed("l")
    vim.wait(100, function()
      return false
    end)
    eq(state.has_listener("prompt:event"), false, "Esc/cancel should not add a listener")
    vim.ui.input = original_input
    ui.focus("log")

    feed("P")
    eq(ui.is_paused(), true)
    wait_for(function()
      return header_text():find("[PAUSED]", 1, true) ~= nil
    end, "paused header indicator")
    contains(table.concat(vim.api.nvim_buf_get_lines(ui.buffers().footer, 0, -1, false), "\n"), "[PAUSED]")
    local frozen_text = ui_log_text()
    mark = log_mark()
    vim.cmd('SocketIOEmit echo {"while":"paused"}')
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo"
    end, "OUT while paused")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"while": "paused"', 1, true) ~= nil
    end, "IN while paused")
    vim.wait(150, function()
      return false
    end)
    eq(ui_log_text(), frozen_text, "log rendering should freeze while paused")

    feed("P")
    wait_for(function()
      return ui.is_paused() == false
        and header_text():find("[PAUSED]", 1, true) == nil
        and ui_log_text():find('"while": "paused"', 1, true) ~= nil
    end, "resume refreshes frozen log")

    local before_ids = #ui._debug().rendered_ids
    mark = log_mark()
    vim.cmd('SocketIOEmit echo {"replay":true}')
    local replay_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"replay":true}'
    end, "OUT for replay test")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"replay": true', 1, true) ~= nil
    end, "IN for replay test")
    wait_for(function()
      return ui_log_text():find('"replay": true', 1, true) ~= nil
    end, "incremental log update")
    ok(#ui._debug().rendered_ids > before_ids, "incremental refresh should track appended entry ids")

    local lines, _, row_entries = state.render_log("")
    local replay_row = nil
    for row = 1, #lines do
      if row_entries[row] and row_entries[row].id == replay_out.id then
        replay_row = row
        break
      end
    end
    ok(replay_row ~= nil, "replay log entry row should exist")
    ui.focus("log")
    vim.api.nvim_win_set_cursor(ui.windows().log, { replay_row, 0 })
    mark = log_mark()
    feed("<CR>")
    local log_replay_out = wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"replay":true}'
    end, "OUT from replaying log entry")
    ok(log_replay_out ~= nil, "log <CR> should replay the entry under cursor")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"replay": true', 1, true) ~= nil
    end, "IN from replaying log entry")

    local saved_columns = vim.o.columns
    local saved_lines = vim.o.lines
    vim.o.columns = 50
    vim.o.lines = 12
    vim.cmd("doautocmd VimResized")
    wait_for(function()
      local wins = ui.windows()
      for _, name in ipairs({ "header", "event", "payload", "log", "footer" }) do
        if not wins[name] or not vim.api.nvim_win_is_valid(wins[name]) then
          return false
        end
      end
      local header_cfg = vim.api.nvim_win_get_config(wins.header)
      local footer_cfg = vim.api.nvim_win_get_config(wins.footer)
      return header_cfg.height == 2 and header_cfg.width == 50 and footer_cfg.row == 10 and footer_cfg.width == 50
    end, "compact 50x12 relayout")
    local wins = ui.windows()
    local total_h = vim.o.lines - vim.o.cmdheight
    for _, name in ipairs({ "header", "event", "payload", "log", "footer" }) do
      local cfg = vim.api.nvim_win_get_config(wins[name])
      eq(cfg.border, "none", name .. " should be borderless in compact layout")
      ok(cfg.row >= 0 and cfg.col >= 0, name .. " compact window origin should be on screen")
      ok(cfg.row + cfg.height <= total_h, name .. " compact window should fit vertically")
      ok(cfg.col + cfg.width <= vim.o.columns, name .. " compact window should fit horizontally")
    end
    eq(vim.wo[wins.header].wrap, true, "header should wrap long content")
    contains(
      table.concat(vim.api.nvim_buf_get_lines(ui.buffers().footer, 0, -1, false), "\n"),
      "P pause",
      "footer should render the keyhint line"
    )
    vim.o.columns = saved_columns
    vim.o.lines = saved_lines
    vim.cmd("doautocmd VimResized")
    wait_for(function()
      local event_cfg = vim.api.nvim_win_get_config(ui.windows().event)
      local log_cfg = vim.api.nvim_win_get_config(ui.windows().log)
      return log_cfg.col > event_cfg.col and log_cfg.row == event_cfg.row
    end, "restored wide layout after compact test")

    local old_bufs = ui.buffers()
    vim.api.nvim_win_close(ui.windows().payload, true)
    wait_for(function()
      if ui.is_open() then
        return false
      end
      for _, name in ipairs({ "header", "event", "payload", "log", "footer" }) do
        if old_bufs[name] and vim.api.nvim_buf_is_valid(old_bufs[name]) then
          return false
        end
      end
      return true
    end, "closing a main window closes the whole UI")
    for _, name in ipairs({ "header", "event", "payload", "log", "footer" }) do
      ok(not vim.api.nvim_buf_is_valid(old_bufs[name]), name .. " buffer should be cleaned up after window-close shutdown")
    end
    vim.cmd("SocketIOOpen")
    ok(ui.is_open(), "UI should reopen after direct-window-close shutdown")
    wait_for(function()
      return ui.windows().footer ~= nil and vim.api.nvim_win_is_valid(ui.windows().footer)
    end, "footer present after reopen")
  end)

  step("switches profiles with the p picker and reconnects cleanly", function()
    local old_pid = sio._debug().session_pid
    local old_socket = state.get().socket_id
    ok(type(old_pid) == "number")
    local mark = log_mark()
    ui.focus("log")
    feed("p")
    wait_for(function()
      return ui.is_popup_open()
    end, "profile picker open")
    local popup_win = ui.windows().popup
    local popup_buf = vim.api.nvim_win_get_buf(popup_win)
    local lines = vim.api.nvim_buf_get_lines(popup_buf, 0, -1, false)
    eq(#lines, 2)
    contains(lines[1], "bad")
    contains(lines[1], "http://127.0.0.1:" .. server_port)
    contains(lines[1], "(project)")
    contains(lines[2], "e2e [default]")
    eq(vim.api.nvim_win_get_cursor(popup_win)[1], 1)
    vim.api.nvim_win_set_cursor(popup_win, { 2, 0 })
    feed("<CR>")
    wait_for(function()
      return not ui.is_popup_open()
    end, "profile picker closed after selection")
    wait_for(function()
      local dbg = sio._debug()
      local st = state.get()
      return st.status == "connected"
        and st.profile == "e2e"
        and type(st.socket_id) == "string"
        and #st.socket_id > 0
        and st.socket_id ~= old_socket
        and type(dbg.session_pid) == "number"
        and dbg.session_pid ~= old_pid
    end, "reconnected via profile picker", 8000)
    wait_for(function()
      return not pid_alive(old_pid)
    end, "old bridge process exited after picker reconnect", 5000)
    local new_pid = sio._debug().session_pid
    local new_socket = state.get().socket_id
    ok(pid_alive(new_pid), "new bridge process should be alive")
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Connecting to http://127.0.0.1:" .. server_port .. " (profile: e2e)"
    end, "picker reconnect connecting log")
    wait_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Connected (id=" .. new_socket .. ", transport=websocket)"
    end, "picker reconnect connected log")
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "server:hello" and e.payload_pretty:find(new_socket, 1, true) ~= nil
    end, "server:hello for reconnected socket", 5000)
    wait_for(function()
      local header = header_text()
      return header:find("[CONNECTED]", 1, true) ~= nil and header:find("id=" .. new_socket, 1, true) ~= nil
    end, "header updated after reconnect")
    eq(find_after(mark, function(e)
      return e.dir == "ERR" and e.message and e.message:find("unexpectedly", 1, true) ~= nil
    end), nil, "replacing a connection must not log an unexpected exit error")
  end)

  step("disconnects with d, waits for the bridge to exit, and updates UI", function()
    local pid = sio._debug().session_pid
    ok(type(pid) == "number")
    local mark = log_mark()
    ui.focus("log")
    feed("d")
    wait_for(function()
      local dbg = sio._debug()
      local st = state.get()
      return st.status == "disconnected" and st.socket_id == nil and st.transport == nil and dbg.session_pid == nil and dbg.session_running == false
    end, "disconnect via d", 5000)
    wait_for(function()
      return not pid_alive(pid)
    end, "bridge process exited after disconnect", 5000)
    eq(state.get().last_error, nil)
    eq(#logs_after(mark, function(e)
      return e.dir == "SYS" and e.message == "Disconnected"
    end), 1, "manual disconnect should log Disconnected exactly once")
    eq(find_after(mark, function(e)
      return e.dir == "ERR"
    end), nil, "manual disconnect should not log errors")
    wait_for(function()
      local header = header_text()
      return header:find("[DISCONNECTED]", 1, true) ~= nil
        and header:find("id=-", 1, true) ~= nil
        and header:find("transport=-", 1, true) ~= nil
    end, "header shows disconnected state")
    local header_marks = extmarks(ui.buffers().header, "socketio-header")
    local has_disconnected_hl = false
    for _, mark_item in ipairs(header_marks) do
      if mark_item[4] and mark_item[4].hl_group == "SocketIODisconnected" then
        has_disconnected_hl = true
      end
    end
    ok(has_disconnected_hl, "disconnected badge should use SocketIODisconnected highlight")
    ok(ui.is_open(), "UI should stay open after disconnect")
  end)

  step("reconnects via command, surfaces auth failure for the bad profile, and disconnects it", function()
    local previous_pid = sio._debug().session_pid
    ok(previous_pid == nil)
    local mark = log_mark()
    vim.cmd("SocketIOConnect e2e")
    wait_for(function()
      local dbg = sio._debug()
      local st = state.get()
      return st.status == "connected" and st.profile == "e2e" and type(st.socket_id) == "string" and type(dbg.session_pid) == "number"
    end, "reconnect via :SocketIOConnect")
    local connected_pid = sio._debug().session_pid
    local connected_socket = state.get().socket_id
    ok(pid_alive(connected_pid))
    wait_for(function()
      local header = header_text()
      return header:find("[CONNECTED]", 1, true) ~= nil and header:find("id=" .. connected_socket, 1, true) ~= nil
    end, "header connected after command reconnect")
    wait_for(function()
      return ui_log_text():find("server:hello", 1, true) ~= nil and ui_log_text():find(connected_socket, 1, true) ~= nil
    end, "UI log shows reconnect hello")

    mark = log_mark()
    vim.cmd("SocketIOConnect bad")
    wait_for(function()
      local dbg = sio._debug()
      local st = state.get()
      return st.profile == "bad"
        and st.status == "disconnected"
        and type(st.last_error) == "string"
        and st.last_error:find("unauthorized", 1, true) ~= nil
        and type(dbg.session_pid) == "number"
    end, "bad profile rejected with auth error", 6000)
    wait_after(mark, function(e)
      return e.dir == "ERR" and e.message and e.message:find("unauthorized", 1, true) ~= nil
    end, "auth error log")
    local bad_pid = sio._debug().session_pid
    ok(type(bad_pid) == "number" and bad_pid ~= connected_pid)
    wait_for(function()
      return not pid_alive(connected_pid)
    end, "old bridge exited when connecting to bad profile", 5000)
    wait_for(function()
      local header = header_text()
      return header:find("[DISCONNECTED]", 1, true) ~= nil
        and header:find("profile=bad", 1, true) ~= nil
        and header:find("error=", 1, true) ~= nil
        and header:find("unauthorized", 1, true) ~= nil
    end, "header shows auth failure")
    eq(sio.is_connected(), false)
    local emit_id, emit_err = sio.emit("echo", "{}")
    eq(emit_id, nil)
    contains(emit_err, "Not connected")

    vim.cmd("SocketIODisconnect")
    wait_for(function()
      local dbg = sio._debug()
      return dbg.session_pid == nil and dbg.session_running == false and state.get().status == "disconnected"
    end, "bad bridge disconnected")
    wait_for(function()
      return not pid_alive(bad_pid)
    end, "bad bridge process exited", 5000)
  end)

  step("supports Kulala-style .sio buffer workflow, unified :SocketIO, DirChanged reload, and inline error clearing", function()
    local sio_file = require("socketio.sio_file")
    vim.cmd("SocketIODisconnect")
    wait_for(function()
      return sio._debug().session_pid == nil and state.get().status == "disconnected"
    end, "disconnected before .sio test", 5000)

    if ui.is_open() then
      ui.close()
    end

    local sio_path = tmpdir .. "/requests.sio"
    local sio_lines = {
      "@url = http://127.0.0.1:" .. server_port,
      "@token = ${SOCKETIO_E2E_TOKEN}",
      "",
      "### Echo from .sio",
      "EMIT echo",
      "{",
      '  "from": "sio-file"',
      "}",
      "",
      "### Ack from .sio",
      "ACK ack:ping",
      "{",
      '  "n": 99',
      "}",
      "",
      "### Listen from .sio",
      "LISTEN custom:note",
    }
    write_file(sio_path, table.concat(sio_lines, "\n"))
    vim.cmd("edit " .. vim.fn.fnameescape(sio_path))
    local sio_buf = vim.api.nvim_get_current_buf()
    eq(vim.bo[sio_buf].filetype, "socketio", "*.sio should detect filetype=socketio")

    local mark = log_mark()
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
    feed("<CR>")
    wait_for(function()
      return sio.is_connected() and sio_file.is_split_open()
    end, ".sio <CR> auto-connects and opens live split", 6000)
    local sio_pid = sio._debug().session_pid
    local sio_socket = state.get().socket_id
    wait_after(mark, function(e)
      return e.dir == "OUT" and e.event == "echo" and e.payload == '{"from":"sio-file"}'
    end, "OUT echo from .sio", 5000)
    wait_after(mark, function(e)
      return e.dir == "IN" and e.event == "echo:reply" and e.payload_pretty:find('"from": "sio-file"', 1, true) ~= nil
    end, "IN echo:reply from .sio", 5000)
    wait_for(function()
      local split_buf = sio_file._debug().split_buf
      if not split_buf or not vim.api.nvim_buf_is_valid(split_buf) then
        return false
      end
      local text = table.concat(vim.api.nvim_buf_get_lines(split_buf, 0, -1, false), "\n")
      return text:find("OUT echo", 1, true) ~= nil and text:find("IN  echo:reply", 1, true) ~= nil
    end, ".sio live split renders OUT and IN", 5000)
    eq(vim.api.nvim_get_current_buf(), sio_buf, ".sio <CR> should keep cursor in .sio buffer")

    mark = log_mark()
    vim.api.nvim_win_set_cursor(0, { 11, 0 })
    vim.cmd("SocketIO")
    wait_after(mark, function(e)
      return e.dir == "ACK" and e.event == "ack:ping" and e.payload_pretty:find('"n": 99', 1, true) ~= nil
    end, "ACK from :SocketIO inside .sio buffer", 5000)
    eq(sio._debug().session_pid, sio_pid, "subsequent .sio block should reuse bridge process")
    eq(state.get().socket_id, sio_socket, "subsequent .sio block should reuse active socket")

    vim.api.nvim_win_set_cursor(0, { 17, 0 })
    feed("<CR>")
    wait_for(function()
      return state.has_listener("custom:note")
    end, "LISTEN block adds listener")

    sio_file.close_split()
    ok(not sio_file.is_split_open(), "response split should close cleanly")
    vim.cmd("enew!")

    -- Unified :SocketIO <target> opens UI and connects in one step
    vim.cmd("SocketIO e2e")
    wait_for(function()
      return ui.is_open() and sio.is_connected() and state.get().profile == "e2e"
    end, ":SocketIO <profile> opens UI and connects", 6000)

    -- Editing payload clears inline_error
    ui.load_emitter("echo", "{bad")
    ui.focus("payload")
    feed("<CR>")
    wait_for(function()
      return ui._debug().inline_error ~= nil
    end, "inline error shown before edit")
    vim.api.nvim_buf_set_lines(ui.buffers().payload, 0, -1, false, { '{"fixed":true}' })
    vim.cmd("doautocmd TextChanged")
    eq(ui._debug().inline_error, nil, "TextChanged should clear inline error")

    -- DirChanged reloads profiles for the new directory
    local alt_dir = vim.fn.tempname()
    vim.fn.mkdir(alt_dir, "p")
    write_file(alt_dir .. "/.socketio.json", string.format([[{
      "profiles": {
        "alt": { "url": "http://127.0.0.1:%d" }
      }
    }]], server_port))
    vim.cmd("cd " .. vim.fn.fnameescape(alt_dir))
    wait_for(function()
      return vim.tbl_contains(sio.profile_names(), "alt")
    end, "DirChanged reloads project profiles")
    vim.cmd("cd " .. vim.fn.fnameescape(tmpdir))
    wait_for(function()
      return vim.tbl_contains(sio.profile_names(), "e2e")
    end, "DirChanged restores original profiles")
    pcall(vim.fn.delete, alt_dir, "rf")

    -- SocketIONew closes float UI if open and creates a starter .sio buffer in normal window
    local new_sio = tmpdir .. "/starter.sio"
    vim.cmd("SocketIONew " .. vim.fn.fnameescape(new_sio))
    eq(ui.is_open(), false, "SocketIONew should close float UI before opening .sio buffer")
    eq(vim.bo.filetype, "socketio")
    contains(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"), "EMIT echo")
    vim.cmd("enew!")
    ui.open()
    wait_for(function()
      return ui.is_open()
    end, "UI reopened after SocketIONew test")
  end)

  step("VimLeavePre shuts down the bridge cleanly without spurious errors", function()
    vim.cmd("SocketIOConnect e2e")
    wait_for(function()
      return sio.is_connected()
    end, "connected before leave test")
    local leave_pid = sio._debug().session_pid
    ok(type(leave_pid) == "number" and pid_alive(leave_pid))
    local mark = log_mark()
    vim.cmd("doautocmd VimLeavePre")
    wait_for(function()
      local dbg = sio._debug()
      return dbg.session_pid == nil and dbg.session_running == false and state.get().status == "disconnected"
    end, "VimLeavePre closed the session")
    wait_for(function()
      return not pid_alive(leave_pid)
    end, "bridge process exited on VimLeavePre", 5000)
    eq(find_after(mark, function(e)
      return e.dir == "ERR" and e.message and e.message:find("Bridge exited unexpectedly", 1, true) ~= nil
    end), nil, "VimLeavePre must not produce a spurious unexpected-exit error")
    wait_for(function()
      return header_text():find("[DISCONNECTED]", 1, true) ~= nil
    end, "header shows disconnected after leave")
    ok(ui.is_open(), "UI buffer should remain valid after simulated leave")
    vim.cmd("SocketIOClose")
    ok(not ui.is_open(), "UI closes cleanly after leave")
  end)

  step("shuts down the E2E server without leaving orphan processes", function()
    eq(server_exit, nil, "server should still be running before shutdown")
    server_proc:write('{"cmd":"shutdown"}\n')
    wait_for(function()
      return server_exit ~= nil
    end, "E2E server exit", 5000)
    eq(server_exit.code, 0, "E2E server should exit 0")
    wait_for(function()
      return not pid_alive(server_pid)
    end, "E2E server process reaped", 4000)
    eq(pid_alive(first_pid), false, "first bridge should be gone")
    ok(sio._debug().session_pid == nil, "no bridge session should remain")
  end)
end

local ok_main, err_main = xpcall(main, debug.traceback)
cleanup()

if not ok_main then
  io.stderr:write("End-to-end tests failed:\n" .. tostring(err_main) .. "\n")
  vim.cmd("cquit 1")
end

io.stdout:write(string.format("\nEnd-to-end: %d steps passed\n", step_count))
io.stdout:flush()
