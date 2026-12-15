local config = require("socketio.config")
local json = require("socketio.json")
local state = require("socketio.state")

local M = {}

local HEADER_KEYS = {
  ack = "ack",
  timeout = "timeout",
  acktimeout = "ack_timeout",
  ack_timeout = "ack_timeout",
  url = "url",
  namespace = "namespace",
  path = "path",
  profile = "profile",
  token = "token",
  auth = "auth",
  headers = "extra_headers",
  extraheaders = "extra_headers",
  extra_headers = "extra_headers",
  query = "query",
  transports = "transports",
  reconnection = "reconnection",
}

local DIRECTIVE_MAP = {
  EMIT = "emit",
  ACK = "ack",
  LISTEN = "listen",
  UNLISTEN = "unlisten",
  CONNECT = "connect",
  DISCONNECT = "disconnect",
}

local split_ui = {
  buf = nil,
  win = nil,
  unsubscribe = nil,
  augroup = nil,
  refresh_scheduled = false,
  refresh_full = false,
  rendered_lines = {},
  rendered_ids = {},
  line_entries = {},
  last_sig = nil,
  paused = false,
  ns = vim.api.nvim_create_namespace("socketio-sio-split"),
}

local pending_run = nil
local run_seq = 0
local last_conn_signature = nil

local function trim(text)
  if type(text) ~= "string" then
    return ""
  end
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function is_comment_line(line)
  return line:match("^%s*#[^#]") ~= nil or line:match("^%s*#$") ~= nil or line:match("^%s*//") ~= nil
end

local function is_divider_line(line)
  return line:match("^%s*###") ~= nil
end

local function random_uuid()
  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  return (template:gsub("[xy]", function(ch)
    local v = (ch == "x") and math.random(0, 15) or math.random(8, 11)
    return string.format("%x", v)
  end))
end

local function dynamic_var(name)
  if name == "$timestamp" then
    return tostring(state.now_ms())
  elseif name == "$unix" then
    return tostring(os.time())
  elseif name == "$iso" then
    return tostring(os.date("!%Y-%m-%dT%H:%M:%SZ"))
  elseif name == "$randomInt" then
    return tostring(math.random(1, 1000000))
  elseif name == "$uuid" then
    return random_uuid()
  end
  return nil
end

local function interpolate_text(text, vars, missing_env, depth)
  if type(text) ~= "string" then
    return ""
  end
  depth = depth or 0
  if depth > 6 then
    return text
  end
  local out = text:gsub("%${([%w_]+)}", function(name)
    local env_val = vim.env[name]
    if env_val == nil then
      if missing_env then
        missing_env[name] = true
      end
      return ""
    end
    return env_val
  end)
  out = out:gsub("{{(%$?[%w_.-]+)}}", function(name)
    local dyn = dynamic_var(name)
    if dyn ~= nil then
      return dyn
    end
    local val = vars and vars[name]
    if val ~= nil then
      return interpolate_text(tostring(val), vars, missing_env, depth + 1)
    end
    return "{{" .. name .. "}}"
  end)
  return out
end

local function parse_var_line(line)
  local name, value = line:match("^%s*@([A-Za-z_][A-Za-z0-9_]*)%s*=%s*(.*)$")
  if not name then
    return nil
  end
  return name, trim(value)
end

local function parse_header_line(line)
  local key, value = line:match("^%s*([A-Za-z_][A-Za-z0-9_-]*)%s*:%s*(.*)$")
  if not key then
    return nil
  end
  local canonical = HEADER_KEYS[key:lower():gsub("-", "_")]
  if not canonical then
    return nil
  end
  return canonical, trim(value)
end

local function parse_directive_line(line)
  local trimmed = trim(line)
  if trimmed == "" then
    return nil
  end
  local word, rest = trimmed:match("^(%S+)%s*(.*)$")
  if not word then
    return nil
  end
  local action = DIRECTIVE_MAP[word:upper()]
  if action then
    return action, trim(rest)
  end
  return nil
