local config = require("socketio.config")
local profiles = require("socketio.profiles")
local state = require("socketio.state")
local bridge = require("socketio.bridge")
local json = require("socketio.json")

local M = {}

local setup_done = false
local generation = 0
local current_session = nil
local loaded_profiles = nil
local pending_requests = {}
local request_seq = 0
local bridge_ready = false
local connect_options_current = nil
local last_stderr_line = nil

local PROFILE_FIELDS = {
  "url",
  "namespace",
  "path",
  "auth",
  "extra_headers",
  "query",
  "transports",
  "reconnection",
  "reconnection_attempts",
  "reconnection_delay",
  "reconnection_delay_max",
  "randomization_factor",
  "timeout",
  "with_credentials",
  "on_any",
  "ack_timeout",
  "listeners",
}

local function next_id(prefix)
  request_seq = request_seq + 1
  return string.format("%s-%d", prefix or "req", request_seq)
end

local function normalize_namespace(namespace)
  local value = type(namespace) == "string" and vim.trim(namespace) or ""
  if value == "" then
    return "/"
  end
  if value:sub(1, 1) ~= "/" then
    value = "/" .. value
  end
  if #value > 1 then
    value = value:gsub("/+$", "")
  end
  return value == "" and "/" or value
end

local function normalize_path(path)
  local value = type(path) == "string" and vim.trim(path) or ""
  if value == "" then
    return "/socket.io"
  end
  if value:sub(1, 1) ~= "/" then
    value = "/" .. value
  end
  return value
end

local function looks_like_url(value)
  local candidate = type(value) == "string" and vim.trim(value) or ""
  if candidate == "" then
    return false
  end
  local lower = candidate:lower()
  return candidate:match("^[%a][%w+.-]*://") ~= nil
    or lower == "localhost"
    or lower:match("^localhost[:/?#]") ~= nil
    or candidate:match("^:%d+") ~= nil
    or candidate:match("^%[[%x:%.]+%]") ~= nil
    or candidate:match("^[%w%.%-]+:%d+") ~= nil
    or candidate:match("^%d+%.%d+%.%d+%.%d+") ~= nil
end

local function normalize_listeners(list)
  local out = {}
  local seen = {}
  if type(list) == "table" then
    for _, name in ipairs(list) do
      if type(name) == "string" then
        local cleaned = vim.trim(name)
        if cleaned ~= "" and not seen[cleaned] then
          seen[cleaned] = true
          out[#out + 1] = cleaned
        end
      end
    end
  end
  return out
end

local function endpoint_label(opts)
  return config.endpoint_label(opts.url, opts.namespace)
end

local function ensure_ui()
  return require("socketio.ui")
end

local function log_profile_errors(data)
  if not data or not data.errors then
    return
  end
  for _, err in ipairs(data.errors) do
    state.add_log({ dir = "ERR", message = "Profiles: " .. tostring(err), meta = { scope = "profiles" } })
  end
end

function M.reload_profiles(opts)
  loaded_profiles = profiles.load(opts)
  state.set_profile_data(loaded_profiles)
  state.set_saved_events(loaded_profiles.events)
  return loaded_profiles
end

function M._create_autocmds()
  local group = vim.api.nvim_create_augroup("SocketIONvim", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M._on_vim_leave()
    end,
  })
  vim.api.nvim_create_autocmd("DirChanged", {
    group = group,
    callback = function()
      M.reload_profiles_and_notify()
    end,
  })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
    group = group,
    pattern = { "*.sio", "*.socketio" },
    callback = function(args)
      if vim.bo[args.buf].filetype == "" then
        vim.bo[args.buf].filetype = "socketio"
      end
      require("socketio.sio_file").attach_buffer(args.buf)
    end,
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "socketio",
    callback = function(args)
      require("socketio.sio_file").attach_buffer(args.buf)
    end,
  })
end

function M.setup(opts)
  config.setup(opts)
  setup_done = true
  generation = generation + 1
  if current_session and current_session:is_running() then
    pcall(function()
      current_session:send({ cmd = "shutdown", id = next_id("shutdown") })
    end)
    pcall(function()
      current_session:close_stdin()
    end)
    pcall(function()
      current_session:kill("sigterm")
    end)
  end
  current_session = nil
  bridge_ready = false
  pending_requests = {}
  connect_options_current = nil
  last_stderr_line = nil

  state.reset()
  state.set_bridge({ running = false, ready = false, pid = nil })

  local cfg = config.get()
  state.set_on_any(cfg.on_any ~= false)
  local data = M.reload_profiles()
  log_profile_errors(data)
  M.create_commands()
  M._create_autocmds()
  return M
end

function M.ensure_setup()
  if not setup_done then
    M.setup()
  end
end

function M.is_setup()
  return setup_done
end

local function base_connection_options()
  local cfg = config.get()
  return {
    url = cfg.url or "http://localhost:3000",
    namespace = cfg.namespace or "/",
    path = cfg.path or "/socket.io",
    auth = vim.deepcopy(cfg.auth or {}),
    extra_headers = vim.deepcopy(cfg.extra_headers or {}),
    query = vim.deepcopy(cfg.query or {}),
    transports = vim.deepcopy(cfg.transports or { "websocket" }),
    reconnection = cfg.reconnection ~= false,
    reconnection_attempts = cfg.reconnection_attempts,
    reconnection_delay = cfg.reconnection_delay,
    reconnection_delay_max = cfg.reconnection_delay_max,
    randomization_factor = cfg.randomization_factor,
    timeout = cfg.timeout,
    with_credentials = cfg.with_credentials,
    on_any = cfg.on_any ~= false,
    listeners = normalize_listeners(cfg.listeners),
    ack_timeout = cfg.ack_timeout,
  }
end

