local sio = require("socketio")
local state = require("socketio.state")
local config = require("socketio.config")
local json = require("socketio.json")

local M = {}

local PANES = { "event", "payload", "log" }
local FOCUS_ORDER = { "event", "payload", "log" }
local WINDOW_NAMES = { "header", "event", "payload", "log", "footer" }

local ui = {
  open = false,
  closing = false,
  relayouting = false,
  header = { buf = nil, win = nil },
  event = { buf = nil, win = nil },
  payload = { buf = nil, win = nil },
  log = { buf = nil, win = nil },
  footer = { buf = nil, win = nil },
  popup = nil,
  filter = "",
  line_entries = {},
  rendered_lines = {},
  rendered_highlights = {},
  rendered_ids = {},
  rendered_filter = "",
  last_log_sig = nil,
  last_event = "",
  last_payload = "{}",
  emitter_ack = false,
  paused = false,
  inline_error = nil,
  unsubscribe = nil,
  augroup = nil,
  refresh_scheduled = false,
  refresh_full = false,
  header_ns = vim.api.nvim_create_namespace("socketio-header"),
  log_ns = vim.api.nvim_create_namespace("socketio-log"),
  inline_ns = vim.api.nvim_create_namespace("socketio-inline"),
}

local function define_highlights()
  local groups = {
    SocketIOIn = { link = "DiagnosticInfo" },
    SocketIOOut = { link = "DiagnosticOk" },
    SocketIOAck = { link = "DiagnosticHint" },
    SocketIOSys = { link = "Comment" },
    SocketIOErr = { link = "DiagnosticError" },
    SocketIOPayload = { link = "Normal" },
    SocketIOHeader = { link = "Title" },
    SocketIOConnected = { link = "DiagnosticOk" },
    SocketIOConnecting = { link = "DiagnosticWarn" },
    SocketIOReconnecting = { link = "DiagnosticWarn" },
    SocketIODisconnected = { link = "Comment" },
    SocketIOHint = { link = "Comment" },
    SocketIOFooter = { link = "Comment" },
    SocketIOErrorText = { link = "DiagnosticError" },
    SocketIOTitle = { link = "Title" },
  }
  for name, spec in pairs(groups) do
    spec.default = true
    vim.api.nvim_set_hl(0, name, spec)
  end
end

M.ensure_highlights = define_highlights

local function trim(text)
  if type(text) ~= "string" then
    return ""
  end
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function border_char()
  local configured = config.get().ui and config.get().ui.border
  if configured == nil then
    configured = "rounded"
  end
  return configured
end

local function terminal_size()
  local columns = math.max(tonumber(vim.o.columns) or 80, 20)
  local cmdheight = tonumber(vim.o.cmdheight) or 1
  local lines = math.max(tonumber(vim.o.lines) or 24, 10)
  local total_h = math.max(lines - cmdheight, 8)
  return columns, total_h
end

local function footer_line()
  local paused = ui.paused and " [PAUSED]" or ""
  return " <Tab> focus  <CR>/<C-s> emit  <C-a> ack  A ack-mode  l/L listen  P pause  = format  ? help  q close" .. paused
end

local function event_title()
  local suffix = ui.emitter_ack and "[ACK] " or ""
  return " Event (<CR>/<C-s> emit) " .. suffix
end

local function payload_title()
  local suffix = ui.emitter_ack and "[ACK] " or ""
  return " Payload JSON (<C-a> ack) " .. suffix
end

local function layout_fits(layout, total_w, total_h)
  for _, name in ipairs(WINDOW_NAMES) do
    local spec = layout[name]
    if not spec or spec.width < 1 or spec.height < 1 then
      return false
    end
    local left, right, top, bottom
    if spec.border == "none" then
      left, right = spec.col, spec.col + spec.width - 1
      top, bottom = spec.row, spec.row + spec.height - 1
    else
      left, right = spec.col - 1, spec.col + spec.width
      top, bottom = spec.row - 1, spec.row + spec.height
    end
    if left < 0 or top < 0 or right > total_w - 1 or bottom > total_h - 1 then
      return false
    end
  end
  return true
end

local function make_header_spec(total_w, height)
  return {
    row = 0,
    col = 0,
    width = total_w,
    height = height,
    border = "none",
    focusable = false,
    title = nil,
  }
end

local function make_footer_spec(total_w, total_h)
  return {
    row = total_h - 1,
    col = 0,
    width = total_w,
    height = 1,
    border = "none",
    focusable = false,
    title = nil,
  }
end

local function build_horizontal(total_w, total_h, border)
  local ratio = tonumber(config.get().ui and config.get().ui.emitter_ratio) or 0.42
  if ratio < 0.2 then
    ratio = 0.2
  elseif ratio > 0.7 then
    ratio = 0.7
  end
  local header_height = 3
  local body_top = header_height + 1
  local limit = total_h - 2
  local body_height = limit - body_top
  if body_height < 4 then
    return nil
  end
  local inner_total = total_w - 4
  local left_width = math.floor(inner_total * ratio)
  local max_left = inner_total - 20
  if max_left < 12 then
    max_left = math.max(12, math.floor(inner_total / 2))
  end
  left_width = math.max(20, math.min(left_width, max_left))
  if left_width < 10 then
    left_width = 10
  end
  local left_col = 1
  local right_col = left_col + left_width + 3
  local right_width = total_w - right_col - 1
  if right_width < 10 then
    right_col = math.max(1, total_w - 12)
    right_width = math.max(8, total_w - right_col - 1)
    left_width = math.max(8, right_col - left_col - 2)
  end
  local event_spec = {
    row = body_top,
    col = left_col,
    width = left_width,
    height = 1,
    border = border,
    focusable = true,
    title = event_title(),
  }
  local payload_spec = {
    row = body_top + 3,
    col = left_col,
    width = left_width,
    height = body_height - 3,
    border = border,
    focusable = true,
    title = payload_title(),
  }
  local log_spec = {
    row = body_top,
    col = right_col,
    width = right_width,
    height = body_height,
    border = border,
    focusable = true,
    title = " Event Log ",
  }
  return {
    header = make_header_spec(total_w, header_height),
    event = event_spec,
    payload = payload_spec,
    log = log_spec,
    footer = make_footer_spec(total_w, total_h),
  }
