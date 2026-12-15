local M = {}

local function trim(text)
  return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function contains_non_json_literal(src)
  local i, n = 1, #src
  while i <= n do
    local ch = src:sub(i, i)
    if ch == '"' then
      i = i + 1
      while i <= n do
        local c = src:sub(i, i)
        if c == "\\" then
          i = i + 2
        elseif c == '"' then
          i = i + 1
          break
        else
          i = i + 1
        end
      end
    elseif ch:match("[A-Za-z_]") then
      local j = i
      while j <= n and src:sub(j, j):match("[A-Za-z0-9_]") do
        j = j + 1
      end
      local word = src:sub(i, j - 1)
      if word ~= "true" and word ~= "false" and word ~= "null" then
        return true, word
      end
      i = j
    elseif ch:match("[%-%d]") then
      local j = i + 1
      while j <= n and src:sub(j, j):match("[%d%.eE%+%-]") do
        j = j + 1
      end
      i = j
    else
      i = i + 1
    end
  end
  return false
end

local MAX_DEPTH = 512

local function strict_parse(src)
  local i, n = 1, #src

  local function fail(message)
    return nil, string.format("Invalid JSON at byte %d: %s", i, message)
  end

  local function skip_ws()
    while i <= n do
      local b = src:byte(i)
      if b == 32 or b == 9 or b == 10 or b == 13 then
        i = i + 1
      else
        break
      end
    end
  end

  local function is_digit()
    local b = src:byte(i)
    return b ~= nil and b >= 48 and b <= 57
  end

  local parse_value

  local function parse_string()
    i = i + 1
    while i <= n do
      local b = src:byte(i)
      if b == 34 then
        i = i + 1
        return true
      elseif b == 92 then
        i = i + 1
        if i > n then
          return fail("unterminated string escape")
        end
        local esc = src:sub(i, i)
        if esc == '"' or esc == "\\" or esc == "/" then
          i = i + 1
        elseif esc == "b" or esc == "f" or esc == "n" or esc == "r" or esc == "t" then
          i = i + 1
        elseif esc == "u" then
          local hex = src:sub(i + 1, i + 4)
          if #hex < 4 or not hex:match("^%x%x%x%x$") then
            return fail("invalid unicode escape")
          end
          i = i + 5
        else
          return fail("invalid escape sequence")
        end
      elseif b < 32 then
        return fail("unescaped control character in string")
      else
        i = i + 1
      end
    end
    return fail("unterminated string")
  end

  local function parse_number()
    if src:byte(i) == 45 then
      i = i + 1
      if i > n then
        return fail("invalid number")
      end
    end
    local b = src:byte(i)
    if b == 48 then
      i = i + 1
      if i <= n and is_digit() then
        return fail("leading zeros are not allowed")
      end
    elseif b ~= nil and b >= 49 and b <= 57 then
      i = i + 1
      while i <= n and is_digit() do
        i = i + 1
      end
    else
      return fail("invalid number")
    end
    if i <= n and src:byte(i) == 46 then
      i = i + 1
      if not is_digit() then
        return fail("expected digit after decimal point")
      end
      while i <= n and is_digit() do
        i = i + 1
      end
    end
    if i <= n and (src:byte(i) == 101 or src:byte(i) == 69) then
      i = i + 1
      if i <= n and (src:byte(i) == 43 or src:byte(i) == 45) then
        i = i + 1
      end
      if not is_digit() then
        return fail("expected digit in exponent")
      end
      while i <= n and is_digit() do
        i = i + 1
      end
    end
    return true
  end

  local function parse_literal(word)
    if src:sub(i, i + #word - 1) == word then
      i = i + #word
      return true
    end
    return fail("invalid literal")
  end

  parse_value = function(depth)
    if depth > MAX_DEPTH then
      return fail("nesting too deep")
    end
    skip_ws()
    if i > n then
      return fail("unexpected end of input")
    end
    local b = src:byte(i)
    if b == 123 then
      i = i + 1
      skip_ws()
      if i <= n and src:byte(i) == 125 then
        i = i + 1
        return true
      end
      while true do
        skip_ws()
        if i > n then
          return fail("unterminated object")
        end
        if src:byte(i) ~= 34 then
          return fail("expected string key in object")
        end
        local ok, err = parse_string()
        if not ok then
          return nil, err
        end
        skip_ws()
        if i > n or src:byte(i) ~= 58 then
          return fail("expected ':' after object key")
        end
        i = i + 1
        local value_ok, value_err = parse_value(depth + 1)
        if not value_ok then
          return nil, value_err
        end
        skip_ws()
        if i > n then
          return fail("unterminated object")
        end
        local sep = src:byte(i)
        if sep == 125 then
          i = i + 1
          return true
        elseif sep == 44 then
          i = i + 1
        else
          return fail("expected ',' or '}' in object")
        end
      end
    elseif b == 91 then
      i = i + 1
      skip_ws()
      if i <= n and src:byte(i) == 93 then
        i = i + 1
        return true
      end
      while true do
        skip_ws()
        if i > n then
          return fail("unterminated array")
        end
        local value_ok, value_err = parse_value(depth + 1)
        if not value_ok then
          return nil, value_err
        end
        skip_ws()
        if i > n then
          return fail("unterminated array")
        end
        local sep = src:byte(i)
        if sep == 93 then
          i = i + 1
          return true
        elseif sep == 44 then
          i = i + 1
        else
          return fail("expected ',' or ']' in array")
        end
      end
    elseif b == 34 then
      return parse_string()
    elseif b == 45 or (b ~= nil and b >= 48 and b <= 57) then
      return parse_number()
    elseif b == 116 then
      return parse_literal("true")
    elseif b == 102 then
      return parse_literal("false")
    elseif b == 110 then
      return parse_literal("null")
    end
    return fail("unexpected character")
  end

  local ok, err = parse_value(0)
  if not ok then
    return nil, err
  end
  skip_ws()
  if i <= n then
    return nil, string.format("Invalid JSON at byte %d: unexpected trailing content", i)
  end
  return true
end

function M.decode(text)
  if type(text) ~= "string" then
    return nil, "JSON input must be a string"
  end
  local ok, value = pcall(vim.json.decode, text)
  if not ok then
    return nil, tostring(value)
  end
  return value
end

function M.validate(text, opts)
  opts = opts or {}
  if type(text) ~= "string" then
    return false, nil, "JSON payload must be a string"
  end
  local trimmed = trim(text)
  if trimmed == "" then
    if opts.allow_empty then
      return true, nil, nil, ""
    end
    return false, nil, "JSON payload is empty"
  end
  if contains_non_json_literal(trimmed) then
    return false, nil, "Invalid JSON literal (only true, false, and null are allowed)"
  end
  local strict_ok, strict_err = strict_parse(trimmed)
  if not strict_ok then
    return false, nil, strict_err
  end
  local ok, value = pcall(vim.json.decode, trimmed)
  if not ok then
    local message = tostring(value):gsub("^.*decode:%d+:%s*", "")
    return false, nil, message
  end
  return true, value, nil, trimmed
end

function M.is_valid(text)
  local ok = M.validate(text)
  return ok
end

local function pretty_raw(raw)
  local out = {}
  local level = 0
  local indent = "  "
  local i, n = 1, #raw
  local function newline()
    out[#out + 1] = "\n" .. string.rep(indent, level)
  end
  while i <= n do
    local ch = raw:sub(i, i)
    if ch == '"' then
      local j = i + 1
      while j <= n do
        local c = raw:sub(j, j)
        if c == "\\" then
          j = j + 2
        elseif c == '"' then
          break
        else
          j = j + 1
        end
      end
      if j > n then j = n end
      out[#out + 1] = raw:sub(i, j)
      i = j + 1
    elseif ch == "{" or ch == "[" then
      local close = ch == "{" and "}" or "]"
      local j = i + 1
      while j <= n and raw:sub(j, j):match("%s") do
        j = j + 1
      end
      if raw:sub(j, j) == close then
        out[#out + 1] = ch .. close
        i = j + 1
      else
        out[#out + 1] = ch
        level = level + 1
        newline()
        i = i + 1
      end
    elseif ch == "}" or ch == "]" then
      level = math.max(0, level - 1)
      newline()
      out[#out + 1] = ch
      i = i + 1
    elseif ch == "," then
      out[#out + 1] = ","
      newline()
      i = i + 1
    elseif ch == ":" then
      out[#out + 1] = ": "
      i = i + 1
    elseif ch:match("%s") then
      i = i + 1
    else
      local j = i
      while j <= n and not raw:sub(j, j):match("[%s,%:%[%]{}]") do
        j = j + 1
      end
      out[#out + 1] = raw:sub(i, j - 1)
      i = j
    end
  end
  return table.concat(out)
end

function M.pretty(value)
  if value == nil then
    return ""
  end
  if type(value) ~= "string" then
    local ok, encoded = pcall(vim.json.encode, value)
    if not ok then
      return tostring(value)
    end
    value = encoded
  end
  local ok, _, _, trimmed = M.validate(value)
  if not ok then
    return value
  end
  if trimmed == "" then
    return ""
  end
  return pretty_raw(trimmed)
end

local function compact_raw(raw)
  local out = {}
  local i, n = 1, #raw
  local in_string = false
  while i <= n do
    local ch = raw:sub(i, i)
    if in_string then
      out[#out + 1] = ch
      if ch == "\\" then
        out[#out + 1] = raw:sub(i + 1, i + 1)
        i = i + 2
      else
        if ch == '"' then
          in_string = false
        end
        i = i + 1
      end
    elseif ch == '"' then
      in_string = true
      out[#out + 1] = ch
      i = i + 1
    elseif ch:match("%s") then
      i = i + 1
    else
      out[#out + 1] = ch
      i = i + 1
    end
  end
  return table.concat(out)
end

function M.compact(value)
  if value == nil then
    return ""
  end
  if type(value) ~= "string" then
    local ok, encoded = pcall(vim.json.encode, value)
    if not ok then
      return tostring(value)
    end
    value = encoded
  end
  local ok, _, _, trimmed = M.validate(value)
  if not ok or trimmed == "" then
    return value
  end
  return compact_raw(trimmed)
end

function M.try_decode(text)
  return M.decode(text)
end

return M
