-- getinfo, locals, upvalues, traceback
local function info(f, what)
  local i, r = debug.getinfo(f, what), {}
  for k, v in pairs(i) do
    if type(v) ~= "function" and type(v) ~= "table" then r[#r + 1] = k .. "=" .. tostring(v) end
  end
  table.sort(r)
  return table.concat(r, " ")
end

local up1, up2 = 1, 2
local function sample(a, b, ...)
  local c = a + up1
  local d = up2
  return c
end
print(info(sample))
print(info(sample, "u"))
print(info(print))
print(info(1, "Sl"))
local lines = {}
for k in pairs(debug.getinfo(sample, "L").activelines) do lines[#lines + 1] = k end
table.sort(lines)
print(table.concat(lines, " "))
print(debug.getinfo(sample, "f").func == sample, debug.getinfo(100) == nil)
print(pcall(debug.getinfo, 1, "?"))
print(pcall(debug.getinfo, "x"))

-- names of functions
local function name() local i = debug.getinfo(2, "n"); return i.name, i.namewhat end
local function here() return (name()) end
function globalfn() local a, b = name(); return a, b end
local t = {}
function t.field() local a, b = name(); return a, b end
function t:method() local a, b = name(); return a, b end
print(globalfn())
print(t.field())
print(t:method())
local mt = setmetatable({}, {__index = function() local a, b = name(); return a .. b end,
  __add = function() local a, b = name(); return a .. b end, __lt = function() print(name()) return true end,
  __concat = function() local a, b = name(); return a .. b end, __len = function() local a, b = name(); return a .. b end})
print(mt.x, mt + 1, mt < mt, mt .. "x", #mt)
for i in function(_, s) if not s then print(name()); return 1 end end do end

-- locals
do
  local x, y = 10, "y"
  print((debug.getlocal(1, 1)))
  local i, names = 1, {}
  while true do
    local n = debug.getlocal(1, i)
    if not n then break end
    names[#names + 1] = n
    i = i + 1
  end
  print(names[#names], #names > 10)
  local function set() print(debug.setlocal(2, i - 2, "changed")) end
end
local function var(...) print(debug.getlocal(1, -1)) print(debug.getlocal(1, -2)) print(debug.getlocal(1, -3))
  debug.setlocal(1, -1, "new") print(...) end
var("a", "b")
print(debug.getlocal(sample, 1), debug.getlocal(sample, 2), debug.getlocal(sample, 3))
print(pcall(debug.getlocal, 100, 1))
local function change(v) local n = debug.setlocal(2, 1, v) return n end
local function target(p) change("other") return p end
print(target("mine"))

-- upvalues
print(debug.getupvalue(sample, 1))
print(debug.getupvalue(sample, 2))
print(debug.getupvalue(sample, 3))
print(debug.setupvalue(sample, 1, 50), sample(1), up1)
local function f1() return up1 end
local function f2() return up2 end
print(debug.upvalueid(f1, 1) == debug.upvalueid(sample, 1), debug.upvalueid(f1, 1) == debug.upvalueid(f2, 1))
debug.upvaluejoin(f1, 1, f2, 1)
print(f1(), pcall(debug.upvaluejoin, f1, 3, f2, 1))
print(debug.upvalueid(f1, 5))

-- metatables of all types
debug.setmetatable(10, {__index = function(a, k) return k .. a end})
print((5).x, (2.5).y)
debug.setmetatable(10, nil)
print(pcall(function() return (5).x end))
debug.setmetatable(nil, {__call = function(_, a) return "called", a end})
local nothing
print(nothing(3))
debug.setmetatable(nil, nil)
print(debug.getmetatable("").__index == string, debug.getmetatable(print) == nil)
print(debug.getuservalue(io.stdout, 1), debug.getuservalue(1))

-- traceback
print(debug.traceback("message"))
print(debug.traceback("message", 2))
print(debug.traceback(nil), debug.traceback(12), debug.traceback(t) == t)
local co = coroutine.create(function(a) local z = a; coroutine.yield(z) error("oops") end)
coroutine.resume(co, 1)
print(debug.traceback(co))
print(debug.traceback(co, "msg", 1))
print(debug.getlocal(co, 1, 1))
print(debug.getinfo(co, 1, "l").currentline)
print(coroutine.resume(co))
print(debug.traceback(co))
local function deep(n) if n == 0 then return debug.traceback() end return (deep(n - 1)) end
print(deep(30))
print(xpcall(function() local x = nil; x() end, debug.traceback))
