-- `next` goes on behind a key whose entry was removed, also after a collection.
local t = {}
for i = 1, 5 do t[("ab"):rep(i)] = i end
local left = 5
local k = next(t)
while k do
  local same = k:upper():lower()        -- the same text, made again
  k = nil
  t[same] = nil
  collectgarbage()
  left = left - 1
  k = next(t, same)
end
print(left, next(t))

-- a collection inside a loop removes the entry of a weak table, its key stays
local function count(t)
  local n = 0
  for k, v in pairs(t) do
    v = nil
    collectgarbage()
    n = n + 1
  end
  return n, next(t)
end
local function weak(mode) return setmetatable({}, {__mode = mode}) end
local names = weak("v")
for i = 1, 5 do names["name" .. i] = {} end
print(count(names))
local numbers = weak("v")
for i = 1, 5 do numbers[i * 1000] = {} numbers[i + 0.5] = {} end
print(count(numbers))
local objects, keys = weak("kv"), {}
for i = 1, 5 do keys[i] = {} objects[keys[i]] = {} end
print(count(objects))

-- a long key without a loop goes together with its value
collectgarbage()
local before = collectgarbage("count")
local long = weak("v")
long[("x"):rep(1 << 22)] = {}
collectgarbage()
collectgarbage()
print(next(long), collectgarbage("count") < before + 1000)
