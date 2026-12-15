local M = {}

local DEFAULTS = {
  url = "http://localhost:3000",
  namespace = "/",
  path = "/socket.io",
  auth = {},
  extra_headers = {},
  query = {},
  transports = { "websocket" },
  reconnection = true,
  timeout = 10000,
  ack_timeout = 5000,
  on_any = true,
  listeners = {},
  log_limit = 1000,
  history_limit = 100,
  profiles = {
    project_file = ".socketio.json",
    user_file = "~/.socketio.json",
    search_parents = true,
  },
  bridge = {
    node = "node",
    startup_timeout = 5000,
    shutdown_timeout = 1500,
    auto_install = "prompt",
  },
  ui = {
    border = "rounded",
    emitter_ratio = 0.42,
    split_position = "auto",
  },
}

M.DEFAULTS = vim.deepcopy(DEFAULTS)

local function detect_root()
  local source = debug.getinfo(1, "S").source or ""
  if source:sub(1, 1) == "@" then
    source = source:sub(2)
  end
  local full = vim.fn.fnamemodify(source, ":p")
  local root = vim.fn.fnamemodify(full, ":h:h:h")
  return (root:gsub("\\", "/"))
end

M.root = detect_root()

local function is_list(value)
  if type(value) ~= "table" then
    return false
  end
  if vim.islist then
    return vim.islist(value)
  end
  return vim.tbl_islist(value)
end

function M.deep_merge(base, override)
  if type(base) ~= "table" then
    return vim.deepcopy(override)
  end
  if type(override) ~= "table" then
    return vim.deepcopy(override)
  end
  local result = vim.deepcopy(base)
  for key, value in pairs(override) do
    if type(value) == "table" and type(result[key]) == "table" and not is_list(value) and not is_list(result[key]) then
      result[key] = M.deep_merge(result[key], value)
    else
      result[key] = vim.deepcopy(value)
    end
  end
  return result
end

local function apply_aliases(opts)
  local out = vim.deepcopy(opts)
  local aliases = {
    { "extraHeaders", "extra_headers" },
    { "onAny", "on_any" },
    { "ackTimeout", "ack_timeout" },
    { "logLimit", "log_limit" },
    { "historyLimit", "history_limit" },
    { "defaultProfile", "default_profile" },
    { "reconnectionAttempts", "reconnection_attempts" },
    { "reconnectionDelay", "reconnection_delay" },
    { "reconnectionDelayMax", "reconnection_delay_max" },
    { "randomizationFactor", "randomization_factor" },
    { "withCredentials", "with_credentials" },
  }
  for _, pair in ipairs(aliases) do
    if out[pair[1]] ~= nil and out[pair[2]] == nil then
      out[pair[2]] = out[pair[1]]
    end
    out[pair[1]] = nil
  end
  if type(out.bridge) == "table" then
    local b = out.bridge
    if b.startupTimeout ~= nil and b.startup_timeout == nil then
      b.startup_timeout = b.startupTimeout
    end
    if b.shutdownTimeout ~= nil and b.shutdown_timeout == nil then
      b.shutdown_timeout = b.shutdownTimeout
    end
    if b.autoInstall ~= nil and b.auto_install == nil then
      b.auto_install = b.autoInstall
    end
    b.startupTimeout = nil
    b.shutdownTimeout = nil
    b.autoInstall = nil
  end
  if type(out.ui) == "table" then
    local u = out.ui
    if u.emitterRatio ~= nil and u.emitter_ratio == nil then
      u.emitter_ratio = u.emitterRatio
    end
    if u.splitPosition ~= nil and u.split_position == nil then
      u.split_position = u.splitPosition
    end
    u.emitterRatio = nil
    u.splitPosition = nil
  end
  if type(out.profiles) == "table" then
    local p = out.profiles
    if p.projectFile ~= nil and p.project_file == nil then
      p.project_file = p.projectFile
    end
    if p.userFile ~= nil and p.user_file == nil then
      p.user_file = p.userFile
    end
    if p.searchParents ~= nil and p.search_parents == nil then
      p.search_parents = p.searchParents
    end
    p.projectFile = nil
    p.userFile = nil
    p.searchParents = nil
  end
  return out
end

M.options = vim.deepcopy(DEFAULTS)
M._user_setup = false
M.apply_aliases = apply_aliases

function M.setup(opts)
  if opts ~= nil and type(opts) ~= "table" then
    error("socketio.setup(opts): opts must be a table")
  end
  local normalized = apply_aliases(opts or {})
  M.options = M.deep_merge(DEFAULTS, normalized)
  M._user_setup = true
  return M.options
end

function M.get()
  return M.options
end

function M.reset()
  M.options = vim.deepcopy(DEFAULTS)
  M._user_setup = false
  return M.options
end

function M.endpoint_label(url, namespace)
  local raw_url = tostring(url or "")
  local clean_url = raw_url:gsub("/+$", "")
  local ns = type(namespace) == "string" and vim.trim(namespace) or ""
  if ns == "" or ns == "/" then
    return raw_url
  end
  if ns:sub(1, 1) ~= "/" then
    ns = "/" .. ns
  end
  if #ns > 1 then
    ns = ns:gsub("/+$", "")
  end
  if ns == "" or ns == "/" then
    return raw_url
  end
  if #clean_url >= #ns and clean_url:sub(-#ns) == ns then
    return clean_url
  end
  return clean_url .. ns
end

function M.resolve_executable(name)
  if type(name) ~= "string" or name == "" then
    return nil
  end
  local candidates = { name }
  if vim.fn.has("win32") == 1 then
    candidates = { name .. ".exe", name .. ".cmd", name .. ".bat", name .. ".com", name }
  end
  local seen = {}
  for _, candidate in ipairs(candidates) do
    if not seen[candidate] then
      seen[candidate] = true
      local path = vim.fn.exepath(candidate)
      if path == "" and vim.fn.executable(candidate) == 1 then
        path = candidate
      end
      if path ~= "" then
        return path
      end
    end
  end
  return nil
end

function M.resolve_bridge(opts)
  opts = opts or {}
  local bridge_opts = opts.bridge or M.options.bridge or {}
  local root = M.root
  local script = bridge_opts.script
  local custom_script = type(script) == "string" and script ~= ""
  if not custom_script then
    local bundled = root .. "/bridge/dist/index.js"
    if vim.fn.filereadable(bundled) == 1 then
      script = bundled
    else
      script = root .. "/bridge/index.js"
    end
  else
    script = vim.fn.expand(script)
  end
  local cwd = bridge_opts.cwd
  if not cwd or cwd == "" then
    if not custom_script and script:match("/bridge/dist/index%.js$") then
      cwd = root .. "/bridge"
    else
      cwd = vim.fn.fnamemodify(script, ":h")
    end
  else
    cwd = vim.fn.expand(cwd)
  end
  return {
    node = bridge_opts.node or "node",
    script = script,
    cwd = cwd,
    startup_timeout = bridge_opts.startup_timeout or 5000,
    shutdown_timeout = bridge_opts.shutdown_timeout or 1500,
    auto_install = bridge_opts.auto_install,
    bundled = (not custom_script) and script:match("/bridge/dist/index%.js$") ~= nil,
  }
end

function M.has_bridge_deps(resolved)
  resolved = resolved or M.resolve_bridge()
  if resolved.bundled and vim.fn.filereadable(resolved.script) == 1 then
    return true, "bundled"
  end
  local dep_path = resolved.cwd .. "/node_modules/socket.io-client/package.json"
  if vim.fn.filereadable(dep_path) == 1 then
    return true, dep_path
  end
  return false, dep_path
end

return M