end

local function build_vertical(total_w, total_h, border)
  local header_height = 3
  local body_top = header_height + 1
  local limit = total_h - 2
  local content_rows = limit - body_top - 6
  if content_rows < 2 then
    return nil
  end
  local payload_height = math.max(1, math.floor(content_rows * 0.4))
  payload_height = math.min(payload_height, content_rows - 1)
  local log_height = content_rows - payload_height
  local col = 1
  local width = math.max(1, total_w - 3)
  local payload_row = body_top + 3
  local log_row = payload_row + payload_height + 3
  local event_spec = {
    row = body_top,
    col = col,
    width = width,
    height = 1,
    border = border,
    focusable = true,
    title = event_title(),
  }
  local payload_spec = {
    row = payload_row,
    col = col,
    width = width,
    height = payload_height,
    border = border,
    focusable = true,
    title = payload_title(),
  }
  local log_spec = {
    row = log_row,
    col = col,
    width = width,
    height = log_height,
    border = border,
    focusable = true,
    title = " Event Log ",
  }
  return {
    header = make_header_spec(total_w, header_height),
    event = event_spec,
    payload = payload_spec,
    log = log_spec,
    footer = make_footer_spec(total_w, total_h),
  }
end

local function build_compact(total_w, total_h)
  local header_height = total_h >= 7 and 2 or 1
  local body_top = header_height
  local log_row = body_top + 2
  local log_height = total_h - 1 - log_row
  if log_height < 1 then
    return nil
  end
  local function plain(row, height)
    return {
      row = row,
      col = 0,
      width = total_w,
      height = height,
      border = "none",
      focusable = true,
      title = nil,
    }
  end
  return {
    header = make_header_spec(total_w, header_height),
    event = plain(body_top, 1),
    payload = plain(body_top + 1, 1),
    log = plain(log_row, log_height),
    footer = make_footer_spec(total_w, total_h),
  }
end

local function compute_layout()
  local total_w, total_h = terminal_size()
  local border = border_char()
  local candidates = {}
  if total_w >= 64 then
    candidates[#candidates + 1] = build_horizontal(total_w, total_h, border)
  end
  candidates[#candidates + 1] = build_vertical(total_w, total_h, border)
  candidates[#candidates + 1] = build_compact(total_w, total_h)
  for _, layout in ipairs(candidates) do
    if layout and layout_fits(layout, total_w, total_h) then
      return layout
    end
  end
  return build_compact(total_w, math.max(total_h, 5))
end

local function set_buf_lines(buf, lines)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  local was_modifiable = vim.bo[buf].modifiable
  local was_readonly = vim.bo[buf].readonly
  if not was_modifiable then
    vim.bo[buf].modifiable = true
  end
  if was_readonly then
    vim.bo[buf].readonly = false
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  if was_readonly then
    vim.bo[buf].readonly = true
  end
  if not was_modifiable then
    vim.bo[buf].modifiable = false
  end
end

local function new_buffer(readonly, filetype)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modeline = false
  vim.bo[buf].modifiable = true
  if filetype then
    vim.bo[buf].filetype = filetype
  end
  if readonly then
    vim.bo[buf].modifiable = false
    vim.bo[buf].readonly = true
  end
  return buf
end

local function create_buffers()
  ui.header.buf = new_buffer(true, "socketio-header")
  ui.event.buf = new_buffer(false, "socketio-event")
  ui.payload.buf = new_buffer(false, "json")
  ui.log.buf = new_buffer(true, "socketio-log")
  ui.footer.buf = new_buffer(true, "socketio-footer")
  set_buf_lines(ui.header.buf, { "socketio.nvim" })
  set_buf_lines(ui.event.buf, { ui.last_event or "" })
  local payload_text = ui.last_payload or "{}"
  set_buf_lines(ui.payload.buf, vim.split(payload_text, "\n", { plain = true }))
  set_buf_lines(ui.log.buf, { "No events yet. Press ? for help." })
  set_buf_lines(ui.footer.buf, { footer_line() })
end

local function apply_window_options(name, win)
  vim.wo[win].wrap = name == "header"
  vim.wo[win].linebreak = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].spell = false
  vim.wo[win].list = false
  vim.wo[win].cursorline = name == "log"
  if name == "log" or name == "header" or name == "footer" then
    vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:FloatBorder"
  end
end

local function open_main_windows(enter_log)
  local layout = compute_layout()
  for _, name in ipairs(WINDOW_NAMES) do
    local spec = layout[name]
    if spec then
      local win_config = {
        relative = "editor",
        row = spec.row,
        col = spec.col,
        width = spec.width,
        height = spec.height,
        focusable = spec.focusable ~= false,
        style = "minimal",
        border = spec.border,
        zindex = 40,
      }
      if spec.title and spec.border ~= "none" then
        win_config.title = spec.title
        win_config.title_pos = "center"
      end
      local win = vim.api.nvim_open_win(ui[name].buf, false, win_config)
      ui[name].win = win
      apply_window_options(name, win)
    end
  end
  if enter_log then
    M.focus("log")
  end
end

local function close_main_windows()
  for _, name in ipairs(WINDOW_NAMES) do
    local win = ui[name].win
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
    ui[name].win = nil
  end
end

local function windows_valid()
  for _, name in ipairs(WINDOW_NAMES) do
    local win = ui[name].win
    if not win or not vim.api.nvim_win_is_valid(win) then
      return false
    end
  end
  return true
end

local function update_emitter_titles()
  local suffix = ui.emitter_ack and "[ACK] " or ""
  local titles = {
    event = " Event (<CR>/<C-s> emit) " .. suffix,
    payload = " Payload JSON (<C-a> ack) " .. suffix,
  }
  for name, title in pairs(titles) do
    local win = ui[name].win
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_set_config, win, { title = title, title_pos = "center" })
    end
  end
end

local function ensure_augroup()
  if ui.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, ui.augroup)
  end
  ui.augroup = vim.api.nvim_create_augroup("SocketIOUI", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = ui.augroup,
    callback = function()
      vim.schedule(function()
        if ui.open and not ui.closing then
          M.relayout()
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = ui.augroup,
    callback = function(args)
      if not ui.open or ui.closing or ui.relayouting then
        return
      end
      local closed = tonumber(args.match)
      if not closed then
        return
      end
      for _, name in ipairs(WINDOW_NAMES) do
        if ui[name].win == closed then
          vim.schedule(function()
            if ui.open and not ui.closing then
              M.close()
            end
          end)
          return
        end
      end
    end,
  })
  for _, name in ipairs({ "event", "payload" }) do
    local buf = ui[name].buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
        group = ui.augroup,
        buffer = buf,
        callback = function()
          if ui.inline_error ~= nil then
            M.clear_inline_error()
          end
        end,
      })
    end
  end
