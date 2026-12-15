local config = require("socketio.config")
local ndjson = require("socketio.ndjson")

local M = {}

local function trim(text)
  return (tostring(text or ""):gsub("%s+$", ""))
end

local function read_file_json(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil
  end
  local ok_decode, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not ok_decode then
    return nil
  end
  return decoded
end

local function smoke_handshake(opts)
  local lines = {}
  local stderr_lines = {}
  local exited = nil
  local reader = ndjson.new_line_reader(function(line)
    lines[#lines + 1] = line
  end)
  local stderr_reader = ndjson.new_line_reader(function(line)
    stderr_lines[#stderr_lines + 1] = line
  end)

  local ok_spawn, proc = pcall(vim.system, { opts.node, opts.script }, {
    stdin = true,
    cwd = opts.cwd,
    stdout = function(_, data)
      if data and data ~= "" then
        reader:feed(data)
      end
    end,
    stderr = function(_, data)
      if data and data ~= "" then
        stderr_reader:feed(data)
      end
    end,
  }, function(result)
    exited = result
  end)

  if not ok_spawn or not proc then
    return false, "Failed to spawn bridge: " .. tostring(proc)
  end

  local function find_message(predicate)
    for _, line in ipairs(lines) do
      local decoded, err = ndjson.decode(line)
      if decoded and type(decoded) == "table" and predicate(decoded) then
        return decoded
      end
      local _ = err
    end
    return nil
  end

  local cleanup = function()
    if exited == nil then
      pcall(function()
        proc:write((ndjson.encode({ cmd = "shutdown", id = "health-shutdown" }) or "") .. "\n")
      end)
      pcall(function()
        proc:write(nil)
      end)
      vim.wait(1000, function()
        return exited ~= nil
      end, 20)
      if exited == nil then
        pcall(function()
          proc:kill("sigkill")
        end)
        pcall(function()
          proc:wait(1000)
        end)
      end
    end
  end

  local stderr_tail = function()
    if #stderr_lines == 0 then
      return ""
    end
    local start = math.max(1, #stderr_lines - 4)
    return table.concat(stderr_lines, "; ", start, #stderr_lines)
  end

  vim.wait(opts.timeout or 5000, function()
    return find_message(function(msg)
      return msg.type == "ready"
    end) ~= nil or exited ~= nil
  end, 25)
  reader:flush()
  stderr_reader:flush()

  local ready = find_message(function(msg)
    return msg.type == "ready"
  end)
  if not ready then
    local detail = stderr_tail()
    cleanup()
    return false, "Bridge did not send ready handshake" .. (detail ~= "" and (": " .. detail) or "")
  end

  local ping_id = "health-ping"
  pcall(function()
    proc:write((ndjson.encode({ cmd = "ping", id = ping_id }) or "") .. "\n")
  end)
  vim.wait(opts.timeout or 5000, function()
    return find_message(function(msg)
      return msg.type == "pong" and msg.id == ping_id
    end) ~= nil or exited ~= nil
  end, 25)
  reader:flush()
  local pong = find_message(function(msg)
    return msg.type == "pong" and msg.id == ping_id
  end)
  if not pong then
    local detail = stderr_tail()
    cleanup()
    return false, "Bridge did not answer ping" .. (detail ~= "" and (": " .. detail) or "")
  end

  pcall(function()
    proc:write((ndjson.encode({ cmd = "shutdown", id = "health-shutdown" }) or "") .. "\n")
  end)
  pcall(function()
    proc:write(nil)
  end)
  vim.wait(1500, function()
    return exited ~= nil
  end, 20)
  if exited == nil then
    cleanup()
    return false, "Bridge did not exit after shutdown"
  end
  local detail = ""
  if type(exited) == "table" and exited.code and exited.code ~= 0 then
    detail = " (exit code " .. tostring(exited.code) .. ")"
  end
  return true, string.format("ready + ping/pong handshake succeeded (pid %s, node %s)%s", tostring(ready.pid), tostring(ready.node), detail)
end

function M.check()
  vim.health.start("socketio.nvim")

  local version = vim.version()
  if version.major > 0 or (version.major == 0 and version.minor >= 10) then
    vim.health.ok(string.format("Neovim %d.%d.%d (>= 0.10)", version.major, version.minor, version.patch or 0))
  else
    vim.health.error(string.format("Neovim %d.%d.%d is too old; 0.10+ is required", version.major, version.minor, version.patch or 0))
  end

  local bridge_opts = config.resolve_bridge()
  local node = bridge_opts.node
  local node_exe = config.resolve_executable(node)
  local npm_exe = config.resolve_executable("npm")

  if node_exe then
    local ok_run, result = pcall(function()
      return vim.system({ node_exe, "--version" }, { text = true }):wait(5000)
    end)
    if ok_run and type(result) == "table" and result.code == 0 then
      local node_version = trim(result.stdout)
      local major = tonumber(node_version:match("^v?(%d+)")) or 0
      if major >= 18 then
        vim.health.ok("node: " .. node_version .. " (" .. node .. ")")
      else
        vim.health.warn("node: " .. node_version .. " (>= 18 recommended)")
      end
    else
      vim.health.error("node exists but failed to run: " .. tostring(result and result.stderr or result))
    end
  else
    vim.health.error("node not found in PATH (required for the Socket.IO bridge)")
  end

  if npm_exe then
    local ok_run, result = pcall(function()
      return vim.system({ npm_exe, "--version" }, { text = true }):wait(5000)
    end)
    if ok_run and type(result) == "table" and result.code == 0 then
      vim.health.ok("npm: " .. trim(result.stdout))
    else
      vim.health.warn("npm exists but failed to run: " .. tostring(result and result.stderr or result))
    end
  else
    vim.health.warn("npm not found in PATH; needed to run `npm install` in bridge/")
  end

  if vim.fn.filereadable(bridge_opts.script) == 1 then
    vim.health.ok("bridge script: " .. bridge_opts.script)
  else
    vim.health.error("bridge script not found: " .. bridge_opts.script)
  end

  local has_deps, dep_info = config.has_bridge_deps(bridge_opts)
  if has_deps then
    if dep_info == "bundled" then
      vim.health.ok("bridge dependency socket.io-client (bundled)")
    else
      local dep = read_file_json(dep_info)
      local dep_version = dep and dep.version or "unknown"
      vim.health.ok("bridge dependency socket.io-client " .. tostring(dep_version) .. " installed")
    end
  else
    vim.health.error("bridge dependencies not installed; run :SocketIOInstall or: cd " .. bridge_opts.cwd .. " && npm install")
  end

  if vim.fn.filereadable(bridge_opts.script) == 1 and has_deps and node_exe then
    local smoke_opts = vim.tbl_extend("force", bridge_opts, { node = node_exe })
    local ok_handshake, detail = smoke_handshake(smoke_opts)
    if ok_handshake then
      vim.health.ok("bridge smoke handshake: " .. tostring(detail))
    else
      vim.health.error("bridge smoke handshake: " .. tostring(detail))
    end
  else
    vim.health.warn("bridge smoke handshake skipped (fix bridge/node issues first)")
  end
end

return M
