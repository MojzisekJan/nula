local function counter() local n = 0 return function() n = n + 1 return n end, function() return n end end
local inc, get = counter()
inc() inc()
local inc2 = counter()
print(get(), inc2(), inc(), get())
local fs = {}
for i = 1, 3 do fs[i] = function() i = i + 10 return i end end
print(fs[1](), fs[1](), fs[2](), fs[3]())
for k, v in pairs({10, 20}) do fs[k] = function() v = v + 1 return k, v end end
print(fs[1]()) print(fs[1]()) print(fs[2]())
local n = 0
while n < 3 do n = n + 1 local m = n fs[n] = function() m = m * 2 return m, n end end
print(fs[1]()) print(fs[2]()) print(fs[3]()) print(fs[3]())
local k = 0
repeat local r = k; k = k + 1; fs[k] = function() return r end until r >= 2
print(fs[1](), fs[2](), fs[3]())
local function rec(n) local function inner(m) if m == 0 then return n end return inner(m - 1) end return inner(n) end
print(rec(5))
local a = 1
local function set(v) a = v end
local function nested() return function() return function() a = a + 1 return a end end end
set(5) print(a, nested()()(), a)
local x, y = 1, 2
local function swap() x, y = y, x end
swap() print(x, y)
do
  local i = 1
  local t = {}
  ::again::
  local z = i
  t[i] = function() z = z + 1 return z end
  i = i + 1
  if i <= 3 then goto again end
  print(t[1](), t[1](), t[2](), t[3]())
end
local function params(p, ...) local q = function() p = p + 1 return p end q() return p, q() end
print(params(1, 2))
local even, odd
function even(n) if n == 0 then return true end return odd(n - 1) end
function odd(n) if n == 0 then return false end return even(n - 1) end
print(even(10), odd(7), even(7))
