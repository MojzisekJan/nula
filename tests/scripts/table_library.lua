local function show(...) print(select("#", ...), ...) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
local function list(t) return "{" .. table.concat(t, ",") .. "}" end
local t = {}
table.insert(t, "a"); table.insert(t, 1, "b"); table.insert(t, 2, "c"); table.insert(t, 4, "d"); print(list(t))
show(table.remove(t)); show(table.remove(t, 1)); show(table.remove(t, 1)); print(list(t)); show(table.remove(t)); show(table.remove(t)); show(table.remove(t, 0)); show(table.remove({}, 0)); show(table.remove({1, 2, 3}, 4))
print(list({}), list({1, 2.5, "x"}), table.concat({1, 2, 3}, ", ", 2), table.concat({1, 2, 3}, ", ", 2, 3), table.concat({1, 2}, "x", 3), table.concat({[5] = "five"}, "", 5, 5), table.concat({1, 2, 3}, 0))
show(table.unpack({1, 2, 3})); show(table.unpack({1, 2, 3}, 2)); show(table.unpack({1, 2, 3}, 2, 5)); show(table.unpack({}, 1, 3)); show(table.unpack({1, 2}, 3)); show(table.unpack({}, math.maxinteger, math.maxinteger)); show(table.unpack({n = 3}, 1, 2))
local p = table.pack(1, nil, 3, nil); print(p.n, p[1], p[2], p[3]); print(table.pack().n)
print(list(table.move({1, 2, 3}, 1, 3, 2)), list(table.move({1, 2, 3}, 2, 3, 1)), list(table.move({1, 2, 3}, 1, 3, 1, {})), list(table.move({1, 2, 3}, 1, 0, 5)), list(table.move({1, 2, 3}, 2, 3, 4)))
try(table.insert, {}, 5, 1); try(table.insert, {}, 0, 1); try(table.insert, {}); try(table.insert, {}, 1, 2, 3); try(table.insert, nil, 1); try(table.insert, {}, "x", 1); try(table.remove, {1, 2, 3}, 7); try(table.concat, {1, {}, 3}); try(table.concat, {1, 2}, "", 1, 3); try(table.concat, {}, {}); try(table.unpack, {}, 1, 1e7); try(table.unpack, {}, 1, 1 << 40); try(table.move, {}, 1, 2); try(table.move, {}, math.mininteger, 0, 1); try(table.move, {}, 1, 2, math.maxinteger); try(table.sort, {1, 2}, 1); try(table.sort, 1); try(table.unpack)
-- sort
for _, n in ipairs{0, 1, 2, 3, 4, 5, 10, 99, 100, 101, 500, 3000} do
  local a, seed = {}, n
  for i = 1, n do seed = (seed * 1103515245 + 12345) % 2147483648; a[i] = seed % 1000 end
  table.sort(a)
  local ok = true
  for i = 2, n do ok = ok and a[i - 1] <= a[i] end
  table.sort(a, function(x, y) return x > y end)
  for i = 2, n do ok = ok and a[i - 1] >= a[i] end
  print(n, ok, a[1], a[n])
end
local words = {"pear", "apple", "fig", "Zoo", "apple2", ""}; table.sort(words); print(list(words))
local objects = {}; for i = 1, 5 do objects[i] = setmetatable({v = (i * 7) % 5}, {__lt = function(a, b) return a.v < b.v end}) end
table.sort(objects); for i = 1, 5 do print(objects[i].v) end
try(table.sort, {1, "x"}); try(table.sort, {1, 2, {}}); try(table.sort, {3, 2, 1}, function() error("in order") end); try(table.sort, {1, 2, 3, 4, 5}, function(a, b) return true end)
print(pcall(table.sort, {1, 2, nil, 4}))
-- metamethods
local log = {}
local proxy = setmetatable({}, {__index = function(_, i) log[#log + 1] = "r" .. i; if i <= 3 then return i * 10 end end, __newindex = function(_, i, v) log[#log + 1] = "w" .. i .. "=" .. tostring(v) end, __len = function() return 3 end})
table.insert(proxy, 1, "new"); print(list(log)); log = {}; print(table.remove(proxy, 1), list(log)); print(table.concat(proxy, "-"), table.unpack(proxy))
try(table.insert, setmetatable({}, {__len = function() return "x" end}), 1); try(table.concat, setmetatable({}, {__len = function() return 1.5 end})); print(#table.pack(table.unpack(setmetatable({}, {__len = function() return 2 end}))))