end

local function bufmap(buf, modes, lhs, rhs, desc)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.keymap.set(modes, lhs, rhs, {
    buffer = buf,
    nowait = true,
    silent = true,
    desc = desc or "socketio.nvim",
  })
end

local function get_event_name()
  if not ui.event.buf or not vim.api.nvim_buf_is_valid(ui.event.buf) then
    return ""
  end
  local lines = vim.api.nvim_buf_get_lines(ui.event.buf, 0, 3, false)
  for _, line in ipairs(lines) do
    local value = trim(line)
    if value ~= "" then
      return value
    end
  end
  return ""
end

local function get_payload_text()
  if not ui.payload.buf or not vim.api.nvim_buf_is_valid(ui.payload.buf) then
    return ""
  end
  local lines = vim.api.nvim_buf_get_lines(ui.payload.buf, 0, -1, false)
  return trim(table.concat(lines, "\n"))
end

function M.clear_inline_error()
  ui.inline_error = nil
  if ui.payload.buf and vim.api.nvim_buf_is_valid(ui.payload.buf) then
    pcall(vim.api.nvim_buf_clear_namespace, ui.payload.buf, ui.inline_ns, 0, -1)
  end
end

function M.show_inline_error(message, event)
  ui.inline_error = tostring(message)
  local buf = ui.payload.buf
  if buf and vim.api.nvim_buf_is_valid(buf) then
    pcall(vim.api.nvim_buf_clear_namespace, buf, ui.inline_ns, 0, -1)
    local row = 0
    if event and ui.event.buf and vim.api.nvim_buf_is_valid(ui.event.buf) then
      row = 0
    end
    pcall(vim.api.nvim_buf_set_extmark, buf, ui.inline_ns, row, 0, {
      virt_text = { { "  ERROR: " .. ui.inline_error, "SocketIOErrorText" } },
      virt_text_pos = "eol",
      priority = 200,
    })
  end
  return ui.inline_error
end

function M.emit_current(ack)
  local event = get_event_name()
  if event == "" then
    local message = "Event name must be a non-empty string"
    state.add_log({ dir = "ERR", message = message })
    M.show_inline_error(message)
    return nil, message
  end
  local payload_text = get_payload_text()
  local use_ack = ack == nil and ui.emitter_ack or ack == true
  local payload = payload_text ~= "" and json.compact(payload_text) or nil
  M.clear_inline_error()
  local request_id, err = sio.emit(event, payload, { ack = use_ack })
  if not request_id then
    M.show_inline_error(err or "Emit failed", event)
    return nil, err
  end
  ui.last_event = event
  if ui.payload.buf and vim.api.nvim_buf_is_valid(ui.payload.buf) then
    ui.last_payload = table.concat(vim.api.nvim_buf_get_lines(ui.payload.buf, 0, -1, false), "\n")
  end
  return request_id
end

function M.load_emitter(event, payload, ack)
  ui.last_event = event or ""
  ui.emitter_ack = ack == true
  local raw = type(payload) == "string" and payload or ""
  local formatted = raw ~= "" and json.pretty(raw) or ""
  ui.last_payload = formatted
  if ui.event.buf and vim.api.nvim_buf_is_valid(ui.event.buf) then
    set_buf_lines(ui.event.buf, { ui.last_event })
  end
  if ui.payload.buf and vim.api.nvim_buf_is_valid(ui.payload.buf) then
    local lines = formatted == "" and { "" } or vim.split(formatted, "\n", { plain = true })
    set_buf_lines(ui.payload.buf, lines)
  end
  M.clear_inline_error()
  if ui.open and not ui.closing then
    update_emitter_titles()
  end
end

function M.set_ack_mode(value)
  ui.emitter_ack = value == true
  if ui.open and not ui.closing then
    update_emitter_titles()
  end
  return ui.emitter_ack
end

function M.toggle_ack_mode()
  return M.set_ack_mode(not ui.emitter_ack)
end

function M.is_ack_mode()
  return ui.emitter_ack == true
end

