-- Garbage in many shapes at the same time. The collector must free each object once.
local live = {}
local function shapes(i)
  local meta = {}
  meta.__index = meta
  local object = setmetatable({}, meta)     -- nothing but a metatable, two tables refer to it
  meta.first, meta.second = {object}, {object, name = object}
  local plain = {i, "text"}                 -- no refs, reached from a cycle and from outside
  meta.plain = plain
  live[i % 7 + 1] = plain
  local f, g
  function f() return g, plain end          -- closures that share cells
  function g() return f, i end
  meta.f, meta.both = f, {f, g, f}
  local count = i
  local function counter() count = count + 1 return count end   -- cell with a number
  meta.counter, meta.again = counter, {counter, {counter}}
  live[i % 5 + 10] = counter
  local by_key = {[plain] = 1, [object] = 2, [counter] = 3, [f] = 4}
  by_key[by_key] = by_key
  meta.by_key = by_key
  local co = coroutine.create(function(...) local all = {...} all[3] = coroutine.running() coroutine.yield(all) return meta end)
  coroutine.resume(co, object, f)
  meta.co = co
end
for round = 1, 20 do
  for i = 1, 100 do shapes(i) end
  collectgarbage()
end
collectgarbage()
local sum = 0
for i = 1, 7 do sum = sum + live[i][1] + #live[i][2] end
for i = 10, 14 do sum = sum + live[i]() end
print(sum)
collectgarbage() collectgarbage()
local before = collectgarbage("count")
for i = 1, 2000 do shapes(i % 100) end
collectgarbage() collectgarbage()
print(math.abs(collectgarbage("count") - before) < 100)
