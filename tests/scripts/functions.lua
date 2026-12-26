local function f(...) return select("#", ...), ... end
print(f())
print(f(nil, nil))
print((f(1, 2, 3)))
print(f(f(1, 2)))
local function g(a, b, ...) local c, d = ... return a, b, c, d end
print(g(1)) print(g(1, 2, 3, 4, 5))
local t = {f(1, 2, 3), f(4, 5)}
print(#t, t[1], t[2], t[3], t[4])
t = {f(1), (f(2, 3))}
print(#t)
local function fact(n) if n <= 1 then return 1 end return n * fact(n - 1) end
print(fact(20), fact(21), fact(25.0))
local function loop(n, acc) if n == 0 then return acc end return loop(n - 1, acc + n) end
print(loop(300000, 0))
local obj = {n = 5}
function obj.get(self) return self.n end
function obj:add(k, ...) self.n = self.n + k return self, ... end
print(obj:get(), obj:add(3):get(), obj.get({n = 1}), select(2, obj:add(1, "x", "y")))
print(select(-1, 1, 2, 3), select(2, "a", "b", "c"))
local function many(n) if n == 0 then return end return n, many(n - 1) end
print(many(10)) print(select("#", many(150)))
print(pcall(select, 0)) print(pcall(select, -5, 1))
local a, b, c = (function() return 1, 2 end)()
print(a, b, c)
a, b, c = 0, f(7)
print(a, b, c)
local s = "x"
print(#s, (("y")), type(f), f == f, type(nil), type(type))
function glob(x) return x end
print(glob(1), glob(), glob(1, 2))
local v = function(...) local t = {...} return #t, ... end
print(v(1, 2, 3))
print((function(...) return ... end)(1, nil, 3))
local function deep(n) if n == 0 then return 0 end return 1 + deep(n - 1) end
print(deep(100000))
do local function p(a, ...) a = a + 1 local x, y = ... return a, x, y, ... end print(p(1, 2, 3, 4)) end
