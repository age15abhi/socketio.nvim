local config = require("socketio.config")

local M = {}

local function interpolate(value, missing)
  local kind = type(value)
  if kind == "string" then
    return (value:gsub("%${([%w_]+)}", function(name)
      local env_value = vim.env[name]
      if env_value == nil then
        missing[name] = true
        return ""
      end
      return env_value
    end))
  elseif kind == "table" then
    local out = {}
    local mt = getmetatable(value)
    if mt ~= nil then
      setmetatable(out, mt)
    end
    for key, child in pairs(value) do
      out[interpolate(key, missing)] = interpolate(child, missing)
    end
    return out
  end
  return value
end

local function read_json_file(path)
  local ok_read, lines = pcall(vim.fn.readfile, path)
  if not ok_read or type(lines) ~= "table" then
    return nil, "Unable to read " .. path
  end
  local content = table.concat(lines, "\n")
  content = content:gsub("^\239\187\191", "")
  if content:match("^%s*$") then
    return {}
  end
  local ok_decode, decoded = pcall(vim.json.decode, content)
  if not ok_decode then
    return nil, "Invalid JSON in " .. path .. ": " .. tostring(decoded)
  end
  if type(decoded) ~= "table" then
    return nil, "Config root must be a JSON object in " .. path
  end
  return decoded
end

local function find_project_file(project_file, search_parents)
  if not project_file or project_file == "" then
    return nil
  end
  local expanded = vim.fn.expand(project_file)
  local is_absolute = project_file:match("^[/\\]") ~= nil
    or project_file:match("^%a:[/\\]") ~= nil
    or project_file:sub(1, 1) == "~"
  if is_absolute then
    if vim.fn.filereadable(expanded) == 1 then
      return vim.fn.fnamemodify(expanded, ":p")
    end
    return nil
  end
  local dir = vim.fn.getcwd()
  while dir and dir ~= "" do
    local candidate = dir .. "/" .. project_file
    if vim.fn.filereadable(candidate) == 1 then
      return vim.fn.fnamemodify(candidate, ":p")
    end
    if not search_parents then
      break
    end
    local parent = vim.fn.fnamemodify(dir, ":h")
    if not parent or parent == dir then
      break
    end
    dir = parent
  end
  return nil
end

local function normalize_transports(value)
  if type(value) ~= "table" then
    return nil
  end
  local out = {}
  for _, item in ipairs(value) do
    if item == "websocket" or item == "polling" then
      table.insert(out, item)
    end
  end
  if #out == 0 then
    return nil
  end
  return out
end

local function normalize_profile(raw, source, path)
  if type(raw) ~= "table" then
    return nil, "Profile definition must be an object"
  end
  local profile = {}
  profile.url = raw.url
  if type(raw.namespace) == "string" and raw.namespace ~= "" then
    local namespace = raw.namespace
    if namespace:sub(1, 1) ~= "/" then
      namespace = "/" .. namespace
    end
    if #namespace > 1 then
      namespace = namespace:gsub("/+$", "")
    end
    profile.namespace = namespace ~= "" and namespace or "/"
  end
  if type(raw.path) == "string" and raw.path ~= "" then
    local path = raw.path
    if path:sub(1, 1) ~= "/" then
      path = "/" .. path
    end
    profile.path = path
  end
  if type(raw.auth) == "table" then
    profile.auth = raw.auth
  end
  local headers = raw.extraHeaders
  if headers == nil then
    headers = raw.extra_headers
  end
  if type(headers) == "table" then
    profile.extra_headers = headers
  end
  if type(raw.query) == "table" then
    profile.query = raw.query
  end
  local transports = normalize_transports(raw.transports)
  if transports then
    profile.transports = transports
  end
  if raw.reconnection ~= nil then
    profile.reconnection = raw.reconnection ~= false and raw.reconnection ~= "false"
  end
  local function number_alias(a, b)
    local value = raw[a]
    if value == nil then
      value = raw[b]
    end
    if type(value) == "number" then
      return value
    end
    return nil
  end
  profile.reconnection_attempts = number_alias("reconnectionAttempts", "reconnection_attempts")
  profile.reconnection_delay = number_alias("reconnectionDelay", "reconnection_delay")
  profile.reconnection_delay_max = number_alias("reconnectionDelayMax", "reconnection_delay_max")
  profile.randomization_factor = number_alias("randomizationFactor", "randomization_factor")
  profile.timeout = number_alias("timeout", "connect_timeout")
  profile.ack_timeout = number_alias("ackTimeout", "ack_timeout")
  if raw.onAny ~= nil or raw.on_any ~= nil then
    local value = raw.onAny
    if value == nil then
      value = raw.on_any
    end
    profile.on_any = value ~= false and value ~= "false"
  end
  if type(raw.listeners) == "table" then
    local listeners = {}
    for _, name in ipairs(raw.listeners) do
      if type(name) == "string" and name ~= "" then
        table.insert(listeners, name)
      end
    end
    profile.listeners = listeners
  end
  local with_credentials = raw.withCredentials
  if with_credentials == nil then
    with_credentials = raw.with_credentials
  end
  if type(with_credentials) == "boolean" then
    profile.with_credentials = with_credentials
  end
  profile._source = source
  profile._path = path
  return profile
