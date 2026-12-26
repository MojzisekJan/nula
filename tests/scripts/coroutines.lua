-- coroutines: values, states, and yields in all places where the interpreter calls a function
local function show(...) print(select("#", ...), ...) end
local co = coroutine.create(function(a, b)
  show("start", a, b)
  show("resumed", coroutine.yield(a + b, "x"))
  local t = {coroutine.yield()}
  show("table", #t, t[1])
  return "end", nil, 3
end)
print(coroutine.status(co))
show(coroutine.resume(co, 1, 2))
print(coroutine.status(co))
show(coroutine.resume(co, nil, "b"))
show(coroutine.resume(co, 7, 8, 9))
print(coroutine.status(co))
show(coroutine.resume(co))
-- running, isyieldable, status
print(coroutine.isyieldable(), select(2, coroutine.running()))
local outer
outer = coroutine.wrap(function()
  local me, isMain = coroutine.running()
  print(isMain, coroutine.isyieldable(), coroutine.status(me))
  coroutine.wrap(function() print(coroutine.status(me)); show(coroutine.resume(me)) end)()
  show(coroutine.resume(me))
end)
outer()
-- wrap
local gen = coroutine.wrap(function() for i = 1, 3 do coroutine.yield(i) end end)
print(gen(), gen(), gen()); show(gen()); print(pcall(gen))
for w in coroutine.wrap(function() for i = 1, 3 do coroutine.yield(i * i) end end) do print(w) end
print(pcall(coroutine.wrap(function() error("text") end)))
print(pcall(coroutine.wrap(function() error({}) end)) == false)
print(select(2, pcall(coroutine.wrap(function() error(12, 0) end))))
-- pcall and error handlers
local p = coroutine.wrap(function()
  print("pcall", pcall(function(x) local y = coroutine.yield(x); error("after " .. y, 0) end, 5))
  print("xpcall", xpcall(function() coroutine.yield("in xpcall"); error("E", 0) end, function(m) return m .. "!" end))
  print("nested", pcall(pcall, pcall, function() return coroutine.yield("deep") end))
  return "done"
end)
print(p()); print(p("value")); print(p()); print(p(1, 2))
-- metamethods
local mt = {}
for _, n in ipairs{"add", "sub", "mul", "div", "mod", "pow", "unm", "idiv", "band", "bor", "bxor", "shl", "shr", "bnot", "len", "concat", "index"} do
  mt["__" .. n] = function(a, b) return coroutine.yield(n) end
end
mt.__eq = function() return coroutine.yield("eq") end
mt.__lt = function() return coroutine.yield("lt") end
mt.__le = function() return coroutine.yield("le") end
mt.__newindex = function(t, k, v) rawset(t, k, coroutine.yield("newindex")) end
mt.__call = function(self, ...) return coroutine.yield("call", ...) end
mt.__close = function() coroutine.yield("close") end
local function new() return setmetatable({}, mt) end
local function run(f)
  local c = coroutine.create(f)
  local r = {coroutine.resume(c)}
  local n = 0
  while coroutine.status(c) ~= "dead" do
    n = n + 1
    print("  yield", r[2], r[3])
    r = {coroutine.resume(c, n * 10)}
  end
  print(table.unpack(r))
end
local a, b = new(), new()
run(function() return a + 1, 1 - a, a * b, a / 2, a % 2, 2 ^ a, -a, a // 1 end)
run(function() return a & 1, a | 1, a ~ 1, a << 1, 1 >> a, ~a, #a end)
run(function() return a .. "x", "x" .. "y" .. a .. "z" .. 1 end)
run(function() return a.field, a[1], a[a] end)
run(function() local t = new(); t.x = 1; t[1] = 2; return rawget(t, "x"), rawget(t, 1) end)
run(function() return a == b, a ~= b, a < b, a > b, a <= b, not (a >= b) end)
run(function() if a == b then return "yes" end return "no" end)
run(function() while a < b do return "loop" end end)
run(function() return a(1), (a(2)) end)
run(function() return a:method(3) end)
run(function() local x <close> = new(); return 1, 2, 3 end)
run(function() do local x <close> = new(); local y <close> = new() end return "after" end)
run(function() return pcall(function() local x <close> = new(); error("with close", 0) end) end)
run(function() for i = 1, 3 do local x <close> = new(); if i == 2 then break end end return "out" end)
-- iterators
run(function()
  local s = 0
  for i, v in (function() return function(_, i) i = i + 1; if i <= 3 then return i, coroutine.yield(i) end end, nil, 0 end)() do s = s + v end
  return s
end)
run(function() local r = 0; for k, v in pairs(setmetatable({}, {__pairs = function() coroutine.yield("pairs"); return next, {1, 2}, nil end})) do r = r + v end return r end)
run(function() local t = setmetatable({}, {__index = function(_, i) if i < 3 then return coroutine.yield(i) end end}); local ok, e = pcall(function() for i, v in ipairs(t) do end end); return ok, e end)
-- places where it is not possible
print(pcall(coroutine.yield, 1))
run(function() return pcall(table.sort, {3, 2, 1}, function(a, b) coroutine.yield() end) end)
run(function() return pcall(string.gsub, "abc", "%w", coroutine.yield) end)
run(coroutine.yield)
run(function(...) return coroutine.yield(1, 2, 3) end)
-- tail calls and varargs
run(function() local function f(n) if n == 0 then return coroutine.yield("tail") end return f(n - 1) end return f(100) end)
-- close
local function closer(name, err) return setmetatable({}, {__close = function(_, e) print("closing " .. name, e); if err then error(err, 0) end end}) end
local c = coroutine.create(function() local x <close> = closer("x"); local y <close> = closer("y"); coroutine.yield() end)
print(coroutine.close(coroutine.create(print)))
coroutine.resume(c); show(coroutine.close(c)); print(coroutine.status(c)); show(coroutine.close(c)); show(coroutine.resume(c))
c = coroutine.create(function() local x <close> = closer("x", "ex"); local y <close> = closer("y", "ey"); coroutine.yield() end)
coroutine.resume(c); show(coroutine.close(c)); show(coroutine.close(c))
c = coroutine.create(function() local x <close> = closer("x"); error("failed", 0) end)
show(coroutine.resume(c)); print(coroutine.status(c)); show(coroutine.close(c)); show(coroutine.close(c))
print(pcall(coroutine.wrap(function() local x <close> = closer("w", "other"); error("failed", 0) end)))
print(pcall(coroutine.close, coroutine.running()))
-- wrong calls
for _, f in ipairs{"create", "wrap", "resume", "status", "close", "isyieldable"} do print(f, pcall(coroutine[f], 1)) end
print(pcall(coroutine.create), pcall(coroutine.resume))
-- depth
local function nest(n) if n == 0 then return "bottom" end return coroutine.wrap(nest)(n - 1) end
print(nest(100))
local function endless() return coroutine.wrap(endless)() end
print(select(2, pcall(endless)):match("C stack overflow"))
local deep = coroutine.wrap(function() local function f(n) if n == 0 then coroutine.yield("deep") return 0 end return 1 + f(n - 1) end return f(10000) end)
print(deep(), deep())
-- many of them
local all = {}
for i = 1, 1000 do all[i] = coroutine.wrap(function(x) while true do x = x + coroutine.yield(x) end end) end
local sum = 0
for i = 1, 1000 do all[i](i) end
for i = 1, 1000 do sum = sum + all[i](1) end
print(sum)
