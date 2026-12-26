-- every metamethod, called for the left and the right operand
local log = {}
local function mark(name)
  return function(a, b)
    log[#log + 1] = name .. ":" .. type(a) .. ":" .. type(b)
    return name
  end
end
local names = {"add", "sub", "mul", "div", "mod", "pow", "unm", "idiv", "band", "bor", "bxor", "shl", "shr", "bnot",
  "concat", "len"}
local mt = {}
for _, n in ipairs(names) do mt["__" .. n] = mark(n) end
local a = setmetatable({}, mt)
print(a + 1, 1 + a, a - 1, 1 - a, a * 2, 2 * a, a / 2, 2 / a, a % 2, 2 % a, a ^ 2, 2 ^ a, a // 2, 2 // a)
print(a & 1, 1 & a, a | 1, 1 | a, a ~ 1, 1 ~ a, a << 1, 1 << a, a >> 1, 1 >> a, -a, ~a, #a)
print(a .. "x", "x" .. a, 1 .. a, a .. a, "x" .. "y" .. a .. "z" .. 1, a + "x", "x" + a, 1.5 + a, a & 1.5, {} + a)
print(#log, log[1], log[2], log[#log])
for i = 1, #log do print(i, log[i]) end

-- comparisons
local V = {}
V.__eq = function(x, y) return x.v == y.v end
V.__lt = function(x, y) return (type(x) == "table" and x.v or x) < (type(y) == "table" and y.v or y) end
V.__le = function(x, y) return (type(x) == "table" and x.v or x) <= (type(y) == "table" and y.v or y) end
local function v(n) return setmetatable({v = n}, V) end
local p, q, r = v(1), v(2), v(1)
print(p == q, p == r, p ~= q, p ~= r, p == 1, 1 == p, p ~= nil, rawequal(p, r))
print(p < q, p > q, p <= q, p >= q, p <= r, not (p < q), not (p <= q))
print(p < 5, p > 5, 5 < p, 5 <= q, q <= 2, q >= 2, q < 2.5, 0 < p)
if p == r then print "equal" else print "different" end
if p ~= r then print "different" else print "equal" end
while p > q do print "never" break end
print(p < q and "yes" or "no", (p == r) and 1 or 2, p == r == true)
local C = {__lt = function() return nil end, __le = function() return 0 end, __eq = function() return "x" end}
local c, d = setmetatable({}, C), setmetatable({}, C)
print(c < d, c <= d, c == d, c ~= d, c > d, c >= d)
print(pcall(function() return c < {} , {} < c, 1 <= c end))

-- index and newindex
local base = {x = 1, y = 2}
local mid = setmetatable({y = 3}, {__index = base})
local top = setmetatable({}, {__index = mid})
print(top.x, top.y, top.z, top[1], rawget(top, "x"))
local f = setmetatable({}, {__index = function(t, k) return type(k) == "number" and k * 2 or k .. "!" end})
print(f.a, f[10], f[1.5], f["b" .. "c"], (function() local k = "dyn" return f[k] end)())
local store = {}
local w = setmetatable({}, {__newindex = store})
w.a = 1; w[1] = 2; w[2.5] = 3; w["k" .. 1] = 4
print(rawget(w, "a"), store.a, store[1], store[2.5], store.k1)
local seen = {}
local n = setmetatable({old = 1}, {__newindex = function(t, k, val) seen[#seen + 1] = tostring(k) .. "=" .. tostring(val); rawset(t, k, val) end})
n.old = 2; n.new = 3; n.new = 4; n[1] = 5; n[1] = 6; n.gone = nil
for i = 1, #seen do print(seen[i]) end
n.old = nil; n.old = 7
print(#seen, seen[#seen], n.old)
-- a chain of both
local deep = {}
local first = deep
for i = 1, 100 do first = setmetatable({}, {__index = first, __newindex = first}) end
first.v = "at the end"
print(deep.v, first.v, rawget(first, "v"))
local loop = {}
setmetatable(loop, {__index = loop, __newindex = loop})
print(pcall(function() return loop.x end))
print(pcall(function() loop.x = 1 end))
-- methods
local Animal = {}; Animal.__index = Animal
function Animal.new(name) return setmetatable({name = name}, Animal) end
function Animal:speak(s) return self.name .. " " .. s end
local Dog = setmetatable({}, {__index = Animal}); Dog.__index = Dog
function Dog:bark() return self:speak("barks") end
local dog = setmetatable({name = "Rex"}, Dog)
print(dog:bark(), dog:speak("runs"), pcall(function() return dog:fly() end))
print(setmetatable({}, {__index = function(t, k) return function(self, ...) return k, self == t, ... end end}):any(1, 2))

-- call
local callable = setmetatable({}, {__call = function(self, ...) return select("#", ...), ... end})
print(callable(), callable(1), (callable(1, 2, nil)))
print(pcall(callable, 1, 2))
local nested = setmetatable({}, {__call = callable})
print(nested(7), select("#", nested()))
local function tail(...) return callable(...) end
print(tail(4, 5, 6))
for i, j in setmetatable({}, {__call = function(self, s, i) if i < 3 then return i + 1, self ~= nil end end}), nil, 0 do print(i, j) end
print(pcall(function() local t = setmetatable({}, {__call = 1}); t() end))

-- length and text
print(#setmetatable({1, 2}, {__len = function(t) return "len" end}), rawlen(setmetatable({1, 2}, {__len = error})))
print(#setmetatable({1, 2, 3}, {}))
print(tostring(setmetatable({}, {__tostring = function() return "text" end})))
print(pcall(tostring, setmetatable({}, {__tostring = function() return {} end})))
print(setmetatable({}, {__tostring = function() return 12 end}))

-- protection
local prot = setmetatable({}, {__metatable = "locked"})
print(getmetatable(prot), pcall(setmetatable, prot, {}))
print(getmetatable({}), getmetatable(1), getmetatable(print))
print(pcall(setmetatable, {}), pcall(setmetatable, 1, {}), pcall(setmetatable, {}, 1))
local t = setmetatable({}, {}); print(getmetatable(setmetatable(t, nil)))
print(pcall(getmetatable))

-- pairs and ipairs
local pp = setmetatable({}, {__pairs = function(t) return function(_, k) if not k then return 1, "one" end end, t, nil, "extra" end})
for k, val in pairs(pp) do print(k, val) end
print(select("#", pairs(pp)))
for i, x in ipairs(setmetatable({1, 2}, {__index = function(_, i) if i < 5 then return i * 10 end end})) do print(i, x) end
print(pcall(pairs, setmetatable({}, {__pairs = 1})))

-- concat with many operands
local K = {}
K.__concat = function(x, y)
  return setmetatable({s = "(" .. (type(x) == "table" and x.s or x) .. "," .. (type(y) == "table" and y.s or y) .. ")"}, K)
end
local k = setmetatable({s = "k"}, K)
print(("a" .. "b" .. k .. "c" .. "d" .. k .. 1 .. 2).s, (k .. k .. k).s, ("a" .. k).s)

-- errors inside
print(pcall(function() return a + nil end))
print(pcall(function() return {} + 1 end))
print(pcall(function() return setmetatable({}, {__name = "Point"}) + 1 end))
print(pcall(function() return setmetatable({}, {__name = "Point"}) < 1 end))
print(pcall(function() return setmetatable({}, {__add = function() error("inside", 2) end}) + 1 end))
print(type(select(2, pcall(function() return setmetatable({}, {__add = function() error({}) end}) + 1 end))))
print(pcall(function() return setmetatable({}, {__add = 5}) + 1 end))
print(pcall(function() return setmetatable({}, {__index = 5}).x end))
print(pcall(function() setmetatable({}, {__newindex = 5}).x = 1 end))
print(pcall(function() return #setmetatable({}, {__len = {}}) end))
print(pcall(function() return setmetatable({}, {__eq = 5}) == {} end))
print(pcall(function() return "a" .. setmetatable({}, {__concat = 5}) end))

-- __lt in place of a missing __le
do
  local mt = {__lt = function(a, b) if a.co then coroutine.yield("in __lt") end return a.v < b.v end}
  local a, b = setmetatable({v = 1}, mt), setmetatable({v = 2}, mt)
  print(a <= b, b <= a, a <= a, a >= b, not (a <= b))
  b.co = true
  local co = coroutine.wrap(function() return a <= b end)
  print(co(), co())
  print(pcall(function() return a <= 1 end))
end