end

local function looks_like_json_start(line)
  local trimmed = trim(line)
  if trimmed == "" then
    return false
  end
  local first = trimmed:sub(1, 1)
  if first == "{" or first == "[" or first == '"' or first == "-" or first:match("%d") then
    return true
  end
  if trimmed == "true" or trimmed == "false" or trimmed == "null" then
    return true
  end
  return false
end

local function parse_block(raw_lines, start_line, end_line, title, file_vars)
  local vars = vim.deepcopy(file_vars or {})
  local headers = {}
  local action = nil
  local event = ""
  local body_lines = {}
  local in_body = false

  for _, line in ipairs(raw_lines) do
    local trimmed = trim(line)
    if in_body then
      body_lines[#body_lines + 1] = line
    elseif trimmed == "" or is_comment_line(line) then
      -- skip leading comments/whitespace before body
    else
      local vname, vval = parse_var_line(line)
      if vname and not action then
        vars[vname] = vval
      elseif vname and action then
        vars[vname] = vval
      elseif not action then
        local dir_action, dir_target = parse_directive_line(line)
        if dir_action then
          action = dir_action
          event = dir_target
        else
          local hkey, hval = parse_header_line(line)
          if hkey then
            headers[hkey] = hval
          elseif looks_like_json_start(line) then
            in_body = true
            body_lines[#body_lines + 1] = line
          else
            action = "emit"
            event = trimmed
          end
        end
      else
        local hkey, hval = parse_header_line(line)
        if hkey and not looks_like_json_start(line) then
          headers[hkey] = hval
        else
          in_body = true
          body_lines[#body_lines + 1] = line
        end
      end
    end
  end

  while #body_lines > 0 and trim(body_lines[#body_lines]) == "" do
    table.remove(body_lines)
  end
  local raw_body = trim(table.concat(body_lines, "\n"))

  return {
    start_line = start_line,
    end_line = end_line,
    title = title or "",
    vars = vars,
    headers = headers,
    action = action,
    event = event,
    raw_payload = raw_body ~= "" and raw_body or nil,
  }
end

function M.parse(input)
  local lines
  if type(input) == "string" then
    lines = vim.split(input, "\n", { plain = true })
  elseif type(input) == "table" then
    lines = input
  else
    return { vars = {}, blocks = {} }
  end

  local file_vars = {}
  local sections = {}
  local current = nil
  local saw_divider = false

  for lnum, line in ipairs(lines) do
    if is_divider_line(line) then
      saw_divider = true
      if current then
        current.end_line = lnum - 1
        sections[#sections + 1] = current
      end
      local title = trim(line:gsub("^%s*###%s*", ""))
      current = {
        start_line = lnum,
        end_line = lnum,
        title = title,
        lines = {},
      }
    elseif current then
      current.lines[#current.lines + 1] = line
      current.end_line = lnum
    else
      local trimmed = trim(line)
      if trimmed == "" or is_comment_line(line) then
        -- preamble whitespace/comment
      else
        local vname, vval = parse_var_line(line)
        if vname then
          file_vars[vname] = vval
        else
          current = {
            start_line = lnum,
            end_line = lnum,
            title = "",
            lines = { line },
          }
        end
      end
    end
  end

  if current then
    current.end_line = #lines
    sections[#sections + 1] = current
  end

  local blocks = {}
  for _, sec in ipairs(sections) do
    local parsed = parse_block(sec.lines, sec.start_line, sec.end_line, sec.title, file_vars)
    if parsed.action or parsed.raw_payload or next(parsed.headers) ~= nil or (not saw_divider and parsed.title ~= "") then
      blocks[#blocks + 1] = parsed
    elseif parsed.title ~= "" then
      blocks[#blocks + 1] = parsed
    end
  end

  return {
    vars = file_vars,
    blocks = blocks,
  }
end

function M.block_at_line(input, line_num)
  local doc = M.parse(input)
  local target = tonumber(line_num) or 1
  for _, block in ipairs(doc.blocks) do
    if target >= block.start_line and target <= block.end_line then
      return block, doc
    end
  end
  for index = #doc.blocks, 1, -1 do
    if doc.blocks[index].start_line <= target then
      return doc.blocks[index], doc
    end
  end
  return doc.blocks[1], doc
end

local function parse_bool(value)
  if type(value) == "boolean" then
    return value
  end
  if type(value) ~= "string" then
    return nil
  end
  local lower = trim(value):lower()
  if lower == "true" or lower == "yes" or lower == "1" then
    return true
  elseif lower == "false" or lower == "no" or lower == "0" then
    return false
  end
  return nil
end

local function parse_json_object(raw, label)
  local trimmed = trim(raw)
  if trimmed == "" then
    return nil
  end
  local ok, decoded, err = json.validate(trimmed)
  if not ok then
    return nil, label .. " must be valid JSON: " .. tostring(err)
  end
  if type(decoded) ~= "table" then
    return nil, label .. " must be a JSON object"
  end
  return decoded
end

local function parse_transports(raw)
  local trimmed = trim(raw)
  if trimmed == "" then
    return nil
  end
  if trimmed:sub(1, 1) == "[" then
    local ok, decoded = json.validate(trimmed)
    if ok and type(decoded) == "table" then
      return decoded
    end
  end
  local list = {}
  for part in trimmed:gmatch("[^,%s]+") do
    if part == "websocket" or part == "polling" then
      list[#list + 1] = part
    end
  end
  return #list > 0 and list or nil
end

function M.resolve_block(block, doc, opts)
  opts = opts or {}
  if not block then
    return nil, "No Socket.IO block found under cursor"
  end
  if not block.action then
    return nil, "Block has no EMIT, ACK, LISTEN, UNLISTEN, CONNECT, or DISCONNECT line"
  end

  local vars = vim.deepcopy((doc and doc.vars) or {})
  for k, v in pairs(block.vars or {}) do
    vars[k] = v
  end

  local missing_env = {}
  local resolved_vars = {}
  for k, v in pairs(vars) do
    resolved_vars[k] = interpolate_text(v, vars, missing_env)
  end

  local function val(key)
    local raw = block.headers and block.headers[key]
    if raw == nil then
      raw = resolved_vars[key]
    end
    if raw == nil then
      return nil
    end
    return trim(interpolate_text(raw, resolved_vars, missing_env))
  end

  local event = trim(interpolate_text(block.event or "", resolved_vars, missing_env))
  local payload = nil
  if block.raw_payload and block.raw_payload ~= "" then
    payload = interpolate_text(block.raw_payload, resolved_vars, missing_env)
  end

  local ack = block.action == "ack" or opts.ack == true
  local header_ack = parse_bool(val("ack"))
  if opts.ack == true then
    ack = true
  elseif header_ack ~= nil and block.action ~= "ack" then
    ack = header_ack
  end

  local timeout = tonumber(val("timeout")) or tonumber(val("ack_timeout"))

  local conn = {}
  local has_conn_override = false
  for _, pair in ipairs({
    { "profile", "profile" },
    { "url", "url" },
    { "namespace", "namespace" },
    { "path", "path" },
  }) do
    local v = val(pair[1])
    if v and v ~= "" then
      conn[pair[2]] = v
      has_conn_override = true
    end
  end

  local token = val("token")
  local auth_raw = val("auth")
  if auth_raw and auth_raw ~= "" then
    local parsed, err = parse_json_object(auth_raw, "auth")
    if not parsed then
      return nil, err
    end
    conn.auth = parsed
    has_conn_override = true
  elseif token and token ~= "" then
    conn.auth = { token = token }
    has_conn_override = true
  end

  local headers_raw = val("extra_headers") or val("headers")
  if headers_raw and headers_raw ~= "" then
    local parsed, err = parse_json_object(headers_raw, "headers")
    if not parsed then
      return nil, err
    end
    conn.extra_headers = parsed
    has_conn_override = true
  end

  local query_raw = val("query")
  if query_raw and query_raw ~= "" then
    local parsed, err = parse_json_object(query_raw, "query")
    if not parsed then
      return nil, err
    end
    conn.query = parsed
    has_conn_override = true
  end

  local transports_raw = val("transports")
  if transports_raw and transports_raw ~= "" then
    local parsed = parse_transports(transports_raw)
    if parsed then
      conn.transports = parsed
      has_conn_override = true
    end
  end

  local reconn = parse_bool(val("reconnection"))
  if reconn ~= nil then
    conn.reconnection = reconn
    has_conn_override = true
  end

  local ack_timeout = tonumber(val("ack_timeout"))
  if ack_timeout and ack_timeout > 0 then
    conn.ack_timeout = ack_timeout
  end

  local missing_list = vim.tbl_keys(missing_env)
  table.sort(missing_list)

  return {
    action = block.action,
    event = event,
    payload = payload,
    ack = ack,
    timeout = timeout,
    connection = has_conn_override and conn or nil,
    missing_env = missing_list,
    title = block.title,
  }
end

local function conn_signature(target)
  local sio = require("socketio")
  local opts, err = sio._resolve_connect_options(target)
  if not opts then
    return nil, err
  end
  local encoded = vim.json.encode({
    profile = opts.profile or "",
    url = opts.url,
    namespace = opts.namespace,
    path = opts.path,
    auth = opts.auth or {},
    extra_headers = opts.extra_headers or {},
    query = opts.query or {},
    transports = opts.transports or {},
  })
  return encoded
end

local function set_buf_lines(buf, lines)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.bo[buf].modifiable = true
  vim.bo[buf].readonly = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true
end

function M.is_split_open()
  return split_ui.win ~= nil
    and vim.api.nvim_win_is_valid(split_ui.win)
    and split_ui.buf ~= nil
    and vim.api.nvim_buf_is_valid(split_ui.buf)
end

function M.close_split()
  if split_ui.unsubscribe then
    split_ui.unsubscribe()
    split_ui.unsubscribe = nil
  end
  if split_ui.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, split_ui.augroup)
    split_ui.augroup = nil
  end
  if split_ui.win and vim.api.nvim_win_is_valid(split_ui.win) then
    pcall(vim.api.nvim_win_close, split_ui.win, true)
  end
  if split_ui.buf and vim.api.nvim_buf_is_valid(split_ui.buf) then
    pcall(vim.api.nvim_buf_delete, split_ui.buf, { force = true })
  end
  split_ui.win = nil
  split_ui.buf = nil
  split_ui.rendered_lines = {}
  split_ui.rendered_ids = {}
  split_ui.line_entries = {}
  split_ui.last_sig = nil
  split_ui.refresh_scheduled = false
  split_ui.refresh_full = false
  return true
end

local function split_header_line()
  local st = state.get()
  local label = config.endpoint_label(st.url, st.namespace)
  local paused = split_ui.paused and " | [PAUSED]" or ""
  return string.format(
    "socketio.nvim [%s] %s%s  |  q close  x clear  y yank  P pause  u full-ui",
    tostring(st.status or "disconnected"):upper(),
    label,
    paused
  )
end

function M.refresh_split(full)
  if not M.is_split_open() then
    return
  end
  if split_ui.paused and not full then
    set_buf_lines(split_ui.buf, vim.list_extend({ split_header_line(), string.rep("-", 40) }, split_ui.rendered_lines))
    return
  end
  local entries = state.get_logs()
  local last_id = entries[#entries] and entries[#entries].id or 0
  local st = state.get()
  local sig = table.concat({ tostring(#entries), tostring(last_id), tostring(st.status), tostring(st.socket_id), tostring(split_ui.paused) }, ":")
  if not full and sig == split_ui.last_sig then
    return
  end
  split_ui.last_sig = sig

  local body_lines, highlights, row_entries = state.render_log()
  if #body_lines == 0 then
    body_lines = { "No events yet. Put cursor on a block and press <CR>." }
    highlights = { "SocketIOHint" }
    row_entries = {}
  end

  local lines = { split_header_line(), string.rep("-", 40) }
  local all_hl = { "SocketIOHeader", "SocketIOSys" }
  local mapped_entries = {}
  for idx, line in ipairs(body_lines) do
    lines[#lines + 1] = line
    all_hl[#all_hl + 1] = highlights[idx]
    mapped_entries[#lines] = row_entries[idx]
  end

  local old_count = vim.api.nvim_buf_line_count(split_ui.buf)
  local cursor_row = vim.api.nvim_win_get_cursor(split_ui.win)[1]
  local stick = cursor_row >= old_count

  set_buf_lines(split_ui.buf, lines)
  split_ui.rendered_lines = body_lines
  split_ui.line_entries = mapped_entries

  pcall(vim.api.nvim_buf_clear_namespace, split_ui.buf, split_ui.ns, 0, -1)
  for row, line in ipairs(lines) do
    local hl = all_hl[row]
    if hl and line ~= "" then
      pcall(vim.api.nvim_buf_set_extmark, split_ui.buf, split_ui.ns, row - 1, 0, {
        end_col = #line,
        hl_group = hl,
        priority = 100,
      })
    end
  end

  local target_row = stick and #lines or math.min(cursor_row, #lines)
  pcall(vim.api.nvim_win_set_cursor, split_ui.win, { math.max(1, target_row), 0 })
end

local function schedule_split_refresh(full)
  if not M.is_split_open() then
    return
  end
  if full then
    split_ui.refresh_full = true
  end
  if split_ui.refresh_scheduled then
    return
  end
  split_ui.refresh_scheduled = true
  vim.schedule(function()
    split_ui.refresh_scheduled = false
    if M.is_split_open() then
      M.refresh_split(split_ui.refresh_full)
    end
    split_ui.refresh_full = false
  end)
end

local function split_keymaps(buf)
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = desc })
  end
  map("q", function()
    M.close_split()
  end, "Close response split")
  map("x", function()
    state.clear_logs()
    M.refresh_split(true)
  end, "Clear log")
  map("P", function()
    split_ui.paused = not split_ui.paused
    M.refresh_split(not split_ui.paused)
  end, "Pause or resume updates")
  map("u", function()
    M.close_split()
    require("socketio").open()
  end, "Open full interactive UI")
  map("y", function()
    if not M.is_split_open() then
      return
    end
    local row = vim.api.nvim_win_get_cursor(split_ui.win)[1]
    local entry = split_ui.line_entries[row]
    if not entry then
      vim.notify("[socketio] No log entry under cursor", vim.log.levels.WARN)
      return
    end
    local text = entry.payload or entry.message or entry.event or ""
    vim.fn.setreg('"', text)
    pcall(vim.fn.setreg, "0", text)
    if vim.fn.has("clipboard") == 1 then
      pcall(vim.fn.setreg, "+", text)
    end
    vim.notify("[socketio] Yanked payload" .. (entry.event and (" for " .. entry.event) or ""), vim.log.levels.INFO)
  end, "Yank payload under cursor")
end

function M.open_split()
  if M.is_split_open() then
    M.refresh_split(true)
    return split_ui.win
  end

  pcall(function()
    require("socketio.ui").ensure_highlights()
  end)

  local caller_win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modeline = false
  vim.bo[buf].filetype = "socketio-log"
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true

  local columns = tonumber(vim.o.columns) or 80
  local split_pos = config.get().ui and config.get().ui.split_position
  local use_vsplit = split_pos == "right" or split_pos == "vsplit" or (split_pos == nil and columns >= 90)
  if use_vsplit then
    vim.cmd("botright vsplit")
  else
    vim.cmd("botright split")
  end
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].cursorline = true

  split_ui.buf = buf
  split_ui.win = win
  split_keymaps(buf)

  split_ui.augroup = vim.api.nvim_create_augroup("SocketIOSioSplit", { clear = true })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = split_ui.augroup,
    callback = function(args)
      if tonumber(args.match) == split_ui.win then
        vim.schedule(function()
          M.close_split()
        end)
      end
    end,
  })
  split_ui.unsubscribe = state.subscribe(function()
    schedule_split_refresh(false)
  end)

  if vim.api.nvim_win_is_valid(caller_win) then
    vim.api.nvim_set_current_win(caller_win)
  end
  M.refresh_split(true)
  return win
end

local function cancel_pending_run()
  if pending_run then
    if pending_run.unsub then
      pcall(pending_run.unsub)
    end
    pending_run = nil
  end
end

local function execute_resolved(resolved)
  local sio = require("socketio")
  local action = resolved.action
  if action == "emit" or action == "ack" then
    if resolved.event == "" then
      local err = "Event name must be a non-empty string"
      state.add_log({ dir = "ERR", message = err })
      return nil, err
    end
    local payload = resolved.payload and resolved.payload ~= "" and json.compact(resolved.payload) or nil
    return sio.emit(resolved.event, payload, {
      ack = resolved.ack,
      timeout = resolved.timeout,
    })
  elseif action == "listen" then
    return sio.listen(resolved.event)
  elseif action == "unlisten" then
    return sio.unlisten(resolved.event)
  elseif action == "connect" then
    return true
  elseif action == "disconnect" then
    return sio.disconnect()
  end
  return nil, "Unsupported action: " .. tostring(action)
end

function M.run_resolved(resolved, opts)
  opts = opts or {}
  local sio = require("socketio")
  sio.ensure_setup()

  if resolved.missing_env and #resolved.missing_env > 0 then
    local msg = "Missing environment variables: " .. table.concat(resolved.missing_env, ", ")
    state.add_log({ dir = "ERR", message = msg, meta = { scope = "sio_file" } })
    vim.notify("[socketio] " .. msg, vim.log.levels.WARN)
  end

  if opts.open_split ~= false and not sio.is_ui_open() then
    M.open_split()
  end

  if resolved.action == "disconnect" then
    cancel_pending_run()
    last_conn_signature = nil
    return sio.disconnect()
  end

  local connect_target = resolved.connection
  if resolved.action == "connect" and resolved.event ~= "" then
    connect_target = resolved.event
  end

  local need_connect = false
  local target_sig = nil
  if resolved.action == "connect" then
    need_connect = true
    target_sig = conn_signature(connect_target)
  elseif not sio.is_connected() then
    need_connect = true
    target_sig = conn_signature(connect_target)
  elseif connect_target ~= nil then
    local sig, sig_err = conn_signature(connect_target)
    if not sig then
      state.add_log({ dir = "ERR", message = tostring(sig_err) })
      return nil, sig_err
    end
    target_sig = sig
    if sig ~= last_conn_signature then
      need_connect = true
    end
  end

  if not need_connect then
    return execute_resolved(resolved)
  end

  cancel_pending_run()
  run_seq = run_seq + 1
  local seq = run_seq

  local done = false
  local unsub = nil
  local function finish_ok()
    if done or seq ~= run_seq then
      return
    end
    done = true
    if unsub then
      unsub()
    end
    pending_run = nil
    last_conn_signature = target_sig
    local _, exec_err = execute_resolved(resolved)
    if exec_err then
      vim.notify("[socketio] " .. tostring(exec_err), vim.log.levels.ERROR)
    end
  end

  local function finish_err(err_msg)
    if done or seq ~= run_seq then
      return
    end
    done = true
    if unsub then
      unsub()
    end
    pending_run = nil
    if err_msg then
      vim.notify("[socketio] " .. tostring(err_msg), vim.log.levels.ERROR)
    end
  end

  unsub = state.subscribe(function(kind)
    if done or seq ~= run_seq then
      return
    end
    local st = state.get()
    if st.status == "connected" then
      finish_ok()
    elseif kind == "status" and st.status == "disconnected" and st.last_error then
      finish_err(st.last_error)
    elseif kind == "error" and st.last_error and st.status ~= "reconnecting" then
      finish_err(st.last_error)
    end
  end)

  pending_run = { seq = seq, unsub = unsub }

  vim.defer_fn(function()
    if not done and seq == run_seq then
      finish_err("Timed out waiting for connection before running block")
    end
  end, 15000)

  local ok_conn, conn_err = sio.connect(connect_target)
  if not ok_conn then
    finish_err(conn_err or "Connection failed")
    return nil, conn_err
  end
  if state.get().status == "connected" then
    finish_ok()
  end
  return true
end

function M.run_at_cursor(opts)
  opts = opts or {}
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local block, doc = M.block_at_line(lines, row)
  local resolved, err = M.resolve_block(block, doc, opts)
  if not resolved then
    state.add_log({ dir = "ERR", message = tostring(err) })
    vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
    return nil, err
  end
  return M.run_resolved(resolved, opts)
end

function M.jump_block(delta)
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local doc = M.parse(lines)
  if #doc.blocks == 0 then
    return false
  end
  local row = vim.api.nvim_win_get_cursor(0)[1]
  if (delta or 1) >= 0 then
    for _, block in ipairs(doc.blocks) do
      if block.start_line > row then
        vim.api.nvim_win_set_cursor(0, { block.start_line, 0 })
        return true
      end
    end
    vim.api.nvim_win_set_cursor(0, { doc.blocks[1].start_line, 0 })
    return true
  else
    for index = #doc.blocks, 1, -1 do
      if doc.blocks[index].start_line < row then
        vim.api.nvim_win_set_cursor(0, { doc.blocks[index].start_line, 0 })
        return true
      end
    end
    vim.api.nvim_win_set_cursor(0, { doc.blocks[#doc.blocks].start_line, 0 })
    return true
  end
end

function M.attach_buffer(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.b[buf].socketio_sio_attached then
    return
  end
  vim.b[buf].socketio_sio_attached = true
  vim.bo[buf].commentstring = "# %s"

  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = desc })
  end

  map("n", "<CR>", function()
    M.run_at_cursor()
  end, "Run Socket.IO block under cursor")

  map({ "n", "i" }, "<C-s>", function()
    M.run_at_cursor()
  end, "Run Socket.IO block under cursor")

  map({ "n", "i" }, "<C-a>", function()
    M.run_at_cursor({ ack = true })
  end, "Run Socket.IO block with acknowledgement")

  map("n", "]]", function()
    M.jump_block(1)
  end, "Next Socket.IO block")

  map("n", "[[", function()
    M.jump_block(-1)
  end, "Previous Socket.IO block")
end

function M.starter_lines()
  return {
    "# Socket.IO requests (put cursor on any block and press <CR>)",
    "@url = http://localhost:3000",
    "@namespace = /",
    "# @token = ${SOCKETIO_TOKEN}",
    "",
    "### Send an echo event",
    "EMIT echo",
    "{",
    '  "hello": "world"',
    "}",
    "",
    "### Send an event and wait for acknowledgement",
    "ACK ping",
    "{",
    '  "timestamp": {{$timestamp}}',
    "}",
    "",
    "### Subscribe to a server event",
    "LISTEN server:hello",
  }
end

function M._debug()
  return {
    split_open = M.is_split_open(),
    split_win = split_ui.win,
    split_buf = split_ui.buf,
    last_conn_signature = last_conn_signature,
    paused = split_ui.paused,
  }
end

return M
