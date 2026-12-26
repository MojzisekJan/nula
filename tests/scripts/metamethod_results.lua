-- What instructions do with the results of metamethods, in all the ways in which these can end.
local function id(...) return ... end
local function two() return "first", "second" end
local function show(...)
  local t = table.pack(...)
  for i = 1, t.n do t[i] = type(t[i]) == "table" and "a table" or tostring(t[i]) end
  print(table.concat(t, " "))
end
local function object(meta) return setmetatable({}, meta) end

-- `..` with several operands, and metamethods that return nothing, nil, several values or the result of a call
local ends = {nothing = function() end, null = function() return nil end, two = two, last = function(a, b) return id("x", "y") end}
for _, name in ipairs {"nothing", "null", "two", "last"} do
  local f = ends[name]
  local v = object {__concat = f, __add = f, __index = f, __len = f, __unm = f, __call = f, __eq = f, __lt = f, __le = f}
  local w = object(getmetatable(v))
  print(name == "nothing" or name == "null", v + 1, v.a, #v, -v, v == w, v < w, v <= w, v ~= w, not (v < w))
  print(select("#", v()), v(), (v(1, 2)))
  print(v .. "a", "a" .. v, v .. w)
  print(pcall(function() return 1 .. v .. 2 .. "b" end))
end
local log = {}
local join = object {__concat = function(a, b)
  log[#log + 1] = (type(a) == "table" and "T" or a) .. "+" .. (type(b) == "table" and "T" or b)
  return "r"
end}
print("a" .. "b" .. join .. "c" .. "d", "a" .. join, join .. join .. join, 1 .. join .. 2.5)
print(table.concat(log, " "))

-- objects that are called: with missing and additional arguments, through several objects, in all positions
local inner = object {__call = function(self, a, b, ...) return a, b, select("#", ...) end}
local outer = object {__call = inner}
print(inner(), inner(1), inner(1, 2, 3, 4))
show(outer(), outer(1), (outer(1, 2, 3)))
print(select("#", object {__call = function() end}()), (object {__call = two}()))
local function tail(n) if n == 0 then return inner(7, 8, 9) end return tail(n - 1) end
print(tail(10))
show(pcall(inner, 5), pcall(outer, 5), pcall(object {__call = error}, 5))
print(pcall(function() local x = object {__call = 5}; return x() end))
for a, b in object {__call = function(self, s, i) i = (i or 0) + 1 if i < 4 then return i, i * i end end} do io.write(a, " ", b, " ") end
print()

-- they stop a coroutine, raise errors and call each other deeply
local y = object {__add = function(a, b) return coroutine.yield(b) end, __concat = function(a, b) return coroutine.yield(b) end,
  __call = function(self, x) return coroutine.yield(x) end, __lt = function(a, b) return coroutine.yield("lt") end}
local co = coroutine.wrap(function() local r = {y + 1, y .. "c", y(3), y < y, "q" .. y .. "z" .. "w"} return table.unpack(r) end)
print(co(), co(10), co(20), co(30), co(false), co("end"))
local deep
deep = object {__index = function(t, k) if k == 0 then return "bottom" end return t[k - 1] end,
  __call = function(self, n) if n == 0 then return "done" end return (self(n - 1)) end}
print(deep[150], deep(5000))
show(pcall(function() return object {__add = function() error({}) end} + 1 end))

-- with a hook, which is set or taken away in the metamethod itself
local count = 0
local function hook() count = count + 1 end
local h = object {__add = function(a, b) debug.sethook(hook, "crl") return b end, __concat = function(a, b) debug.sethook() return "off" end,
  __call = function(self, x) debug.sethook(hook, "r") return x end, __index = function(t, k) debug.sethook() return k end}
for i = 1, 3 do print(h + i, h .. i, h(i), h[i], h + 1 == 1, h.off) end
print(count > 0, debug.gethook())

-- variables that are closed when a metamethod ends
local c = object {__add = function(a, b) local x <close> = object {__close = function() io.write("closed ") end} return b * 2 end}
print(c + 4, c + 5)
