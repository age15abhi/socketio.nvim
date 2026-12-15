local config = require("socketio.config")

local M = {}

M.VALID_STATUSES = {
  disconnected = true,
  connecting = true,
  connected = true,
  reconnecting = true,
}

local DIR_HL = {
  IN = "SocketIOIn",
  OUT = "SocketIOOut",
  ACK = "SocketIOAck",
  SYS = "SocketIOSys",
  ERR = "SocketIOErr",
}

M.DIR_HL = DIR_HL

local subscribers = {}
local notify_depth = 0

local state = {}

local function history_file_path()
  local cfg = config.get()
  local configured = cfg.history_file
  if configured == false then
    return nil
  end
  if type(configured) == "string" and configured ~= "" then
    return vim.fn.expand(configured)
  end
  return vim.fn.stdpath("data") .. "/socketio_nvim/history.json"
end

local function history_entry(record)
  if type(record) ~= "table" or type(record.event) ~= "string" or vim.trim(record.event) == "" then
    return nil
  end
  local payload = record.payload
  if type(payload) ~= "string" then
    payload = nil
  end
  return {
    event = record.event,
    payload = payload,
    ack = record.ack == true,
    ts = type(record.ts) == "number" and record.ts or (os.time() * 1000),
  }
end

local function load_history()
  local path = history_file_path()
  if not path then
    return {}
  end
  local ok_read, lines = pcall(vim.fn.readfile, path)
  if not ok_read or type(lines) ~= "table" or #lines == 0 then
    return {}
  end
  local ok_decode, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_decode or type(decoded) ~= "table" then
    return {}
  end
  local out = {}
  for _, raw in ipairs(decoded) do
    local item = history_entry(raw)
    if item then
      out[#out + 1] = item
    end
  end
  local limit = math.max(1, tonumber(config.get().history_limit) or 100)
  while #out > limit do
    table.remove(out, 1)
  end
  return out
end

local function save_history(records)
  local path = history_file_path()
  if not path then
    return false
  end
  local dir = vim.fn.fnamemodify(path, ":h")
  if dir and dir ~= "" then
    pcall(vim.fn.mkdir, dir, "p")
  end
  local encoded = vim.json.encode(records or {})
  local ok, err = pcall(vim.fn.writefile, { encoded }, path)
  return ok and err == 0
end

local function fresh_state()
  local cfg = config.get()
  local listeners = {}
  local listener_set = {}
  if type(cfg.listeners) == "table" then
    for _, name in ipairs(cfg.listeners) do
      if type(name) == "string" and name ~= "" and not listener_set[name] then
        listener_set[name] = true
        listeners[#listeners + 1] = name
      end
    end
  end
  return {
    status = "disconnected",
    socket_id = nil,
    transport = nil,
    url = cfg.url,
    namespace = cfg.namespace or "/",
    path = cfg.path or "/socket.io",
    profile = nil,
    last_error = nil,
    listeners = listeners,
    listener_set = listener_set,
    on_any = cfg.on_any ~= false,
    logs = {},
    log_seq = 0,
    history = load_history(),
    saved_events = {},
    profile_data = nil,
    bridge = { running = false, ready = false, pid = nil },
    connected_at = nil,
    status_since = nil,
  }
end

state = fresh_state()
state.status_since = nil

function M.now_ms()
  local ok, sec, usec = pcall(vim.uv.gettimeofday)
  if ok and type(sec) == "number" and type(usec) == "number" then
    return sec * 1000 + math.floor(usec / 1000)
  end
  return os.time() * 1000
end

function M.format_time(ms)
  if type(ms) ~= "number" then
    ms = M.now_ms()
  end
  ms = math.floor(ms)
  local seconds = math.floor(ms / 1000)
  local millis = ms - seconds * 1000
  local date = os.date("*t", seconds)
  return string.format("%02d:%02d:%02d.%03d", date.hour or 0, date.min or 0, date.sec or 0, millis)
end

function M.get()
  return state
end

function M.reset()
  state = fresh_state()
  state.status_since = M.now_ms()
  M.notify("reset")
  return state
end

function M.subscribe(fn)
  if type(fn) ~= "function" then
    error("state.subscribe expects a function")
  end
  subscribers[#subscribers + 1] = fn
  return function()
    M.unsubscribe(fn)
  end
end

function M.unsubscribe(fn)
  for index = #subscribers, 1, -1 do
    if subscribers[index] == fn then
      table.remove(subscribers, index)
    end
  end
end

function M.notify(kind, payload)
  notify_depth = notify_depth + 1
  local snapshot = {}
  for index, fn in ipairs(subscribers) do
    snapshot[index] = fn
  end
  for _, fn in ipairs(snapshot) do
    local ok, err = pcall(fn, kind, payload)
    if not ok then
      local _ = err
    end
  end
  notify_depth = notify_depth - 1
end

function M.is_connected()
  return state.status == "connected"
end

function M.set_status(status, info)
  info = info or {}
  if not M.VALID_STATUSES[status] then
    error("Invalid Socket.IO status: " .. tostring(status))
  end
  local previous = state.status
  if info.url ~= nil then
    state.url = info.url
  end
  if info.namespace ~= nil then
    state.namespace = info.namespace
  end
  if info.path ~= nil then
    state.path = info.path
  end
  if info.profile ~= nil then
    if info.profile == false then
      state.profile = nil
      state.profile_data = nil
    else
      state.profile = info.profile
    end
  end
  if info.profile_data ~= nil then
    state.profile_data = info.profile_data
  end
  state.status = status
  if status == "connected" then
    if info.socket_id ~= nil then
      state.socket_id = info.socket_id
    end
    if info.transport ~= nil then
      state.transport = info.transport
    end
    state.last_error = nil
    if previous ~= "connected" then
      state.connected_at = M.now_ms()
    end
  elseif status == "connecting" then
    state.socket_id = nil
    state.transport = nil
    state.connected_at = nil
    state.last_error = info.error
  elseif status == "reconnecting" then
    state.socket_id = nil
    state.transport = nil
    state.connected_at = nil
    if info.error ~= nil then
      state.last_error = info.error
    end
  elseif status == "disconnected" then
    state.socket_id = nil
    state.transport = nil
    state.connected_at = nil
    if info.error ~= nil then
      state.last_error = info.error
    elseif info.keep_error ~= true then
      state.last_error = nil
    end
  end
  if previous ~= status then
    state.status_since = M.now_ms()
  end
  M.notify("status", { previous = previous, status = status })
  return previous
end

function M.set_error(message)
  state.last_error = message
  M.notify("error", message)
end

function M.clear_error()
  if state.last_error ~= nil then
    state.last_error = nil
    M.notify("error", nil)
  end
end

function M.set_bridge(info)
  info = info or {}
  for key, value in pairs(info) do
    state.bridge[key] = value
  end
  M.notify("bridge", state.bridge)
end

function M.get_listeners()
  local copy = {}
  for index, name in ipairs(state.listeners) do
    copy[index] = name
  end
  return copy
end

function M.has_listener(name)
  return state.listener_set[name] == true
end

function M.add_listener(name)
  if type(name) ~= "string" or name == "" then
    return false
  end
  if state.listener_set[name] then
    return false
  end
  state.listener_set[name] = true
  state.listeners[#state.listeners + 1] = name
  M.notify("listeners")
  return true
end

function M.remove_listener(name)
  if not state.listener_set[name] then
    return false
  end
  state.listener_set[name] = nil
  local kept = {}
  for _, existing in ipairs(state.listeners) do
    if existing ~= name then
      kept[#kept + 1] = existing
    end
  end
  state.listeners = kept
  M.notify("listeners")
  return true
end

function M.set_listeners(list)
  local listeners = {}
  local set = {}
  if type(list) == "table" then
    for _, name in ipairs(list) do
      if type(name) == "string" and name ~= "" and not set[name] then
        set[name] = true
        listeners[#listeners + 1] = name
      end
    end
  end
  state.listeners = listeners
  state.listener_set = set
  M.notify("listeners")
end

function M.set_on_any(enabled)
  state.on_any = enabled == true
  M.notify("on_any", state.on_any)
end

function M.matches_filter(entry, filter)
  if type(filter) ~= "string" or filter == "" then
    return true
  end
  if type(entry.event) ~= "string" or entry.event == "" then
    return false
  end
  local haystack = entry.event:lower()
  local needle = filter:lower()
  return haystack:find(needle, 1, true) ~= nil
end

function M.render_entry(entry)
  local timestamp = M.format_time(entry.ts)
  local badge = entry.dir or "SYS"
  local title = entry.event
  if entry.message and entry.message ~= "" then
    if title and title ~= "" then
      title = title .. " - " .. entry.message
    else
      title = entry.message
    end
  end
  title = title or ""
  if entry.dir == "ACK" and entry.meta and type(entry.meta.latency_ms) == "number" then
    local latency = string.format("(%dms)", math.floor(entry.meta.latency_ms))
    title = title ~= "" and (title .. " " .. latency) or latency
  end
  local header = string.format("%s %-3s %s", timestamp, badge, title)
  local lines = { header }
  local highlights = { DIR_HL[badge] or "SocketIOSys" }
  if type(entry.payload_pretty) == "string" and entry.payload_pretty ~= "" then
    for _, payload_line in ipairs(vim.split(entry.payload_pretty, "\n", { plain = true })) do
      lines[#lines + 1] = "  " .. payload_line
      highlights[#highlights + 1] = "SocketIOPayload"
    end
  end
  return lines, highlights
end

function M.format_entry(entry)
  local lines = M.render_entry(entry)
  return table.concat(lines, "\n")
end

function M.add_log(entry)
  entry = entry or {}
  local cfg = config.get()
  local raw_payload = entry.payload
  if raw_payload == "" then
    raw_payload = nil
  end
  local payload_pretty = nil
  if raw_payload ~= nil then
    local pretty = require("socketio.json").pretty(raw_payload)
    if pretty ~= "" then
      payload_pretty = pretty
    end
  end
  state.log_seq = state.log_seq + 1
  local item = {
    id = state.log_seq,
    ts = entry.ts or M.now_ms(),
    dir = entry.dir or "SYS",
    event = entry.event,
    message = entry.message,
    payload = raw_payload,
    payload_pretty = payload_pretty,
    meta = entry.meta,
  }
  state.logs[#state.logs + 1] = item
  local limit = math.max(1, tonumber(cfg.log_limit) or 1000)
  while #state.logs > limit do
    table.remove(state.logs, 1)
  end
  M.notify("log", item)
  return item
end

function M.clear_logs()
  state.logs = {}
  M.notify("logs_cleared")
end

function M.get_logs(opts)
  opts = opts or {}
  local filter = opts.filter
  local out = {}
  for _, entry in ipairs(state.logs) do
    if M.matches_filter(entry, filter) then
      out[#out + 1] = entry
    end
  end
  return out
end

function M.render_log(filter)
  local lines = {}
  local highlights = {}
  local row_entries = {}
  local entries = M.get_logs({ filter = filter })
  for _, entry in ipairs(entries) do
    local entry_lines, entry_highlights = M.render_entry(entry)
    for index, line in ipairs(entry_lines) do
      lines[#lines + 1] = line
      highlights[#highlights + 1] = entry_highlights[index]
      row_entries[#lines] = entry
    end
  end
  return lines, highlights, row_entries, entries
end

function M.add_history(item)
  if type(item) ~= "table" or type(item.event) ~= "string" or item.event == "" then
    return nil
  end
  local cfg = config.get()
  local record = {
    event = item.event,
    payload = item.payload,
    ack = item.ack == true,
    ts = item.ts or M.now_ms(),
  }
  state.history[#state.history + 1] = record
  local limit = math.max(1, tonumber(cfg.history_limit) or 100)
  while #state.history > limit do
    table.remove(state.history, 1)
  end
  save_history(state.history)
  M.notify("history", record)
  return record
end

function M.get_history()
  return state.history
end

function M.last_history()
  return state.history[#state.history]
end

function M.clear_history()
  state.history = {}
  save_history(state.history)
  M.notify("history")
end

function M.set_saved_events(events)
  state.saved_events = type(events) == "table" and events or {}
  M.notify("saved_events")
end

function M.get_saved_events()
  return state.saved_events
end

function M.saved_event_names()
  local names = {}
  for name in pairs(state.saved_events) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

function M.set_profile_data(data)
  state.profile_data = data
  M.notify("profiles")
end

function M.get_profile_data()
  return state.profile_data
end

return M
