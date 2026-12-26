-- how deep functions can call each other, which depends on the registers that the expressions need
local function depth(f)
  local n = 0
  pcall(f, function() n = n + 1 end)
  return n // 1000          -- the original has some places more in use
end
print(depth(function(count) local function f() count(); return 1 + f() end; return f() end))
print(depth(function(count) local function f() count(); f() end; return f() end))
print(depth(function(count) local function f() count(); local x = f() return x end; return f() end))
print(depth(function(count) local function f(n) count(); return f(n - 1) + f(n - 2) end; return f(1) end))
print(depth(function(count) local function f(n) count(); return {f(n)} end; return f(1) end))
print(depth(function(count) local function f(n) count(); return n .. f(n) end; return f(1) end))
print(depth(function(count) local function f(n) count(); return n and f(n) == 1 end; return f(1) end))
print(depth(function(count) local function f(n) count(); if f(n) < 3 then return end end; return f(1) end))
print(depth(function(count) local t = {} function t:f() count(); return 1 + self:f(1, 2) end; return t:f() end))
