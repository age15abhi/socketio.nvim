local ndjson = require("socketio.ndjson")
local config = require("socketio.config")

local M = {}

local Session = {}
Session.__index = Session

local MAX_STDERR_LINES = 50

local function safe_schedule(fn)
  if vim.in_fast_event() then
    vim.schedule(fn)
  else
    fn()
  end
end

function Session:_emit_error(message)
  if self.handlers and self.handlers.on_error then
    local ok, err = pcall(self.handlers.on_error, message, self)
    if not ok then
      io.stderr:write("[socketio] bridge on_error failed: " .. tostring(err) .. "\n")
    end
  end
end

function Session:_record_stderr(line)
  self.stderr_lines[#self.stderr_lines + 1] = line
  while #self.stderr_lines > MAX_STDERR_LINES do
    table.remove(self.stderr_lines, 1)
  end
  if self.handlers and self.handlers.on_stderr then
    safe_schedule(function()
      local ok, err = pcall(self.handlers.on_stderr, line, self)
      if not ok then
        io.stderr:write("[socketio] bridge on_stderr failed: " .. tostring(err) .. "\n")
      end
    end)
  end
end

function Session:_dispatch_message(message)
  if not self.handlers or not self.handlers.on_message then
    return
  end
  local ok, err = pcall(self.handlers.on_message, message, self)
  if not ok then
    self:_emit_error("Bridge message handler failed: " .. tostring(err))
  end
end

function Session:_finish(result)
  if self.exited then
    return
  end
  self.exited = true
  self.alive = false
  self.exit_result = result
  if self.handlers and self.handlers.on_exit then
    local ok, err = pcall(self.handlers.on_exit, result, self)
    if not ok then
      io.stderr:write("[socketio] bridge on_exit failed: " .. tostring(err) .. "\n")
    end
  end
end

function Session:is_running()
  return self.alive == true and self.exited ~= true and self.proc ~= nil
end

function Session:send(message)
  if not self:is_running() then
    return nil, "bridge is not running"
  end
  local line, encode_err = ndjson.encode(message)
  if not line then
    return nil, "failed to encode bridge message: " .. tostring(encode_err)
  end
  local ok, write_err = pcall(self.proc.write, self.proc, line .. "\n")
  if not ok then
    return nil, "failed to write to bridge: " .. tostring(write_err)
  end
  return true
end

function Session:close_stdin()
  if not self.proc then
    return false
  end
  local ok = pcall(self.proc.write, self.proc, nil)
  return ok
end

function Session:kill(signal)
  if not self.proc then
    return false
  end
  local ok = pcall(self.proc.kill, self.proc, signal or "sigterm")
  return ok
end

function Session:wait(timeout)
  if not self.proc then
    return nil
  end
  local ok, result = pcall(self.proc.wait, self.proc, timeout)
  if ok then
    return result
  end
  return nil
end

function Session:stderr_tail()
  local count = #self.stderr_lines
  if count == 0 then
    return ""
  end
  local start = math.max(1, count - 9)
  return table.concat(self.stderr_lines, "\n", start, count)
end

function Session:get_stderr_lines()
  return vim.deepcopy(self.stderr_lines)
end

function M.start(opts)
  opts = opts or {}
  local resolved = config.resolve_bridge()
  local node = opts.node or resolved.node
  local script = opts.script or resolved.script
  local cwd = opts.cwd or resolved.cwd

  local requested_node = node
  node = config.resolve_executable(node)
  if not node then
    return nil, "Node.js executable not found: " .. tostring(requested_node)
  end
  if vim.fn.filereadable(script) ~= 1 then
    return nil, "Bridge script not found: " .. tostring(script)
  end

  local self = setmetatable({
    proc = nil,
    pid = nil,
    alive = false,
    exited = false,
    exit_result = nil,
    stderr_lines = {},
    handlers = opts.handlers or {},
    script = script,
    node = node,
    cwd = cwd,
  }, Session)

  local stdout_reader = ndjson.new_line_reader(function(line)
    safe_schedule(function()
      local decoded, err = ndjson.decode(line)
      if decoded == nil then
        self:_emit_error("Invalid NDJSON from bridge: " .. tostring(err))
        return
      end
      if type(decoded) ~= "table" then
        self:_emit_error("Bridge message must be a JSON object")
        return
      end
      self:_dispatch_message(decoded)
    end)
  end)

  local stderr_reader = ndjson.new_line_reader(function(line)
    self:_record_stderr(line)
  end)

  local sys_opts = {
    stdin = true,
    cwd = cwd,
    stdout = function(err, data)
      if err and (data == nil or data == "") then
        self:_record_stderr("stdout error: " .. tostring(err))
        return
      end
      if data and data ~= "" then
        stdout_reader:feed(data)
      end
    end,
    stderr = function(err, data)
      if err and (data == nil or data == "") then
        self:_record_stderr("stderr error: " .. tostring(err))
        return
      end
      if data and data ~= "" then
        stderr_reader:feed(data)
      end
    end,
  }

  local on_exit = function(result)
    stdout_reader:flush()
    stderr_reader:flush()
    safe_schedule(function()
      self:_finish(result)
    end)
  end

  local ok, proc_or_err = pcall(vim.system, { node, script }, sys_opts, on_exit)
  if not ok then
    return nil, "Failed to start bridge: " .. tostring(proc_or_err)
  end

  self.proc = proc_or_err
  self.pid = proc_or_err.pid
  self.alive = true
  return self
end

M.Session = Session

return M
