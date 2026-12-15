local H = {
  passed = 0,
  failed = 0,
  failures = {},
}

local function fmt(value)
  local ok, result = pcall(vim.inspect, value)
  if ok then
    return result
  end
  return tostring(value)
end

function H.eq(actual, expected, message)
  if not vim.deep_equal(actual, expected) then
    error((message or "equality assertion failed") .. "\n  expected: " .. fmt(expected) .. "\n  actual:   " .. fmt(actual), 2)
  end
end

function H.neq(actual, expected, message)
  if vim.deep_equal(actual, expected) then
    error((message or "inequality assertion failed") .. "\n  both were: " .. fmt(actual), 2)
  end
end

function H.ok(value, message)
  if not value then
    error(message or ("expected truthy value, got " .. fmt(value)), 2)
  end
  return value
end

function H.contains(haystack, needle, message)
  if type(haystack) ~= "string" or not haystack:find(needle, 1, true) then
    error((message or "expected string to contain substring") .. "\n  haystack: " .. fmt(haystack) .. "\n  needle:   " .. fmt(needle), 2)
  end
end

function H.not_contains(haystack, needle, message)
  if type(haystack) == "string" and haystack:find(needle, 1, true) then
    error((message or "expected string NOT to contain substring") .. "\n  haystack: " .. fmt(haystack) .. "\n  needle:   " .. fmt(needle), 2)
  end
end

function H.matches(value, pattern, message)
  if type(value) ~= "string" or not value:match(pattern) then
    error((message or "expected string to match pattern") .. "\n  value:   " .. fmt(value) .. "\n  pattern: " .. fmt(pattern), 2)
  end
end

function H.test(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    H.passed = H.passed + 1
    io.stdout:write("  PASS  " .. name .. "\n")
  else
    H.failed = H.failed + 1
    H.failures[#H.failures + 1] = { name = name, err = err }
    io.stdout:write("  FAIL  " .. name .. "\n" .. tostring(err) .. "\n")
  end
  io.stdout:flush()
end

function H.suite(name)
  io.stdout:write("\n== " .. name .. " ==\n")
  io.stdout:flush()
end

function H.finish(label)
  io.stdout:write(string.format("\n%s: %d passed, %d failed\n", label or "Lua tests", H.passed, H.failed))
  io.stdout:flush()
  if H.failed > 0 then
    local names = {}
    for _, failure in ipairs(H.failures) do
      names[#names + 1] = failure.name
    end
    error(string.format("%d failure(s): %s", H.failed, table.concat(names, "; ")))
  end
end

return H