function M.format_payload()
  local raw = get_payload_text()
  if raw == "" then
    M.clear_inline_error()
    return ""
  end
  local valid, _, err = json.validate(raw)
  if not valid then
    M.show_inline_error(err or "Invalid JSON")
    return nil, err or "Invalid JSON"
  end
  M.clear_inline_error()
  local formatted = json.pretty(raw)
  if ui.payload.buf and vim.api.nvim_buf_is_valid(ui.payload.buf) then
    set_buf_lines(ui.payload.buf, vim.split(formatted, "\n", { plain = true }))
  end
  ui.last_payload = formatted
  return formatted
end

function M.is_open()
  if not ui.open or ui.closing then
    return false
  end
  return windows_valid()
end

function M.focus(name)
  local target = ui[name]
  if not target or not target.win or not vim.api.nvim_win_is_valid(target.win) then
    return false
  end
  if name == "header" or name == "footer" then
    return false
  end
  vim.api.nvim_set_current_win(target.win)
  return true
end

function M.cycle_focus(delta)
  local current_win = vim.api.nvim_get_current_win()
  local index = 1
  for position, name in ipairs(FOCUS_ORDER) do
    if ui[name].win == current_win then
      index = position
      break
    end
  end
  local next_index = ((index - 1 + (delta or 1)) % #FOCUS_ORDER) + 1
  return M.focus(FOCUS_ORDER[next_index])
end

function M.is_popup_open()
  return ui.popup ~= nil and ui.popup.win ~= nil and vim.api.nvim_win_is_valid(ui.popup.win)
end

function M.close_popup()
  if not ui.popup then
    return false
  end
  local popup = ui.popup
  ui.popup = nil
  if popup.win and vim.api.nvim_win_is_valid(popup.win) then
    pcall(vim.api.nvim_win_close, popup.win, true)
  end
  if popup.buf and vim.api.nvim_buf_is_valid(popup.buf) then
    pcall(vim.api.nvim_buf_delete, popup.buf, { force = true })
  end
  return true
end

local function popup_keymaps(buf, has_select)
  bufmap(buf, "n", "q", function()
    M.close_popup()
  end, "Close popup")
  bufmap(buf, "n", "<Esc>", function()
    M.close_popup()
  end, "Close popup")
  bufmap(buf, "n", "<C-c>", function()
    M.close_popup()
  end, "Close popup")
  if has_select then
    bufmap(buf, "n", "<CR>", function()
      local popup = ui.popup
      if not popup or not popup.win or not vim.api.nvim_win_is_valid(popup.win) then
        return
      end
      local row = vim.api.nvim_win_get_cursor(popup.win)[1]
      local item = popup.items[row]
      if not item or item.disabled or item.value == nil then
        return
      end
      local callback = popup.on_select
      M.close_popup()
      if callback then
        pcall(callback, item)
      end
    end, "Select item")
  end
end

function M.open_picker(spec)
  if not ui.open or ui.closing then
    return nil
  end
  spec = spec or {}
  local items = spec.items or {}
  if #items == 0 then
    items = { { label = "(no items)", disabled = true } }
  end
  M.close_popup()

  local total_w, total_h = terminal_size()
  local title = spec.title or " Select "
  local max_width = 0
  for _, item in ipairs(items) do
    max_width = math.max(max_width, vim.fn.strdisplaywidth(item.label or ""))
  end
  local width = math.min(math.max(max_width + 2, vim.fn.strdisplaywidth(title) + 2, 30), math.max(20, total_w - 4))
  local height = math.min(#items, math.max(1, total_h - 6))
  local row = math.max(1, math.floor((total_h - height) / 2))
  local col = math.max(1, math.floor((total_w - width) / 2))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.bo[buf].filetype = "socketio-picker"
  local lines = {}
  for index, item in ipairs(items) do
    lines[index] = item.label or ""
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].readonly = true

  local ok, win = pcall(vim.api.nvim_open_win, buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    border = border_char(),
    title = title,
    title_pos = "center",
    style = "minimal",
  })
  if not ok or not win then
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    return nil
  end
  vim.wo[win].wrap = false
  vim.wo[win].cursorline = true
  vim.wo[win].number = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:FloatBorder"

  ui.popup = {
    buf = buf,
    win = win,
    items = items,
    on_select = spec.on_select,
    title = title,
  }
  popup_keymaps(buf, spec.on_select ~= nil)
  return win
end

function M.help_lines()
  return {
    "socketio.nvim - interactive Socket.IO client",
    "",
    "Emitter pane (event name + JSON payload, filetype=json):",
    "  <CR> / <C-s>     Emit the event (uses current ACK mode)",
    "  <C-a>            Emit the event and wait for an acknowledgement",
    "  A                Toggle ACK mode ([ACK] title); loaded events restore it",
    "  =                Pretty-format the JSON payload",
    "",
    "Event log pane:",
    "  f                Filter log by event name (empty input clears)",
    "  o                Toggle onAny wildcard listener",
    "  l / L            Listen / unlisten for a named event",
    "  x                Clear the event log",
    "  y                Yank the payload (or message) under the cursor",
    "  <CR>             Replay the event on the log entry under the cursor",
    "  P                Pause or resume live log updates",
    "  p                Switch profile (pick from saved profiles)",
    "  e                Load a saved event template into the emitter",
    "  h                Pick a previous event and re-emit it",
    "  H                Re-emit the most recent event immediately",
    "  c                Connect (prompt for profile name or URL)",
    "  d                Disconnect",
    "  ?                Show this help",
    "  q                Close the UI",
    "",
    "All panes:",
    "  <Tab> / <S-Tab>  Cycle focus between event, payload, and log panes",
    "  q                Close the UI (normal mode)",
    "  ?                Show this help (normal mode)",
    "",
    "Profiles, saved events, and profiles live in .socketio.json; use ${ENV_VAR} for secrets.",
    "Emit history is persisted under stdpath('data')/socketio_nvim/history.json.",
  }
