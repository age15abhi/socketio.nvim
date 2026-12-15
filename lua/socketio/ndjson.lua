local M = {}

local LineReader = {}
LineReader.__index = LineReader

function M.new_line_reader(on_line)
  return setmetatable({
    buffer = "",
    on_line = on_line,
  }, LineReader)
end

function LineReader:feed(chunk)
  if chunk == nil or chunk == "" then
    return
  end
  self.buffer = self.buffer .. chunk
  while true do
    local index = self.buffer:find("\n", 1, true)
    if not index then
      break
    end
    local line = self.buffer:sub(1, index - 1)
    self.buffer = self.buffer:sub(index + 1)
    if line:sub(-1) == "\r" then
      line = line:sub(1, -2)
    end
    if line ~= "" then
      self.on_line(line)
    end
  end
end

function LineReader:flush()
  if self.buffer == "" then
    return
  end
  local line = self.buffer
  self.buffer = ""
  if line:sub(-1) == "\r" then
    line = line:sub(1, -2)
  end
  if line ~= "" then
    self.on_line(line)
  end
end

function LineReader:reset()
  self.buffer = ""
end

function LineReader:pending()
  return self.buffer
end

function M.encode(message)
  local ok, encoded = pcall(vim.json.encode, message)
  if not ok then
    return nil, tostring(encoded)
  end
  encoded = encoded:gsub("\r", "\\r"):gsub("\n", "\\n")
  return encoded
end

function M.decode(line)
  if type(line) ~= "string" then
    return nil, "NDJSON line must be a string"
  end
  local trimmed = line:gsub("^%s+", ""):gsub("%s+$", "")
  if trimmed == "" then
    return nil, "NDJSON line is empty"
  end
  local ok, decoded = pcall(vim.json.decode, trimmed)
  if not ok then
    return nil, tostring(decoded)
  end
  return decoded
end

return M
