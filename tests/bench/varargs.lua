local function count(...) return select("#", ...) end
local function sum(...)
  local s = 0
  for i = 1, select("#", ...) do s = s + (select(i, ...)) end
  return s
end
local function pack(...) local t = {...} return #t end
local function pass(f, ...) return f(...) end
local function rest(first, ...) if first then return first + rest(...) end return 0 end
local total, list = 0, {1, 2, 3, 4, 5, 6, 7, 8}
for i = 1, 300000 do
  total = total + sum(i, 2, 3, 4) + count(i, nil, nil) + pack(i, i, i, i)
  total = total + pass(count, i, i) + pass(math.max, i, 3, 5) + rest(1, 2, 3)
  local a, b, c = table.unpack(list, 2, 6)
  total = total + a + b + c + table.pack(i, i).n
end
print(total)