end

function M.open_help()
  if not ui.open then
    return nil
  end
  local items = {}
  for index, line in ipairs(M.help_lines()) do
    items[index] = { label = line, disabled = true }
  end
  return M.open_picker({ title = " socketio.nvim Help ", items = items })
end

function M.open_profile_picker()
  if not ui.open then
    return nil
  end
  local data = sio.reload_profiles_and_notify()
  local names = vim.tbl_keys((data and data.profiles) or {})
  table.sort(names)
  local items = {}
  for _, name in ipairs(names) do
    local profile = data.profiles[name]
    local default = data.default_profile == name and " [default]" or ""
    local namespace = profile.namespace and profile.namespace ~= "/" and profile.namespace or ""
    items[#items + 1] = {
      label = string.format("%s%s  ->  %s%s  (%s)", name, default, tostring(profile.url or "?"), namespace, tostring(profile._source or "?")),
      value = name,
    }
  end
  return M.open_picker({
    title = " Socket.IO Profiles ",
    items = items,
    on_select = function(item)
      if item and item.value then
        local result, err = sio.connect(item.value)
        if not result then
          vim.notify("[socketio] " .. tostring(err or "connect failed"), vim.log.levels.ERROR)
        end
      end
    end,
  })
end

function M.open_saved_event_picker()
  if not ui.open then
    return nil
  end
  local saved = state.get_saved_events()
  local names = state.saved_event_names()
  local items = {}
  for _, name in ipairs(names) do
    local template = saved[name]
    local preview = template.payload_raw and (" " .. tostring(template.payload_raw):gsub("%s+", " ")) or ""
    if #preview > 48 then
      preview = preview:sub(1, 45) .. "..."
    end
    local ack = template.ack and " [ack]" or ""
    items[#items + 1] = {
      label = string.format("%s  ->  %s%s%s", name, tostring(template.event), preview, ack),
      value = template,
    }
  end
  return M.open_picker({
    title = " Saved Events ",
    items = items,
    on_select = function(item)
      if item and item.value then
        M.load_emitter(item.value.event, item.value.payload_raw or "", item.value.ack == true)
        M.focus("payload")
      end
    end,
  })
end

function M.open_history_picker()
  if not ui.open then
    return nil
  end
  local history = state.get_history()
  local items = {}
  for index = #history, 1, -1 do
    local record = history[index]
    local preview = record.payload and (" " .. tostring(record.payload):gsub("%s+", " ")) or ""
    if #preview > 48 then
      preview = preview:sub(1, 45) .. "..."
    end
    local ack = record.ack and " [ack]" or ""
    items[#items + 1] = {
      label = string.format("%s  %s%s%s", state.format_time(record.ts), tostring(record.event), preview, ack),
      value = record,
    }
  end
  return M.open_picker({
    title = " Emit History (select to re-emit) ",
    items = items,
    on_select = function(item)
      if item and item.value then
        M.load_emitter(item.value.event, item.value.payload or "", item.value.ack == true)
        M.emit_current(item.value.ack == true)
      end
    end,
  })
end

function M.reemit_last()
  local record = state.last_history()
  if not record then
    vim.notify("[socketio] No emit history yet", vim.log.levels.WARN)
    return nil
  end
  M.load_emitter(record.event, record.payload or "", record.ack == true)
  return M.emit_current(record.ack == true)
end

function M.entry_under_cursor()
  if not ui.log.win or not vim.api.nvim_win_is_valid(ui.log.win) then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(ui.log.win)[1]
  return ui.line_entries[row]
end

function M.yank_payload_under_cursor()
  local entry = M.entry_under_cursor()
  if not entry then
    vim.notify("[socketio] No log entry under cursor", vim.log.levels.WARN)
    return nil
  end
  local text
  if entry.payload ~= nil then
    text = entry.payload
  elseif entry.message ~= nil then
    text = entry.message
  else
    text = entry.event or ""
  end
  vim.fn.setreg('"', text)
  pcall(vim.fn.setreg, "0", text)
  if vim.fn.has("clipboard") == 1 then
    pcall(vim.fn.setreg, "+", text)
  end
  vim.notify("[socketio] Yanked payload" .. (entry.event and (" for " .. entry.event) or ""), vim.log.levels.INFO)
  return text
end

function M.set_filter(text)
  if type(text) ~= "string" then
    text = ""
  end
  ui.filter = trim(text)
  if ui.open and not ui.closing then
    M.refresh(true)
  end
  return ui.filter
end

function M.get_filter()
  return ui.filter
end

function M.replay_entry_under_cursor()
  local entry = M.entry_under_cursor()
  if not entry then
    vim.notify("[socketio] No log entry under cursor", vim.log.levels.WARN)
    return nil
  end
  if type(entry.event) ~= "string" or trim(entry.event) == "" then
    vim.notify("[socketio] Log entry has no event to replay", vim.log.levels.WARN)
    return nil
  end
  local ack = entry.dir == "ACK" or (entry.meta and entry.meta.ack == true)
  M.load_emitter(entry.event, entry.payload or "", ack)
  return M.emit_current(ack)
end

function M.prompt_filter()
  local result
  vim.ui.input({ prompt = "Filter by event name (empty clears): ", default = ui.filter }, function(input)
    if input == nil then
      return
    end
    result = M.set_filter(input)
  end)
  return result
end

function M.clear_log()
  state.clear_logs()
  if ui.open and not ui.closing then
    M.refresh(true)
  end
  return true
end

function M.toggle_on_any()
  local value, err = sio.toggle_on_any()
  if err then
    vim.notify("[socketio] " .. tostring(err), vim.log.levels.ERROR)
  end
  return value
end

