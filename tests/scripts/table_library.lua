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
-- insert, remove and move against the same with single assignments, with values that are freed and in both parts of a table
do
  local function plain(t, n) local r = {} for i = 1, n do r[i] = type(t[i]) == "table" and t[i][1] or tostring(t[i]) end return table.concat(r, " ") end
  local seed = 7
  local function random(n) seed = seed * 1103515245 + 12345 & 0x7fffffff return seed // 65536 % n + 1 end
  local a, b = {}, {}
  for step = 1, 3000 do
    local n, what = #a, random(5)
    assert(n == #b)
    if what <= 3 and n < 40 then
      local at, v = random(n + 1), random(3) == 1 and step or random(2) == 1 and "text number " .. step or {step}
      table.insert(a, at, v)
      for i = n, at, -1 do b[i + 1] = b[i] end b[at] = v
    elseif n > 0 then
      local at = random(n)
      local v = b[at]
      for i = at, n do b[i] = b[i + 1] end
      assert(rawequal(table.remove(a, at), v))
    end
    assert(plain(a, #a + 1) == plain(b, #b + 1))
  end
  for step = 1, 500 do
    local x, y = {}, {}
    for i = 1, 12 do x[i] = random(4) > 1 and {i} or nil y[i] = random(4) > 1 and "y" .. i or nil end
    local first, last, to = random(8), random(12), random(10)
    local want = {}
    for i = 1, 30 do want[i] = plain({(step % 2 == 0 and x or y)[i]}, 1) end
    for i = first, last do want[to + i - first] = plain({x[i]}, 1) end
    local r = step % 2 == 0 and table.move(x, first, last, to) or table.move(x, first, last, to, y)
    for i = 1, 30 do assert(plain({r[i]}, 1) == want[i]) end
  end
  local weak = setmetatable({}, {__mode = "v"})
  local t = {} for i = 1, 5 do t[i] = {} weak[i] = t[i] end
  table.remove(t, 2) table.insert(t, 1, 0) table.move(t, 4, 5, 1) collectgarbage()
  for i = 1, 5 do io.write(weak[i] and "kept " or "freed ") end print(#t)
end