end

local function encode_payload_value(value)
  if type(value) == "table" and next(value) == nil then
    local ok, encoded = pcall(vim.json.encode, value)
    if ok and encoded then
      return encoded
    end
  end
  local ok, encoded = pcall(vim.json.encode, value)
  if not ok then
    return nil, tostring(encoded)
  end
  return encoded
end

local function normalize_template(name, raw, source)
  local template = {
    name = name,
    event = name,
    payload = nil,
    payload_raw = nil,
    ack = false,
    description = nil,
    _source = source,
  }
  if type(raw) == "string" then
    template.event = raw
    return template
  end
  if type(raw) ~= "table" then
    return nil, "Saved event '" .. tostring(name) .. "' must be an object or string"
  end
  if raw.event ~= nil then
    if type(raw.event) ~= "string" or raw.event == "" then
      return nil, "Saved event '" .. tostring(name) .. "' has an invalid event name"
    end
    template.event = raw.event
    local raw_payload = raw.payloadRaw
    if raw_payload == nil then
      raw_payload = raw.payload_raw
    end
    if raw_payload ~= nil then
      if type(raw_payload) ~= "string" then
        return nil, "Saved event '" .. tostring(name) .. "' payloadRaw must be a string"
      end
      template.payload_raw = raw_payload
    elseif raw.payload ~= nil then
      local encoded, err = encode_payload_value(raw.payload)
      if not encoded then
        return nil, "Saved event '" .. tostring(name) .. "' has an unserializable payload: " .. tostring(err)
      end
      template.payload_raw = encoded
    end
  else
    local encoded, err = encode_payload_value(raw)
    if not encoded then
      return nil, "Saved event '" .. tostring(name) .. "' has an unserializable payload: " .. tostring(err)
    end
    template.payload_raw = encoded
  end
  if raw.ack ~= nil then
    template.ack = raw.ack == true
  end
  if type(raw.description) == "string" then
    template.description = raw.description
  end
  return template
end

local function process_events(events, source, result)
  if type(events) ~= "table" then
    return
  end
  if vim.islist(events) then
    for _, item in ipairs(events) do
      if type(item) == "table" and type(item.name) == "string" and item.name ~= "" then
        local template, err = normalize_template(item.name, item, source)
        if template then
          result.events[item.name] = template
        elseif err then
          table.insert(result.errors, err)
        end
      else
        table.insert(result.errors, "Saved event entries must be objects with a non-empty 'name' field")
      end
    end
    return
  end
  for name, raw in pairs(events) do
    if type(name) == "string" and name ~= "" then
      local template, err = normalize_template(name, raw, source)
      if template then
        result.events[name] = template
      elseif err then
        table.insert(result.errors, err)
      end
    end
  end
end

local function merge_file_data(result, data, source, path, missing)
  if type(data.profiles) == "table" then
    for name, raw in pairs(data.profiles) do
      if type(name) == "string" and type(raw) == "table" then
        local profile, err = normalize_profile(raw, source, path)
        if profile then
          result.profiles[name] = profile
          if type(profile.listeners) == "table" then
            result.profile_listeners[name] = vim.deepcopy(profile.listeners)
          end
        elseif err then
          table.insert(result.errors, "Profile '" .. name .. "': " .. err)
        end
      elseif type(name) == "string" and name ~= "" then
        table.insert(result.errors, "Profile '" .. name .. "' must be an object in " .. tostring(path))
      end
    end
  end
  local default_name = data.default_profile
  if default_name == nil then
    default_name = data.defaultProfile
  end
  if type(default_name) == "string" and default_name ~= "" then
    result.default_profile = default_name
  end
  process_events(data.events, source, result)
  local _ = missing
end

function M.load(overrides)
  local cfg = config.get()
  local pconf = config.deep_merge(cfg.profiles or {}, overrides or {})
  local result = {
    profiles = {},
    events = {},
    default_profile = nil,
    errors = {},
    missing_env = {},
    files = { user = nil, project = nil },
    profile_listeners = {},
  }
  local missing = {}
  local sources = {}
  local user_file = vim.fn.expand(pconf.user_file or "")
  if user_file ~= "" and vim.fn.filereadable(user_file) == 1 then
    sources[#sources + 1] = { source = "user", path = vim.fn.fnamemodify(user_file, ":p") }
  end
  local project_path = find_project_file(pconf.project_file, pconf.search_parents ~= false)
  if project_path then
    sources[#sources + 1] = { source = "project", path = project_path }
  end
  for _, item in ipairs(sources) do
    local data, err = read_json_file(item.path)
    if not data then
      table.insert(result.errors, err)
    else
      local interpolated = interpolate(data, missing)
      result.files[item.source] = item.path
      merge_file_data(result, interpolated, item.source, item.path, missing)
    end
  end
  local missing_names = vim.tbl_keys(missing)
  table.sort(missing_names)
  result.missing_env = missing_names
  if result.default_profile and not result.profiles[result.default_profile] then
    table.insert(result.errors, "default_profile '" .. result.default_profile .. "' does not exist")
  end
  return result
end

function M.interpolate(value, missing)
  local miss = missing or {}
  return interpolate(value, miss), miss
end

return M