function M.prompt_connect()
  local result, err
  vim.ui.input({ prompt = "Connect (profile or URL): ", default = state.get().profile or "" }, function(input)
    if input == nil then
      return
    end
    local target = trim(input)
    result, err = sio.connect(target ~= "" and target or nil)
    if not result then
      vim.notify("[socketio] " .. tostring(err or "connect failed"), vim.log.levels.ERROR)
    end
  end)
  return result, err
end

function M.prompt_listen()
  local result, err
  vim.ui.input({
    prompt = "Listen for event: ",
    default = "",
    completion = function(arg)
      return sio.complete_listeners(arg or "")
    end,
  }, function(input)
    if input == nil then
      return
    end
    local name = trim(input)
    if name == "" then
      return
    end
    result, err = sio.listen(name)
    if not result then
      vim.notify("[socketio] " .. tostring(err or "listen failed"), vim.log.levels.ERROR)
    end
  end)
  return result, err
end

function M.prompt_unlisten()
  local result, err
  vim.ui.input({
    prompt = "Unlisten from event: ",
    default = "",
    completion = function(arg)
      return sio.complete_listeners(arg or "")
    end,
  }, function(input)
    if input == nil then
      return
    end
    local name = trim(input)
    if name == "" then
      return
    end
    result, err = sio.unlisten(name)
    if not result then
      vim.notify("[socketio] " .. tostring(err or "unlisten failed"), vim.log.levels.ERROR)
    end
  end)
  return result, err
end

function M.toggle_pause()
  ui.paused = not ui.paused
  if ui.footer.buf and vim.api.nvim_buf_is_valid(ui.footer.buf) then
    set_buf_lines(ui.footer.buf, { footer_line() })
  end
  if ui.open and not ui.closing then
    M.refresh(not ui.paused)
  end
  return ui.paused
end

function M.set_paused(value)
  local next_value = value == true
  if ui.paused ~= next_value then
    ui.paused = next_value
    if ui.footer.buf and vim.api.nvim_buf_is_valid(ui.footer.buf) then
      set_buf_lines(ui.footer.buf, { footer_line() })
    end
    if ui.open and not ui.closing then
      M.refresh(not ui.paused)
    end
  end
  return ui.paused
end

function M.is_paused()
  return ui.paused == true
end

local function setup_keymaps()
  local emit = function()
    M.emit_current()
  end
  local emit_ack = function()
    M.emit_current(true)
  end
  local toggle_ack = function()
    M.toggle_ack_mode()
  end
  local format_payload = function()
    M.format_payload()
  end
  local close_ui = function()
    M.close()
  end
  local help = function()
    M.open_help()
  end
  local next_pane = function()
    M.cycle_focus(1)
  end
  local prev_pane = function()
    M.cycle_focus(-1)
  end

  for _, pane in ipairs({ "event", "payload" }) do
    local buf = ui[pane].buf
    bufmap(buf, "n", "<C-s>", emit, "Emit event")
    bufmap(buf, "i", "<C-s>", emit, "Emit event")
    bufmap(buf, "n", "<C-a>", emit_ack, "Emit event with ack")
    bufmap(buf, "i", "<C-a>", emit_ack, "Emit event with ack")
    bufmap(buf, "n", "<CR>", emit, "Emit event")
    bufmap(buf, "n", "A", toggle_ack, "Toggle ACK mode")
    bufmap(buf, "n", "=", format_payload, "Format JSON payload")
    bufmap(buf, "n", "<Tab>", next_pane, "Next pane")
    bufmap(buf, "n", "<S-Tab>", prev_pane, "Previous pane")
    bufmap(buf, "n", "q", close_ui, "Close UI")
    bufmap(buf, "n", "?", help, "Show help")
  end
  bufmap(ui.event.buf, "i", "<CR>", emit, "Emit event")

  local log = ui.log.buf
  bufmap(log, "n", "q", close_ui, "Close UI")
  bufmap(log, "n", "?", help, "Show help")
  bufmap(log, "n", "f", function()
    M.prompt_filter()
  end, "Filter log by event name")
  bufmap(log, "n", "o", function()
    M.toggle_on_any()
  end, "Toggle onAny")
  bufmap(log, "n", "x", function()
    M.clear_log()
  end, "Clear log")
  bufmap(log, "n", "y", function()
    M.yank_payload_under_cursor()
  end, "Yank payload under cursor")
  bufmap(log, "n", "<CR>", function()
    M.replay_entry_under_cursor()
  end, "Replay log entry under cursor")
  bufmap(log, "n", "l", function()
    M.prompt_listen()
  end, "Listen for event")
  bufmap(log, "n", "L", function()
    M.prompt_unlisten()
  end, "Unlisten from event")
  bufmap(log, "n", "P", function()
    M.toggle_pause()
  end, "Pause or resume log updates")
  bufmap(log, "n", "p", function()
    M.open_profile_picker()
  end, "Switch profile")
  bufmap(log, "n", "e", function()
    M.open_saved_event_picker()
  end, "Load saved event")
  bufmap(log, "n", "h", function()
    M.open_history_picker()
  end, "Emit history picker")
  bufmap(log, "n", "H", function()
    M.reemit_last()
  end, "Re-emit last event")
  bufmap(log, "n", "c", function()
    M.prompt_connect()
  end, "Connect")
  bufmap(log, "n", "d", function()
    sio.disconnect()
  end, "Disconnect")
  bufmap(log, "n", "<Tab>", next_pane, "Next pane")
  bufmap(log, "n", "<S-Tab>", prev_pane, "Previous pane")
end

local function schedule_refresh(full)
  if not ui.open or ui.closing then
    return
  end
  if full then
    ui.refresh_full = true
  end
  if ui.refresh_scheduled then
    return
  end
  ui.refresh_scheduled = true
  vim.schedule(function()
    ui.refresh_scheduled = false
    if ui.open and not ui.closing then
      M.refresh(ui.refresh_full)
    end
    ui.refresh_full = false
  end)
