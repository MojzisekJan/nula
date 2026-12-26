local t = {}
local up
local function show(ok, m, ...) print(ok, type(m) == "table" and "a table" or m, ...) end
local function try(f, ...) show(pcall(f, ...)) end
try(function() return nothing.x end) try(function() local a; return a.b end) try(function() return t.x.y end)
try(function() return up.x end) try(function() up.x = 1 end) try(function() t.x.y = 1 end) try(function() nothing.x = 1 end)
try(function() nothing() end) try(function() t.f() end) try(function() t:m() end) try(function() local g = 5; g() end) try(function() up() end)
try(function() return 1 + nil end) try(function() return t + 1 end) try(function() return 1 + t.x end) try(function() return nothing * 2 end)
try(function() local s = "a"; return s + 1 end) try(function() return "a" + 1 end) try(function() return 1 - "b" end) try(function() return -{} end) try(function() return -"x" end)
try(function() return 1 // 0 end) try(function() local z = 0; return 1 % z end) try(function() return 1 // "0" end)
try(function() return 1.5 | 1 end) try(function() return "a" | 1 end) try(function() return {} & 1 end) try(function() local f = 2.5; return 1 << f end) try(function() return ~1.5 end) try(function() return ~t end) try(function() return "1.5" | 1 end)
try(function() return 1 < "2" end) try(function() return {} < {} end) try(function() return {} <= 1 end) try(function() return nil > 1 end) try(function() return 5 > t end) try(function() return t > 5 end) try(function() return print < print end)
try(function() return "a" .. nil end) try(function() return t .. "x" end) try(function() return 1 .. t.x .. 2 end) try(function() return up .. "x" end)
try(function() return #5 end) try(function() return #up end) try(function() return t.a.b.c end) try(function() return t[1][2] end) try(function() local k = "q"; return t[k].z end) try(function() local k = "q"; return t[k][k] end)
try(error) try(error, nil) try(error, "msg") try(error, "msg", 0) try(error, {}) try(error, 42) try(function() error("here") end) try(function() error("level 2", 2) end) try(function() error("no pos", 0) end) try(function() error() end) try(function() error(setx) end)
try(assert, false) try(assert, nil, "why") try(assert) try(function() assert(false, {}) end) print(assert(1, 2, 3)) try(assert, false, nil)
try(ipairs) try(function() for k in pairs(nil) do end end) try(function() for k in pairs(5) do end end) try(pairs) try(next, 1) try(type) try(rawget, 1) try(rawlen, 5) try(function() for i, v in ipairs(nil) do end end) try(function() for i in 5 do end end) try(function() for i in nothing do end end)
try(pcall) print(pcall(pcall, error, "in")) print(pcall(pcall)) print(select("#", pcall(error)))
print(xpcall(function() error("x") end, function(m) return "handled: " .. m end)) print(xpcall(function(...) return ... end, print, 1, 2)) print(xpcall(error, function(m) return m, 2 end, "arg"))
local function so(n) return 1 + so(n + 1) end local ok, m = pcall(so, 1) print(ok, #m > 0)
local function nest(n) if n == 0 then error("deep") end local ok, e = pcall(nest, n - 1) error(e, 0) end try(nest, 50)
print(pcall(load, 5)) print(pcall(function() local a <close> = 5 end)) print(pcall(function() return
 nothing
 .x end))
print(pcall(function() local a = 1
  local b = a
    + nil end))
try(function() t[1].x = 5 end) try(function() _ENV.nope.x = 5 end) try(function() return t.x:y() end)
