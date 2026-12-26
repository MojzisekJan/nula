-- The stack is long after a deep recursion. Collections while functions run at several depths, then again deep.
local function deep(n) if n == 0 then return 0 end return 1 + deep(n - 1) end
local function many(a, ...)
  local a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19, a20 = ...
  local r = a()
  local b1, b2, b3, b4, b5, b6, b7, b8 = {}, {}, {}, {}, {}, {}, {}, {}
  return r, a1, a20, #{b1, b2, b3, b4, b5, b6, b7, b8}, select("#", ...)
end
print(deep(50000))
collectgarbage()
print(many(function() collectgarbage() return "x" end, table.unpack({}, 1, 40)))
print(deep(50000))
local co = coroutine.create(function(n)
  while true do
    local d = deep(n)
    collectgarbage()
    n = coroutine.yield(d, many(function() collectgarbage() return "y" end, 1, 2, 3))
  end
end)
for i, n in ipairs {10, 20000, 5, 30000} do print(coroutine.resume(co, n)) collectgarbage() end
local function level(n)
  local t = {n}
  if n % 500 == 0 then collectgarbage() end
  if n > 0 then t[2] = level(n - 1) end
  return t[1] + (t[2] or 0)
end
print(level(3000))
print(pcall(function() local function f() return 1 + f() end return f() end))
collectgarbage()
print(deep(1000), select("#", table.unpack({}, 1, 5000)))