end

local function append_buf_lines(buf, lines)
  if not buf or not vim.api.nvim_buf_is_valid(buf) or #lines == 0 then
    return
  end
  local was_modifiable = vim.bo[buf].modifiable
  local was_readonly = vim.bo[buf].readonly
  if not was_modifiable then
    vim.bo[buf].modifiable = true
  end
  if was_readonly then
    vim.bo[buf].readonly = false
  end
  local existing = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_buf_set_lines(buf, existing, -1, false, lines)
  if was_readonly then
    vim.bo[buf].readonly = true
  end
  if not was_modifiable then
    vim.bo[buf].modifiable = false
  end
end

local function endpoint_text(st)
  return config.endpoint_label(st.url, st.namespace)
end

local function header_line(st)
  local parts = {}
  parts[#parts + 1] = "socketio.nvim"
  parts[#parts + 1] = "[" .. tostring(st.status or "disconnected"):upper() .. "]"
  if ui.paused then
    parts[#parts + 1] = "[PAUSED]"
  end
  parts[#parts + 1] = endpoint_text(st)
  if st.profile then
    parts[#parts + 1] = "profile=" .. tostring(st.profile)
  end
  parts[#parts + 1] = "id=" .. tostring(st.socket_id or "-")
  parts[#parts + 1] = "transport=" .. tostring(st.transport or "-")
  parts[#parts + 1] = "bridge=" .. ((st.bridge and st.bridge.running) and "running" or "stopped")
  parts[#parts + 1] = "listeners=" .. tostring(#(st.listeners or {}))
  parts[#parts + 1] = "onAny=" .. (st.on_any and "on" or "off")
  if ui.filter ~= "" then
    parts[#parts + 1] = "filter=" .. ui.filter
  end
  if st.last_error and st.last_error ~= "" then
    parts[#parts + 1] = "error=" .. tostring(st.last_error):gsub("%s+", " ")
  end
  return table.concat(parts, " | ")
end

local STATUS_HL = {
  connected = "SocketIOConnected",
  connecting = "SocketIOConnecting",
  reconnecting = "SocketIOReconnecting",
  disconnected = "SocketIODisconnected",
}

function M.refresh(full)
  if not ui.open or ui.closing then
    return
  end
  if not windows_valid() then
    M.close()
    return
  end
  local st = state.get()

  local header = header_line(st)
  set_buf_lines(ui.header.buf, { header })
  pcall(vim.api.nvim_buf_clear_namespace, ui.header.buf, ui.header_ns, 0, -1)
  local title = "socketio.nvim"
  local badge = "[" .. tostring(st.status or "disconnected"):upper() .. "]"
  local badge_col = header:find(badge, 1, true)
  pcall(vim.api.nvim_buf_set_extmark, ui.header.buf, ui.header_ns, 0, 0, {
    end_col = #title,
    hl_group = "SocketIOHeader",
  })
  if badge_col then
    pcall(vim.api.nvim_buf_set_extmark, ui.header.buf, ui.header_ns, 0, badge_col - 1, {
      end_col = badge_col - 1 + #badge,
      hl_group = STATUS_HL[st.status] or "SocketIOHeader",
    })
  end

  if ui.paused and not full then
    return
  end

  local entries = state.get_logs({ filter = ui.filter })
  local ids = {}
  for index, entry in ipairs(entries) do
    ids[index] = entry.id
  end
  local first_id = entries[1] and entries[1].id or 0
  local last_id = entries[#entries] and entries[#entries].id or 0
  local signature = table.concat({ tostring(#entries), tostring(first_id), tostring(last_id), ui.filter }, ":")
  if not full and signature == ui.last_log_sig then
    return
  end

  local old_count = #ui.rendered_lines
  local stick_to_bottom = true
  local cursor_row = 1
  if ui.log.win and vim.api.nvim_win_is_valid(ui.log.win) and old_count > 0 then
    cursor_row = vim.api.nvim_win_get_cursor(ui.log.win)[1]
    stick_to_bottom = cursor_row >= old_count
  end

  local can_append = not full
    and ui.rendered_filter == ui.filter
    and #ui.rendered_ids > 0
    and #ui.rendered_ids < #ids
  if can_append then
    for index = 1, #ui.rendered_ids do
      if ui.rendered_ids[index] ~= ids[index] then
        can_append = false
        break
      end
    end
  end

  if can_append then
    local new_lines = {}
    local new_highlights = {}
    local new_entries = {}
    for index = #ui.rendered_ids + 1, #entries do
      local entry = entries[index]
      local entry_lines, entry_highlights = state.render_entry(entry)
      for line_index, line in ipairs(entry_lines) do
        new_lines[#new_lines + 1] = line
        new_highlights[#new_highlights + 1] = entry_highlights[line_index]
        new_entries[#new_entries + 1] = entry
      end
    end
    local base = #ui.rendered_lines
    append_buf_lines(ui.log.buf, new_lines)
    for offset, line in ipairs(new_lines) do
      local row = base + offset
      ui.rendered_lines[row] = line
      ui.rendered_highlights[row] = new_highlights[offset]
      ui.line_entries[row] = new_entries[offset]
      local group = new_highlights[offset]
      if group and line ~= "" then
        pcall(vim.api.nvim_buf_set_extmark, ui.log.buf, ui.log_ns, row - 1, 0, {
          end_col = #line,
          hl_group = group,
          priority = 100,
        })
      end
    end
    ui.rendered_ids = ids
    ui.rendered_filter = ui.filter
    ui.last_log_sig = signature
    if ui.log.win and vim.api.nvim_win_is_valid(ui.log.win) then
      local total = #ui.rendered_lines
      local target_row = stick_to_bottom and total or math.min(cursor_row, total)
      if target_row < 1 then
        target_row = 1
      end
      pcall(vim.api.nvim_win_set_cursor, ui.log.win, { target_row, 0 })
    end
    return
  end

  ui.last_log_sig = signature
  ui.rendered_ids = ids
  ui.rendered_filter = ui.filter

  local lines, highlights, row_entries = state.render_log(ui.filter)
  if #lines == 0 then
    if ui.filter ~= "" then
      lines = { "No events match filter '" .. ui.filter .. "'. Press f to change the filter." }
    else
      lines = { "No events yet. Press ? for help." }
    end
    highlights = { "SocketIOHint" }
    row_entries = {}
  end

  set_buf_lines(ui.log.buf, lines)
  ui.rendered_lines = lines
  ui.rendered_highlights = highlights
  ui.line_entries = row_entries or {}
  pcall(vim.api.nvim_buf_clear_namespace, ui.log.buf, ui.log_ns, 0, -1)

  for row, line in ipairs(lines) do
    local group = highlights[row]
    if group and line ~= "" then
      pcall(vim.api.nvim_buf_set_extmark, ui.log.buf, ui.log_ns, row - 1, 0, {
        end_col = #line,
        hl_group = group,
        priority = 100,
      })
    end
  end

  if ui.log.win and vim.api.nvim_win_is_valid(ui.log.win) then
    local target_row = stick_to_bottom and #lines or math.min(cursor_row, #lines)
    if target_row < 1 then
      target_row = 1
    end
    pcall(vim.api.nvim_win_set_cursor, ui.log.win, { target_row, 0 })
  end
end

function M.relayout()
  if not ui.open or ui.closing then
    return false
  end
  M.close_popup()
  local focused = nil
  local current_win = vim.api.nvim_get_current_win()
  for _, name in ipairs(PANES) do
    if ui[name].win == current_win then
      focused = name
    end
  end
  ui.relayouting = true
  close_main_windows()
  local ok, err = pcall(open_main_windows, false)
  ui.relayouting = false
  if not ok then
    M.close()
    vim.notify("[socketio] Failed to relayout UI: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  M.refresh(true)
  if focused then
    M.focus(focused)
  else
    M.focus("log")
  end
  return true
end

function M.open()
  sio.ensure_setup()
  if M.is_open() then
    M.focus("log")
    return true
  end
  if ui.open and not ui.closing then
    M.close()
  end
  define_highlights()
  ui.open = true
  ui.closing = false
  ui.line_entries = {}
  ui.rendered_lines = {}
  ui.rendered_highlights = {}
  ui.rendered_ids = {}
  ui.rendered_filter = ""
  ui.last_log_sig = nil
  ui.refresh_scheduled = false
  ui.refresh_full = false
  create_buffers()
  ensure_augroup()
  local ok, err = pcall(open_main_windows, true)
  if not ok then
    ui.open = false
    close_main_windows()
    for _, name in ipairs(WINDOW_NAMES) do
      local buf = ui[name].buf
      if buf and vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
      ui[name].buf = nil
    end
    vim.notify("[socketio] Failed to open UI: " .. tostring(err), vim.log.levels.ERROR)
    return false
  end
  setup_keymaps()
  if ui.unsubscribe then
    ui.unsubscribe()
  end
  ui.unsubscribe = state.subscribe(function()
    schedule_refresh(false)
  end)
  M.refresh(true)
  M.focus("log")
  return true
end

function M.close()
  if not ui.open then
    return false
  end
  if ui.event.buf and vim.api.nvim_buf_is_valid(ui.event.buf) then
    ui.last_event = get_event_name()
  end
  if ui.payload.buf and vim.api.nvim_buf_is_valid(ui.payload.buf) then
    ui.last_payload = table.concat(vim.api.nvim_buf_get_lines(ui.payload.buf, 0, -1, false), "\n")
  end
  if ui.closing then
    return false
  end
  ui.closing = true
  M.close_popup()
  if ui.unsubscribe then
    ui.unsubscribe()
    ui.unsubscribe = nil
  end
  close_main_windows()
  for _, name in ipairs(WINDOW_NAMES) do
    local buf = ui[name].buf
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    ui[name].buf = nil
  end
  if ui.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, ui.augroup)
    ui.augroup = nil
  end
  ui.line_entries = {}
  ui.rendered_lines = {}
  ui.rendered_highlights = {}
  ui.rendered_ids = {}
  ui.rendered_filter = ""
  ui.last_log_sig = nil
  ui.inline_error = nil
  ui.refresh_scheduled = false
  ui.refresh_full = false
  ui.open = false
  ui.closing = false
  return true
end

function M.toggle()
  if M.is_open() then
    return M.close()
  end
  return M.open()
end

function M.buffers()
  return {
    header = ui.header.buf,
    event = ui.event.buf,
    payload = ui.payload.buf,
    log = ui.log.buf,
    footer = ui.footer.buf,
  }
end

function M.windows()
  return {
    header = ui.header.win,
    event = ui.event.win,
    payload = ui.payload.win,
    log = ui.log.win,
    footer = ui.footer.win,
    popup = ui.popup and ui.popup.win or nil,
  }
end

function M._debug()
  return {
    open = ui.open,
    filter = ui.filter,
    inline_error = ui.inline_error,
    paused = ui.paused,
    emitter_ack = ui.emitter_ack,
    rendered_lines = vim.deepcopy(ui.rendered_lines),
    rendered_ids = vim.deepcopy(ui.rendered_ids),
    line_count = #ui.rendered_lines,
    popup_open = M.is_popup_open(),
  }
end

return M
