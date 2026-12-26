-- The count comes back to the same number after garbage of every kind.
local function count() collectgarbage() collectgarbage() return collectgarbage("count") end
local function none() end
local kinds = {
  text = function() return string.rep("b", 100) end,
  cycle = function() local a = {} a.a = a return a end,
  global = function() X = {} X.x = X X = nil end,
  to_globals = function() local t = {_G} t.t = t end,
  closure = function() local f f = function() return f, print end return f end,
  chunk = function() return load("function g() return g end return g")() end,
  coroutine = function()
    local co co = coroutine.create(function() coroutine.yield(co) end)
    coroutine.resume(co)
  end,
  weak = function() local t = setmetatable({}, {__mode = "kv"}) t[{}] = 1 t[1] = {t} end,
  finalizer = function() local t = setmetatable({}, {__gc = none}) t.t = t end,
}
local names = {}
for name in pairs(kinds) do names[#names + 1] = name end
table.sort(names)
for _, name in ipairs(names) do
  local f = kinds[name]
  for _ = 1, 500 do f() end
  g = nil
  count()                             -- lists of the interpreter have their size now
  for _ = 1, 500 do f() end
  g = nil
  local before = count()
  for _ = 1, 500 do f() end
  g = nil
  print(name, math.abs(count() - before) < 4)
  local kept = count()
  local s = string.rep("c", 100)
  print(collectgarbage("count") - kept < 2)
end
