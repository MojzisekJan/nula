-- A hook that calls a function longer than all before it: the lines after it are still reported.
local long = load("local x = 0 " .. ("x = x + 1 "):rep(500) .. "return x")
local function f()
  local a = 1
  a = a + 1
  return a
end
local first = true
debug.sethook(function(event, line)
  if first then first = false long() end
  print(event, line)
end, "l")
f()
f()
debug.sethook()
debug.sethook(function() end, "", 1)
local t = setmetatable({}, {__add = function() return load("local x = 0 " .. ("x = x + 1 "):rep(3000) .. "return x")() end})
print(t + t)
table.sort({3, 2, 1}, function(a, b) load("local x = 0 " .. ("x = x + 1 "):rep(9000) .. "return x")() return a < b end)
debug.sethook()
