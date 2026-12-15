local source = debug.getinfo(1, "S").source:sub(2)
local root = vim.fn.fnamemodify(source, ":p:h:h")

local files = {}

local function collect(relative)
  local abs = root .. "/" .. relative
  local ok, entries = pcall(vim.fn.readdir, abs)
  if not ok then
    return
  end
  for _, name in ipairs(entries) do
    local child = relative .. "/" .. name
    local stat = vim.uv.fs_stat(root .. "/" .. child)
    if stat and stat.type == "directory" then
      collect(child)
    elseif stat and stat.type == "file" and name:match("%.lua$") then
      files[#files + 1] = child
    end
  end
end

for _, dir in ipairs({ "plugin", "ftdetect", "ftplugin", "lua", "tests" }) do
  collect(dir)
end
table.sort(files)

local failed = 0
for _, rel in ipairs(files) do
  local chunk, err = loadfile(root .. "/" .. rel)
  if chunk then
    io.stdout:write("  OK    " .. rel .. "\n")
  else
    failed = failed + 1
    io.stdout:write("  FAIL  " .. rel .. "\n        " .. tostring(err) .. "\n")
  end
end

io.stdout:write(string.format("\nLua syntax: %d files checked, %d failed\n", #files, failed))
io.stdout:flush()
return failed == 0