local function overlay_options(opts, source)
  if type(source) ~= "table" then
    return
  end
  for _, key in ipairs(PROFILE_FIELDS) do
    if source[key] ~= nil then
      opts[key] = vim.deepcopy(source[key])
    end
  end
end

local function finalize_options(opts)
  if type(opts.url) ~= "string" or vim.trim(opts.url) == "" then
    return nil, "A Socket.IO URL is required"
  end
  opts.url = vim.trim(opts.url)
  opts.namespace = normalize_namespace(opts.namespace)
  opts.path = normalize_path(opts.path)
  if type(opts.auth) ~= "table" then
    opts.auth = {}
  end
  if type(opts.extra_headers) ~= "table" then
    opts.extra_headers = {}
  end
  if type(opts.query) ~= "table" then
    opts.query = {}
  end
  if type(opts.transports) ~= "table" or #opts.transports == 0 then
    opts.transports = { "websocket" }
  end
  local valid_transports = {}
  for _, transport in ipairs(opts.transports) do
    if transport == "websocket" or transport == "polling" then
      valid_transports[#valid_transports + 1] = transport
    end
  end
  if #valid_transports == 0 then
    valid_transports = { "websocket" }
  end
  opts.transports = valid_transports
  opts.reconnection = opts.reconnection ~= false
  if type(opts.timeout) ~= "number" or opts.timeout <= 0 then
    opts.timeout = 10000
  end
  if type(opts.ack_timeout) ~= "number" or opts.ack_timeout <= 0 then
    opts.ack_timeout = 5000
  end
  for _, key in ipairs({ "reconnection_attempts", "reconnection_delay", "reconnection_delay_max", "randomization_factor" }) do
    if type(opts[key]) ~= "number" then
      opts[key] = nil
    end
  end
  opts.listeners = normalize_listeners(opts.listeners)
  opts.on_any = opts.on_any ~= false and opts.on_any ~= "false"
  return opts
end

function M._resolve_connect_options(target)
  local cfg = config.get()
  if not loaded_profiles then
    M.reload_profiles()
  end
  local opts = base_connection_options()
  local profile_name = nil
  local profile_data = nil
  local overrides = nil

  if type(target) == "table" then
    local normalized = config.apply_aliases(target)
    if type(normalized.profile) == "string" and normalized.profile ~= "" then
      profile_name = normalized.profile
    end
    normalized.profile = nil
    normalized.profile_data = nil
    overrides = normalized
  elseif type(target) == "string" then
    local trimmed = vim.trim(target)
    if trimmed ~= "" then
      local data = loaded_profiles
      if data and data.profiles and data.profiles[trimmed] then
        profile_name = trimmed
      elseif looks_like_url(trimmed) then
        overrides = { url = trimmed }
      else
        return nil, "Unknown profile '" .. trimmed .. "' (not a saved profile or URL)"
      end
    end
  elseif target ~= nil then
    return nil, "connect() expects a profile name, URL, options table, or nil"
  end

  if not profile_name and type(target) ~= "table" then
    local is_blank_string = type(target) == "string" and vim.trim(target) == ""
    if target == nil or is_blank_string then
      local default_name = cfg.default_profile
      if loaded_profiles and loaded_profiles.default_profile then
        default_name = loaded_profiles.default_profile
      end
      if default_name and loaded_profiles and loaded_profiles.profiles[default_name] then
        profile_name = default_name
      end
    end
  end

  if profile_name then
    profile_data = loaded_profiles and loaded_profiles.profiles and loaded_profiles.profiles[profile_name]
    if not profile_data then
      return nil, "Unknown profile '" .. tostring(profile_name) .. "'"
    end
    opts.profile = profile_name
    overlay_options(opts, profile_data)
  end
  if overrides then
    overlay_options(opts, overrides)
  end
  opts.profile_data = profile_data
  return finalize_options(opts)
end

local function bridge_connect_options(opts)
  local payload = {
    url = opts.url,
    namespace = opts.namespace,
    path = opts.path,
    auth = opts.auth or {},
    extraHeaders = opts.extra_headers or {},
    query = opts.query or {},
    transports = opts.transports,
    reconnection = opts.reconnection,
    reconnectionAttempts = opts.reconnection_attempts,
    reconnectionDelay = opts.reconnection_delay,
    reconnectionDelayMax = opts.reconnection_delay_max,
    randomizationFactor = opts.randomization_factor,
    timeout = opts.timeout,
    withCredentials = opts.with_credentials,
    listeners = state.get_listeners(),
    onAny = state.get().on_any,
  }
  return payload
end

local function reported_status_endpoint(msg)
  local opts = connect_options_current
  local namespace = msg.namespace
  if namespace == nil and opts then
    namespace = opts.namespace
  end
  namespace = namespace ~= nil and normalize_namespace(namespace) or nil
  local url = msg.url
  if opts and opts.url and (namespace == nil or namespace == normalize_namespace(opts.namespace)) then
    url = opts.url
  end
  return url, namespace
end

local function apply_bridge_status(msg)
  local current = state.get()
  local previous_status = current.status
  local previous_transport = current.transport
  local status = msg.status
  if not state.VALID_STATUSES[status] then
    return
  end
  local reported_url, reported_namespace = reported_status_endpoint(msg)
  if status == "connected" then
    state.set_status("connected", {
      socket_id = msg.socket_id,
      transport = msg.transport,
      url = reported_url,
      namespace = reported_namespace,
    })
    local updated = state.get()
    if previous_status ~= "connected" or previous_transport ~= updated.transport then
      state.add_log({
        dir = "SYS",
        message = string.format("Connected (id=%s, transport=%s)", tostring(updated.socket_id), tostring(updated.transport)),
      })
    end
  elseif status == "connecting" then
    state.set_status("connecting", { url = reported_url, namespace = reported_namespace })
    if previous_status ~= "connecting" then
      state.add_log({ dir = "SYS", message = "Connecting..." })
    end
  elseif status == "reconnecting" then
    state.set_status("reconnecting", { error = msg.error, url = reported_url, namespace = reported_namespace })
    if previous_status ~= "reconnecting" then
      local suffix = msg.error and (" (" .. tostring(msg.error) .. ")") or ""
      state.add_log({ dir = "SYS", message = "Reconnecting..." .. suffix })
    end
  elseif status == "disconnected" then
    state.set_status("disconnected", { error = msg.error, keep_error = msg.error ~= nil })
    if previous_status ~= "disconnected" then
      local parts = {}
      if msg.reason and msg.reason ~= "" then
        parts[#parts + 1] = "reason: " .. tostring(msg.reason)
      end
      if msg.error and msg.error ~= "" then
        parts[#parts + 1] = "error: " .. tostring(msg.error)
      end
      local suffix = #parts > 0 and (" (" .. table.concat(parts, ", ") .. ")") or ""
      state.add_log({ dir = "SYS", message = "Disconnected" .. suffix })
    end
  end
end

local function handle_ack(msg)
  local request = pending_requests[msg.request_id]
  pending_requests[msg.request_id] = nil
  local event = msg.event or (request and request.event)
  local payload = msg.payload
  if msg.count == 0 then
    payload = nil
  end
  local latency_ms = nil
  if request and type(request.sent_at) == "number" then
    local finished = tonumber(msg.ts) or state.now_ms()
    latency_ms = math.max(0, math.floor(finished - request.sent_at))
  end
  if msg.ok then
    state.add_log({
      dir = "ACK",
      event = event,
      payload = payload,
      ts = msg.ts,
      meta = { request_id = msg.request_id, count = msg.count, latency_ms = latency_ms },
    })
  else
    state.add_log({
      dir = "ERR",
      event = event,
      message = msg.error or "ack error",
      ts = msg.ts,
      meta = { request_id = msg.request_id, code = msg.code, latency_ms = latency_ms },
    })
  end
  if request and type(request.resolve) == "function" then
    pcall(request.resolve, msg)
  end
end

local function handle_reply(msg)
  local request = pending_requests[msg.id]
  if not request then
    return
  end
  pending_requests[msg.id] = nil
  if not msg.ok and (request.kind == "emit" or request.kind == "ack") then
    state.add_log({
      dir = "ERR",
      event = request.event,
      message = msg.error or "emit failed",
      ts = msg.ts,
      meta = { code = msg.code, request_id = msg.id },
    })
  end
  if type(request.resolve) == "function" then
    pcall(request.resolve, msg)
  end
end

local function handle_bridge_error(message, meta)
  local text = tostring(message or "Unknown bridge error")
  state.set_error(text)
  state.add_log({
    dir = "ERR",
    message = text,
    meta = meta or { scope = "bridge" },
  })
  local scope = meta and meta.scope or ""
  if scope == "connect" or scope == "reconnect" then
    vim.notify("[socketio] " .. text, vim.log.levels.ERROR)
  end
end

local function handle_bridge_message(msg)
  local mtype = msg.type
  if mtype == "ready" then
    if not current_session then
      return
    end
    bridge_ready = true
    state.set_bridge({ running = true, ready = true, pid = current_session.pid })
    local opts = connect_options_current
    if not opts then
      return
    end
    local id = next_id("connect")
    pending_requests[id] = { kind = "connect" }
    local ok, err = current_session:send({
      cmd = "connect",
      id = id,
      options = bridge_connect_options(opts),
    })
    if not ok then
      state.set_status("disconnected", { error = "Failed to send connect command: " .. tostring(err) })
      state.add_log({ dir = "ERR", message = "Failed to send connect command: " .. tostring(err) })
      current_session:kill("sigterm")
    end
  elseif mtype == "status" then
    apply_bridge_status(msg)
  elseif mtype == "event" then
    local payload = msg.payload
    if msg.count == 0 then
      payload = nil
    end
    state.add_log({
      dir = "IN",
      event = msg.event,
      payload = payload,
      ts = msg.ts,
      meta = { namespace = msg.namespace, count = msg.count },
    })
  elseif mtype == "ack" then
    handle_ack(msg)
  elseif mtype == "reply" then
    handle_reply(msg)
  elseif mtype == "error" then
    handle_bridge_error(msg.message, msg)
  elseif mtype == "pong" or mtype == "shutdown" then
    if msg.id and pending_requests[msg.id] then
      local request = pending_requests[msg.id]
      pending_requests[msg.id] = nil
      if type(request.resolve) == "function" then
        pcall(request.resolve, msg)
      end
    end
  end
end

local function handle_bridge_exit(result, session)
  if current_session == session then
    current_session = nil
  end
  bridge_ready = false
  local stderr_tail = ""
  if session and type(session.stderr_tail) == "function" then
    stderr_tail = session:stderr_tail()
  end
  if stderr_tail == "" and last_stderr_line then
    stderr_tail = last_stderr_line
  end
  state.set_bridge({ running = false, ready = false, pid = nil })

  local pending_ids = vim.tbl_keys(pending_requests)
  table.sort(pending_ids)
  for _, id in ipairs(pending_ids) do
    local request = pending_requests[id]
    if request.kind == "emit" or request.kind == "ack" then
      state.add_log({
        dir = "ERR",
        event = request.event,
        message = "Bridge exited before completion",
        meta = { code = "bridge_exit", request_id = id },
      })
    end
    if type(request.resolve) == "function" then
      pcall(request.resolve, { ok = false, error = "Bridge exited before completion", code = "bridge_exit" })
    end
  end
  pending_requests = {}

  local current = state.get()
  if current.status ~= "disconnected" then
    local code = result and result.code or -1
    local signal = result and result.signal or 0
    local message = string.format("Bridge exited unexpectedly (code=%s, signal=%s)", tostring(code), tostring(signal))
    if stderr_tail ~= "" then
      message = message .. ": " .. stderr_tail
    end
    state.set_status("disconnected", { error = message })
    state.add_log({ dir = "ERR", message = message, meta = { code = "bridge_exit" } })
    vim.notify("[socketio] " .. message, vim.log.levels.ERROR)
  else
    if current.socket_id ~= nil or current.transport ~= nil then
      state.set_status("disconnected", {})
    end
  end
end

local function ensure_bridge_ready_to_start()
  local resolved = config.resolve_bridge()
  local has_deps = config.has_bridge_deps(resolved)
  if has_deps then
    return true
  end
  local mode = resolved.auto_install
  if mode == true then
    local ok_install, install_err = M.install_bridge()
    if not ok_install then
      return nil, install_err
    end
    return true
  elseif mode ~= false and #vim.api.nvim_list_uis() > 0 then
    local choice = vim.fn.confirm(
      "socketio.nvim: Socket.IO bridge dependencies are not installed. Install now?",
      "&Yes\n&No",
      1
    )
    if choice == 1 then
      local ok_install, install_err = M.install_bridge()
      if not ok_install then
        return nil, install_err
      end
      return true
    end
  end
  return nil, "Bridge dependencies not installed; run :SocketIOInstall or: cd " .. resolved.cwd .. " && npm install"
end

function M.connect(target)
  M.ensure_setup()
  local opts, err = M._resolve_connect_options(target)
  if not opts then
    state.add_log({ dir = "ERR", message = "Connect failed: " .. tostring(err), meta = { scope = "connect" } })
    vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    return nil, err
  end

  local deps_ok, deps_err = ensure_bridge_ready_to_start()
  if not deps_ok then
    state.set_status("disconnected", { error = deps_err })
    state.add_log({ dir = "ERR", message = "Connect failed: " .. tostring(deps_err), meta = { scope = "bridge" } })
    vim.notify("[socketio] " .. tostring(deps_err), vim.log.levels.ERROR)
    return nil, deps_err
  end

  generation = generation + 1
  local gen = generation

  if current_session then
    local old = current_session
    current_session = nil
    if old:is_running() then
      pcall(function()
        old:send({ cmd = "shutdown", id = next_id("shutdown") })
      end)
      pcall(function()
        old:close_stdin()
      end)
      vim.defer_fn(function()
        if old:is_running() then
          old:kill("sigterm")
        end
      end, 300)
    end
  end
  pending_requests = {}
  bridge_ready = false
  last_stderr_line = nil
  connect_options_current = opts

  state.set_listeners(opts.listeners or {})
  state.set_on_any(opts.on_any ~= false)

  state.set_status("connecting", {
    url = opts.url,
    namespace = opts.namespace,
    path = opts.path,
    profile = opts.profile or false,
    profile_data = opts.profile_data,
  })
  local profile_note = opts.profile and (" (profile: " .. opts.profile .. ")") or ""
  state.add_log({ dir = "SYS", message = "Connecting to " .. endpoint_label(opts) .. profile_note })

  local handlers = {
    on_message = function(msg)
      if gen ~= generation then
        return
      end
      handle_bridge_message(msg)
    end,
    on_stderr = function(line, session)
      if gen ~= generation then
        return
      end
      last_stderr_line = line
      local _ = session
    end,
    on_exit = function(result, session)
      if gen ~= generation then
        return
      end
      handle_bridge_exit(result, session)
    end,
    on_error = function(message, session)
      if gen ~= generation then
        return
      end
      local _ = session
      state.add_log({ dir = "ERR", message = tostring(message), meta = { scope = "bridge" } })
    end,
  }

  local session, start_err = bridge.start({ handlers = handlers })
  if not session then
    state.set_bridge({ running = false, ready = false, pid = nil })
    state.set_status("disconnected", { error = start_err })
    state.add_log({ dir = "ERR", message = "Failed to start bridge: " .. tostring(start_err), meta = { scope = "bridge" } })
    return nil, start_err
  end

  current_session = session
  state.set_bridge({ running = true, ready = false, pid = session.pid })

  local startup_timeout = config.resolve_bridge().startup_timeout or 5000
  vim.defer_fn(function()
    if gen ~= generation then
      return
    end
    if current_session ~= session then
      return
    end
    if not bridge_ready then
      local message = "Bridge startup timed out after " .. tostring(startup_timeout) .. "ms"
      state.set_status("disconnected", { error = message })
      state.add_log({ dir = "ERR", message = message, meta = { scope = "bridge" } })
      pcall(function()
        session:kill("sigterm")
      end)
    end
  end, startup_timeout)

  return true
end

function M.disconnect()
  M.ensure_setup()
  local current = state.get()
  local previous = current.status
  local session = current_session
  local running = session ~= nil and session:is_running()

  state.set_status("disconnected", {})

  if running then
    local sent = session:send({ cmd = "disconnect", id = next_id("disconnect") })
    if not sent then
      pcall(function()
        session:close_stdin()
      end)
      pcall(function()
        session:kill("sigterm")
      end)
    end
    local shutdown_timeout = config.resolve_bridge().shutdown_timeout or 1500
    vim.defer_fn(function()
      if current_session == session and session:is_running() then
        pcall(function()
          session:close_stdin()
        end)
        pcall(function()
          session:kill("sigterm")
        end)
      end
    end, shutdown_timeout)
  elseif session then
    pcall(function()
      session:kill("sigterm")
    end)
    current_session = nil
    bridge_ready = false
    state.set_bridge({ running = false, ready = false, pid = nil })
  end

  if previous ~= "disconnected" then
    state.add_log({ dir = "SYS", message = "Disconnected" })
  end
  return true
end

function M.emit(event, payload, opts)
  M.ensure_setup()
  opts = opts or {}
  local function fail(message)
    local label = type(event) == "string" and vim.trim(event) ~= "" and vim.trim(event) or nil
    state.add_log({ dir = "ERR", event = label, message = message })
    return nil, message
  end
  if type(event) ~= "string" or vim.trim(event) == "" then
    return fail("Event name must be a non-empty string")
  end
  event = vim.trim(event)

  local payload_raw = nil
  if payload ~= nil then
    if type(payload) == "string" then
      local trimmed = vim.trim(payload)
      if trimmed ~= "" then
        local ok, _, jerr, canonical = json.validate(trimmed)
        if not ok then
          return fail("Invalid JSON payload: " .. tostring(jerr))
        end
        payload_raw = canonical
      end
    elseif type(payload) == "table" then
      local encoded
      if next(payload) == nil and getmetatable(payload) == nil then
        encoded = "{}"
      else
        local ok, result = pcall(vim.json.encode, payload)
        if not ok or type(result) ~= "string" then
          return fail("Unable to encode payload as JSON: " .. tostring(result))
        end
        encoded = result
      end
      local ok, _, jerr, canonical = json.validate(encoded)
      if not ok then
        return fail("Invalid JSON payload: " .. tostring(jerr))
      end
      payload_raw = canonical
    elseif type(payload) == "number" or type(payload) == "boolean" or payload == vim.NIL then
      local ok, encoded = pcall(vim.json.encode, payload)
      if not ok or type(encoded) ~= "string" then
        return fail("Unable to encode payload as JSON: " .. tostring(encoded))
      end
      local valid, _, jerr, canonical = json.validate(encoded)
      if not valid then
        return fail("Invalid JSON payload: " .. tostring(jerr))
      end
      payload_raw = canonical
    else
      return fail("Unsupported payload type: " .. type(payload))
    end
  end

  if state.get().status ~= "connected" then
    return fail("Not connected to a Socket.IO server")
  end
  local session = current_session
  if not session or not session:is_running() then
    return fail("Bridge is not running")
  end

  local is_ack = opts.ack == true
  local timeout = tonumber(opts.timeout)
  if not timeout or timeout <= 0 then
    timeout = connect_options_current and connect_options_current.ack_timeout or config.get().ack_timeout or 5000
  end
  if type(timeout) ~= "number" or timeout <= 0 then
    timeout = 5000
  end

  local req_id = next_id(is_ack and "ack" or "emit")
  local out_entry = state.add_log({
    dir = "OUT",
    event = event,
    payload = payload_raw,
    meta = { ack = is_ack, timeout = is_ack and timeout or nil, request_id = req_id },
  })
  state.add_history({ event = event, payload = payload_raw or "", ack = is_ack })
  pending_requests[req_id] = {
    kind = is_ack and "ack" or "emit",
    event = event,
    payload = payload_raw,
    resolve = opts.on_ack or opts.callback,
    ack = is_ack,
    sent_at = out_entry and out_entry.ts or state.now_ms(),
  }
  local message = {
    cmd = "emit",
    id = req_id,
    event = event,
    payload = payload_raw,
    ack = is_ack,
  }
  if is_ack then
    message.timeout = timeout
  end
  local ok, send_err = session:send(message)
  if not ok then
    pending_requests[req_id] = nil
    local text = "Failed to send emit: " .. tostring(send_err)
    state.add_log({ dir = "ERR", event = event, message = text, meta = { code = "send_failed" } })
    return nil, text
  end
  return req_id
end

function M.emit_with_ack(event, payload, opts)
  opts = vim.tbl_extend("force", opts or {}, { ack = true })
  return M.emit(event, payload, opts)
end

function M.listen(event)
  M.ensure_setup()
  if type(event) ~= "string" or vim.trim(event) == "" then
    local err = "Event name must be a non-empty string"
    state.add_log({ dir = "ERR", message = err })
    return nil, err
  end
  event = vim.trim(event)
  if state.has_listener(event) then
    return true
  end
  state.add_listener(event)
  if current_session and bridge_ready and current_session:is_running() then
    local ok, err = current_session:send({ cmd = "listen", id = next_id("listen"), event = event })
    if not ok then
      state.add_log({ dir = "ERR", event = event, message = "Failed to subscribe: " .. tostring(err) })
      return nil, err
    end
  end
  state.add_log({ dir = "SYS", message = "Listening for event: " .. event })
  return true
end

function M.unlisten(event)
  M.ensure_setup()
  if type(event) ~= "string" or vim.trim(event) == "" then
    local err = "Event name must be a non-empty string"
    state.add_log({ dir = "ERR", message = err })
    return nil, err
  end
  event = vim.trim(event)
  if not state.has_listener(event) then
    return true
  end
  state.remove_listener(event)
  if current_session and bridge_ready and current_session:is_running() then
    local ok, err = current_session:send({ cmd = "unlisten", id = next_id("unlisten"), event = event })
    if not ok then
      state.add_log({ dir = "ERR", event = event, message = "Failed to unsubscribe: " .. tostring(err) })
      return nil, err
    end
  end
  state.add_log({ dir = "SYS", message = "Stopped listening for event: " .. event })
  return true
end

function M.set_on_any(enabled)
  M.ensure_setup()
  local value = enabled == true
  state.set_on_any(value)
  if current_session and bridge_ready and current_session:is_running() then
    local ok, err = current_session:send({ cmd = "set_on_any", id = next_id("onany"), enabled = value })
    if not ok then
      state.add_log({ dir = "ERR", message = "Failed to update onAny: " .. tostring(err) })
      return nil, err
    end
  end
  state.add_log({ dir = "SYS", message = "onAny " .. (value and "enabled" or "disabled") })
  return value
end

function M.toggle_on_any()
  M.ensure_setup()
  return M.set_on_any(not state.get().on_any)
end

function M.reload_profiles_and_notify(opts)
  local data = M.reload_profiles(opts)
  log_profile_errors(data)
  local messages = {}
  if data.missing_env and #data.missing_env > 0 then
    local text = "Missing environment variables: " .. table.concat(data.missing_env, ", ")
    table.insert(messages, text)
    state.add_log({ dir = "ERR", message = "Profiles: " .. text, meta = { scope = "profiles" } })
  end
  if data.errors and #data.errors > 0 then
    table.insert(messages, table.concat(data.errors, "; "))
  end
  if #messages > 0 then
    pcall(vim.notify, "[socketio] Profiles: " .. table.concat(messages, "; "), vim.log.levels.WARN)
  end
  return data
end

function M.status_text()
  local st = state.get()
  local bridge_state = st.bridge or {}
  local parts = {
    string.format("[%s]", tostring(st.status or "disconnected"):upper()),
    config.endpoint_label(st.url, st.namespace),
  }
  if st.profile then
    parts[#parts + 1] = "profile=" .. tostring(st.profile)
  end
  parts[#parts + 1] = "id=" .. tostring(st.socket_id or "-")
  parts[#parts + 1] = "transport=" .. tostring(st.transport or "-")
  parts[#parts + 1] = "bridge=" .. ((bridge_state.running and "running") or "stopped")
  if bridge_state.pid then
    parts[#parts + 1] = "pid=" .. tostring(bridge_state.pid)
  end
  parts[#parts + 1] = "listeners=" .. tostring(#(st.listeners or {}))
  parts[#parts + 1] = "onAny=" .. (st.on_any and "on" or "off")
  if #(st.history or {}) > 0 then
    parts[#parts + 1] = "history=" .. tostring(#st.history)
  end
  if st.last_error and st.last_error ~= "" then
    parts[#parts + 1] = "error=" .. tostring(st.last_error):gsub("%s+", " ")
  end
  return table.concat(parts, " | ")
end

function M.statusline(opts)
  opts = opts or {}
  local st = state.get()
  local status = tostring(st.status or "disconnected")
  if status == "disconnected" and opts.hide_disconnected then
    return ""
  end
  if status == "disconnected" then
    return "SIO [DISCONNECTED]"
  end
  local label = st.profile or config.endpoint_label(st.url, st.namespace)
  return string.format("SIO [%s] %s", status:upper(), tostring(label))
end

function M.install_bridge()
  M.ensure_setup()
  local resolved = config.resolve_bridge()
  local npm = config.resolve_executable("npm")
  if not npm then
    local err = "npm executable not found; install Node.js/npm and retry"
    state.add_log({ dir = "ERR", message = "Install failed: " .. err, meta = { scope = "install" } })
    return nil, err
  end
  local ok, result = pcall(function()
    return vim.system({ npm, "install", "--no-audit", "--no-fund" }, { cwd = resolved.cwd, text = true }):wait(120000)
  end)
  if not ok then
    local err = "Failed to run npm install: " .. tostring(result)
    state.add_log({ dir = "ERR", message = "Install failed: " .. err, meta = { scope = "install" } })
    return nil, err
  end
  if type(result) ~= "table" or result.code ~= 0 then
    local detail = ""
    if type(result) == "table" then
      detail = tostring(result.stderr or result.stdout or ""):gsub("%s+$", "")
    end
    local err = "npm install failed" .. (detail ~= "" and (": " .. detail) or "")
    state.add_log({ dir = "ERR", message = "Install failed: " .. err, meta = { scope = "install" } })
    return nil, err
  end
  state.add_log({ dir = "SYS", message = "Bridge dependencies installed" })
  return true
end

function M.emit_from_range(event, line1, line2, opts)
  M.ensure_setup()
  local buf = vim.api.nvim_get_current_buf()
  local count = vim.api.nvim_buf_line_count(buf)
  local first = math.max(1, math.min(tonumber(line1) or 1, count))
  local last = math.max(first, math.min(tonumber(line2) or first, count))
  local lines = vim.api.nvim_buf_get_lines(buf, first - 1, last, false)
  local payload = vim.trim(table.concat(lines, "\n"))
  opts = opts or {}
  return M.emit(event, payload ~= "" and payload or nil, {
    ack = opts.ack == true,
    timeout = opts.timeout,
    on_ack = opts.on_ack,
  })
end

function M.show_profiles()
  M.ensure_setup()
  local data = M.reload_profiles()
  if M.is_ui_open() then
    ensure_ui().open_profile_picker()
    return data
  end
  local lines = { "Socket.IO profiles:" }
  local names = vim.tbl_keys(data.profiles or {})
  table.sort(names)
  if #names == 0 then
    lines[#lines + 1] = "  (no profiles configured)"
  end
  for _, name in ipairs(names) do
    local profile = data.profiles[name]
    local default = data.default_profile == name and " [default]" or ""
    local namespace = profile.namespace and profile.namespace ~= "/" and profile.namespace or ""
    lines[#lines + 1] = string.format(
      "  %s%s -> %s%s (%s: %s)",
      name,
      default,
      tostring(profile.url or "?"),
      namespace,
      tostring(profile._source or "?"),
      tostring(profile._path or "?")
    )
  end
  if data.default_profile then
    lines[#lines + 1] = "Default profile: " .. tostring(data.default_profile)
  end
  if data.missing_env and #data.missing_env > 0 then
    lines[#lines + 1] = "Missing environment variables: " .. table.concat(data.missing_env, ", ")
  end
  for _, err in ipairs(data.errors or {}) do
    lines[#lines + 1] = "Error: " .. tostring(err)
  end
  local saved = state.saved_event_names()
  if #saved > 0 then
    lines[#lines + 1] = "Saved events: " .. table.concat(saved, ", ")
  end
  local text = table.concat(lines, "\n")
  vim.notify(text, vim.log.levels.INFO)
  return text
end

function M.profile_names()
  if not loaded_profiles then
    M.reload_profiles()
  end
  local names = vim.tbl_keys((loaded_profiles and loaded_profiles.profiles) or {})
  table.sort(names)
  return names
end

function M.complete_profiles(lead)
  local out = {}
  for _, name in ipairs(M.profile_names()) do
    if name:sub(1, #lead) == lead then
      out[#out + 1] = name
    end
  end
  return out
end

function M.complete_events(lead)
  lead = type(lead) == "string" and lead or ""
  local out = {}
  local seen = {}
  local saved = state.get_saved_events()
  for _, name in ipairs(state.saved_event_names()) do
    local template = saved[name]
    local event = template and type(template.event) == "string" and template.event or name
    if not seen[event] and event:sub(1, #lead) == lead then
      seen[event] = true
      out[#out + 1] = event
    end
  end
  table.sort(out)
  return out
end

function M.complete_listeners(lead)
  local out = {}
  for _, name in ipairs(state.get_listeners()) do
    if name:sub(1, #lead) == lead then
      out[#out + 1] = name
    end
  end
  return out
end

function M.status()
  return state.get()
end

function M.get_state()
  return state.get()
end

function M.get_logs(opts)
  return state.get_logs(opts)
end

function M.is_connected()
  return state.is_connected()
end

function M.open()
  M.ensure_setup()
  return ensure_ui().open()
end

function M.close()
  return ensure_ui().close()
end

function M.toggle()
  M.ensure_setup()
  return ensure_ui().toggle()
end

function M.is_ui_open()
  local ok, ui = pcall(require, "socketio.ui")
  return ok and ui.is_open()
end

function M._on_vim_leave()
  local session = current_session
  if not session then
    return
  end
  generation = generation + 1
  pcall(function()
    if session:is_running() then
      session:send({ cmd = "shutdown", id = next_id("shutdown") })
    end
  end)
  pcall(function()
    session:close_stdin()
  end)
  pcall(function()
    session:wait(300)
  end)
  current_session = nil
  bridge_ready = false
  pending_requests = {}
  state.set_bridge({ running = false, ready = false, pid = nil })
  if state.get().status ~= "disconnected" then
    state.set_status("disconnected", {})
  end
end

function M._debug()
  local pending = {}
  for id, request in pairs(pending_requests) do
    pending[id] = { kind = request.kind, event = request.event }
  end
  return {
    generation = generation,
    bridge_ready = bridge_ready,
    session_pid = current_session and current_session.pid or nil,
    session_running = current_session and current_session:is_running() or false,
    stderr_tail = current_session and current_session:stderr_tail() or "",
    last_stderr_line = last_stderr_line,
    pending = pending,
    connected = state.get().status == "connected",
    socket_id = state.get().socket_id,
  }
end

local function parse_emit_args(raw)
  local trimmed = vim.trim(raw or "")
  if trimmed == "" then
    return nil, nil
  end
  local event, rest = trimmed:match("^(%S+)%s+(.*)$")
  if not event then
    return trimmed, ""
  end
  return event, vim.trim(rest)
end

local function complete_emit_event(lead, cmdline, cursorpos)
  local before = tostring(cmdline or "")
  if type(cursorpos) == "number" and cursorpos > 0 then
    before = before:sub(1, cursorpos)
  end
  local after_command = before:match("^%s*:?%s*%S+%s*(.*)$")
  if not after_command then
    return {}
  end
  if after_command:find("%s") then
    return {}
  end
  return M.complete_events(lead)
end

function M.create_commands()
  local function define(name, callback, opts)
    opts = opts or {}
    pcall(vim.api.nvim_del_user_command, name)
    vim.api.nvim_create_user_command(name, function(args)
      M.ensure_setup()
      local ok, err = xpcall(function()
        callback(args)
      end, debug.traceback)
      if not ok then
        vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
      end
    end, opts)
  end

  define("SocketIOOpen", function()
    M.open()
  end, { nargs = 0, desc = "Open the socketio.nvim interactive UI" })

  define("SocketIOClose", function()
    M.close()
  end, { nargs = 0, desc = "Close the socketio.nvim UI" })

  define("SocketIOToggle", function()
    M.toggle()
  end, { nargs = 0, desc = "Toggle the socketio.nvim UI" })

  define("SocketIOConnect", function(args)
    local target = vim.trim(args.args or "")
    if target == "" then
      target = nil
    end
    M.connect(target)
  end, {
    nargs = "?",
    complete = function(lead)
      return M.complete_profiles(lead)
    end,
    desc = "Connect to a Socket.IO server using a profile name or URL",
  })

  define("SocketIODisconnect", function()
    M.disconnect()
  end, { nargs = 0, desc = "Disconnect from the Socket.IO server" })

  local function emit_command(force_ack)
    return function(args)
      local event, payload = parse_emit_args(args.args)
      if not event then
        vim.notify("[socketio] Usage: :SocketIOEmit[!] <event> [json_payload]", vim.log.levels.ERROR)
        return
      end
      local _, err = M.emit(event, payload ~= "" and payload or nil, { ack = force_ack or args.bang == true })
      if err then
        vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
      end
    end
  end

  define("SocketIOEmit", emit_command(false), {
    nargs = "+",
    bang = true,
    complete = complete_emit_event,
    desc = "Emit a Socket.IO event with an optional JSON payload (! waits for acknowledgement)",
  })

  define("SocketIOEmitAck", emit_command(true), {
    nargs = "+",
    bang = true,
    complete = complete_emit_event,
    desc = "Emit a Socket.IO event and wait for an acknowledgement",
  })

  define("SocketIOEmitSelection", function(args)
    local event = vim.trim(args.args or "")
    if event == "" then
      vim.notify("[socketio] Usage: :SocketIOEmitSelection <event>", vim.log.levels.ERROR)
      return
    end
    local _, err = M.emit_from_range(event, args.line1, args.line2, { ack = args.bang == true })
    if err then
      vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    end
  end, {
    nargs = 1,
    range = true,
    bang = true,
    complete = function(lead)
      return M.complete_events(lead)
    end,
    desc = "Emit selected lines as the JSON payload for a Socket.IO event",
  })

  define("SocketIOListen", function(args)
    local _, err = M.listen(args.args)
    if err then
      vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    end
  end, { nargs = 1, desc = "Listen for a Socket.IO event" })

  define("SocketIOUnlisten", function(args)
    local _, err = M.unlisten(args.args)
    if err then
      vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    end
  end, {
    nargs = 1,
    complete = function(lead)
      return M.complete_listeners(lead)
    end,
    desc = "Stop listening for a Socket.IO event",
  })

  define("SocketIOOnAny", function(args)
    local value = vim.trim(args.args or ""):lower()
    local result, err
    if value == "" or value == "toggle" then
      result, err = M.toggle_on_any()
    elseif value == "on" or value == "true" or value == "1" then
      result, err = M.set_on_any(true)
    elseif value == "off" or value == "false" or value == "0" then
      result, err = M.set_on_any(false)
    else
      vim.notify("[socketio] Usage: :SocketIOOnAny [on|off|toggle]", vim.log.levels.ERROR)
      return
    end
    if result == nil and err then
      vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    end
  end, {
    nargs = "?",
    complete = function(lead)
      local out = {}
      for _, item in ipairs({ "on", "off", "toggle" }) do
        if item:sub(1, #lead) == lead then
          out[#out + 1] = item
        end
      end
      return out
    end,
    desc = "Enable, disable, or toggle the onAny wildcard listener",
  })

  define("SocketIOClear", function(args)
    local target = vim.trim(args.args or ""):lower()
    if target == "" or target == "log" or target == "logs" then
      state.clear_logs()
    elseif target == "history" then
      state.clear_history()
    elseif target == "all" then
      state.clear_logs()
      state.clear_history()
    else
      vim.notify("[socketio] Usage: :SocketIOClear [logs|history|all]", vim.log.levels.ERROR)
    end
  end, {
    nargs = "?",
    complete = function(lead)
      local out = {}
      for _, item in ipairs({ "logs", "history", "all" }) do
        if item:sub(1, #lead) == lead then
          out[#out + 1] = item
        end
      end
      return out
    end,
    desc = "Clear the event log, emit history, or both",
  })

  define("SocketIOStatus", function()
    vim.notify("[socketio] " .. M.status_text(), vim.log.levels.INFO)
  end, { nargs = 0, desc = "Show current Socket.IO connection status" })

  define("SocketIOInstall", function()
    local ok, err = M.install_bridge()
    if not ok then
      vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    else
      vim.notify("[socketio] Bridge dependencies installed", vim.log.levels.INFO)
    end
  end, { nargs = 0, desc = "Install bridge npm dependencies" })

  define("SocketIOProfiles", function()
    M.show_profiles()
  end, { nargs = 0, desc = "Show saved Socket.IO profiles and saved events" })

  define("SocketIOReloadProfiles", function()
    M.reload_profiles_and_notify()
  end, { nargs = 0, desc = "Reload Socket.IO profiles from user and project files" })

  define("SocketIORun", function(args)
    require("socketio.sio_file").run_at_cursor({ ack = args.bang == true })
  end, { nargs = 0, bang = true, desc = "Run the Socket.IO request block under cursor in a .sio buffer" })

  define("SocketIONew", function(args)
    local sio_file = require("socketio.sio_file")
    if M.is_ui_open() then
      M.close()
    end
    local raw = vim.trim(args.args or "")
    local target = raw ~= "" and raw or "events.sio"
    if not target:match("%.sio$") and not target:match("%.socketio$") then
      target = target .. ".sio"
    end
    local abs = vim.fn.fnamemodify(vim.fn.expand(target), ":p")
    vim.cmd("edit " .. vim.fn.fnameescape(abs))
    local buf = vim.api.nvim_get_current_buf()
    local line_count = vim.api.nvim_buf_line_count(buf)
    local first_line = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
    if vim.fn.filereadable(abs) == 0 and line_count == 1 and first_line == "" then
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, sio_file.starter_lines())
    end
    vim.bo[buf].filetype = "socketio"
    sio_file.attach_buffer(buf)
  end, { nargs = "?", complete = "file", desc = "Open or create a starter .sio Socket.IO file" })

  define("SocketIO", function(args)
    local target = vim.trim(args.args or "")
    if target == "" then
      local bufname = vim.api.nvim_buf_get_name(0)
      local is_sio = vim.bo.filetype == "socketio"
        or bufname:match("%.sio$") ~= nil
        or bufname:match("%.socketio$") ~= nil
      if is_sio then
        require("socketio.sio_file").run_at_cursor({ ack = args.bang == true })
      else
        M.toggle()
      end
      return
    end
    M.open()
    M.connect(target)
  end, {
    nargs = "?",
    bang = true,
    complete = function(lead)
      return M.complete_profiles(lead)
    end,
    desc = "Smart Socket.IO entry point: run .sio block under cursor, connect + open UI, or toggle UI",
  })
end

return M
