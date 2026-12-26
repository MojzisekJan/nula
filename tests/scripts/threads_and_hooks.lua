-- Limits of coroutines, closing them in all states, hooks together with other features, and errors while something else runs.
local function show(...)
  local list = table.pack(...)
  for i = 1, list.n do list[i] = tostring(list[i]):gsub("0x%x+", "ADDRESS") end
  print(table.concat(list, "\t"))
end
local co = coroutine.create(function(...) return select("#", ...) end)
show(coroutine.resume(co, table.unpack({}, 1, 900000)))
co = coroutine.create(function() return table.unpack({}, 1, 600000) end)
show(pcall(function() return select("#", coroutine.resume(co, table.unpack({}, 1, 600000))) end))
co = coroutine.create(function() coroutine.yield(table.unpack({}, 1, 600000)) return 1 end)
show(pcall(function(...) local n = select("#", ...) return n, select("#", coroutine.resume(co)) end, table.unpack({}, 1, 600000)))
show(coroutine.status(co))
co = coroutine.create(function() end)
show(pcall(function(...) return coroutine.resume(co, ...) end, table.unpack({}, 1, 999000)))

-- close: before the start, suspended, with an error inside, from inside, dead
local function closing(name, e) return setmetatable({}, {__close = function(_, old) show("close", name, old) if e then error(e, 0) end end}) end
co = coroutine.create(print) show(coroutine.close(co), coroutine.status(co)) show(coroutine.close(co)) show(coroutine.resume(co))
co = coroutine.create(function() local a <close> = closing("a", "from a") local b <close> = closing("b") local c <close> = closing("c", "from c") coroutine.yield(1) end)
show(coroutine.resume(co)) show(coroutine.close(co)) show(coroutine.close(co))
co = coroutine.create(function() local a <close> = closing("a") error({}) end) show(coroutine.resume(co)) show(coroutine.close(co)) show(coroutine.close(co))
co = coroutine.wrap(function() local a <close> = closing("a", "from a") error("first") end) show(pcall(co)) show(pcall(co))
co = coroutine.wrap(function() show(pcall(coroutine.close, coroutine.running())) show(coroutine.isyieldable(), coroutine.running()) return coroutine.wrap(function() return coroutine.status(co2) end) end)
show(pcall(co))
co = coroutine.create(function() for i in coroutine.wrap(function() for i = 1, 3 do coroutine.yield(i) end end) do coroutine.yield(i * 2) end return "end" end)
for i = 1, 5 do show(coroutine.resume(co)) end
show(coroutine.isyieldable(), coroutine.isyieldable(co), select(2, coroutine.running()))
show(pcall(coroutine.yield, 1))
local outer outer = coroutine.create(function() local inner = coroutine.create(function() show(coroutine.status(outer), coroutine.resume(outer)) show(pcall(coroutine.close, outer)) end) return coroutine.resume(inner) end)
show(coroutine.resume(outer))

-- yields through everything that calls Lua code
local meta = {} for _, e in ipairs {"add", "concat", "eq", "lt", "le", "index", "newindex", "len", "unm", "bnot", "band", "call", "idiv"} do meta["__" .. e] = function(...) return coroutine.yield(e) end end
co = coroutine.wrap(function()
  local a, b = setmetatable({}, meta), setmetatable({}, meta)
  show(a + b, 1 + a, a + 1, a .. b, "x" .. a .. "y", a == b, a ~= b, a < b, a <= b, a > b, 1 < a, a >= 2, a.x, a[1], #a, -a, ~a, a & 1, a(5), a // 2)
  a.x = 1 a[1] = 2 a[b] = 3 if a < b then show("less") else show("not less") end while a == b do show("equal") break end
  show(not (a < b), a < b and 1 or 2)
  for x in pairs(setmetatable({}, {__pairs = function() coroutine.yield("pairs") return next, {k = 1} end})) do show(x) end
  show(pcall(pcall, error, coroutine.yield("in pcall"))) show(xpcall(function() coroutine.yield("in xpcall") error("x", 0) end, function(m) return m .. " handled" end))
  do local c <close> = setmetatable({}, {__close = function() coroutine.yield("in close") show("closed") end}) end
  local function many() local c <close> = setmetatable({}, {__close = function() coroutine.yield("closing the return") end}) return 1, 2, 3 end show(many())
  show(pcall(function() local c <close> = setmetatable({}, {__close = function() coroutine.yield("closing the error") end}) error("e", 0) end))
  show(pcall(table.sort, {3, 2, 1}, function(x, y) coroutine.yield() end)) show(pcall(string.gsub, "x", "x", coroutine.yield)) show(select(2, load(coroutine.yield)))
  return "end"
end)
local reply = nil
repeat local event = co(reply) io.write(tostring(event), " ") reply = not reply and 7 or nil until event == "end"
print()

-- hooks
local events = {}
local function hook(event, line) events[#events + 1] = event .. (line and ":" .. line or "") end
local function traced(mask, count, f, ...) events = {} debug.sethook(hook, mask, count) local list = table.pack(pcall(f, ...)) debug.sethook() show(mask, count, table.concat(events, " ")) show(table.unpack(list, 1, list.n)) end
local function tail(n) if n == 0 then return "done" end return tail(n - 1) end
traced("cr", 0, tail, 2) traced("crl", 0, tail, 1) traced("", 3, tail, 5) traced("l", 0, function() for i = 1, 2 do
  local x = i end
  local t = setmetatable({}, {__pairs = function(t) return next, t end}) for k in pairs(t) do end
  return pcall(error, "x") end)
traced("cr", 0, dofile, "/does/not/exist") traced("cr", 0, pcall, error) traced("cr", 0, pairs, setmetatable({}, {__pairs = function() return 1, 2, 3, 4 end}))
traced("cr", 0, function(...) local t = {...} return table.unpack(t) end, 1, 2) traced("cr", 0, coroutine.wrap(function() coroutine.yield(1) end)) traced("l", 0, load(string.dump(function() local a = 1 while a < 3 do a = a + 1 end return a end, true)))
traced("cr", 0, string.gsub, "ab", ".", function(c) return c:upper() end) traced("cr", 0, function() local c <close> = setmetatable({}, {__close = function() end}) end)
show(debug.gethook()) debug.sethook(print, "c", 5) show(select(2, debug.gethook())) debug.sethook(print, "") show(debug.gethook())
co = coroutine.create(function() local a = 1 coroutine.yield() local b = 2 return b end)
debug.sethook(co, hook, "l") events = {} coroutine.resume(co) coroutine.resume(co) show(debug.gethook(co) == hook, #events, debug.gethook())
show(pcall(function() debug.sethook(function() debug.sethook() error("in the hook", 0) end, "l")
  local x = 1 end))
debug.sethook(function(e) local info = debug.getinfo(2, "nSltfr") events[#events + 1] = tostring(info.name) .. info.ftransfer .. info.ntransfer .. tostring(info.istailcall) end, "cr") events = {}
math.max(1, 2) tail(1) debug.sethook() show(table.concat(events, " "))

-- levels, places and names
co = coroutine.create(function(a, ...) local b = 2 do local c = 3 end for i = 1, 1 do coroutine.yield(a) end end) coroutine.resume(co, 1, "x", "y")
for i = -3, 7 do show(i, debug.getlocal(co, 1, i)) end show(debug.setlocal(co, 1, 1, "new"), debug.setlocal(co, 1, -1, "new"), debug.setlocal(co, 1, 99, 1), debug.getlocal(co, 1, 1)) show(debug.getlocal(co, 1, -1))
show(pcall(debug.getlocal, co, 5, 1)) show(pcall(debug.setlocal, co, 5, 1, 1)) show(debug.getinfo(co, 5), debug.getinfo(co, 1, "l").currentline) show(pcall(debug.getinfo, 1, "?")) show(pcall(debug.getinfo, 1, ">")) show(pcall(debug.getinfo, "x"))
show(debug.traceback(co)) show(debug.traceback(co, nil, 1)) show(debug.traceback(co, "message", 0)) show(debug.traceback({}) ~= nil, debug.traceback(12)) show(debug.traceback("deep", 100))
local function deep(n) if n == 0 then return debug.traceback("many levels") end local r = deep(n - 1) return r end print(deep(40))
local info = debug.getinfo(print) show(info.what, info.short_src, info.source, info.currentline, info.linedefined, info.nups, info.nparams, info.isvararg, info.func == print, info.activelines)
info = debug.getinfo(deep, "SLnru") local lines = {} for l in pairs(info.activelines) do lines[#lines + 1] = l - info.linedefined end table.sort(lines) show(info.what, info.name, info.namewhat, table.concat(lines, " "), info.ftransfer)

-- names in errors of metamethods, for finalizers and for calls of other values
local bad = setmetatable({}, {__index = function(t, k) error("index " .. tostring(k), 2) end, __newindex = function() error("newindex", 2) end, __unm = function() error("unm", 2) end, __bnot = function() error("bnot", 2) end,
  __le = function() error("le", 2) end, __lt = function() error("lt", 2) end, __len = function() error("len", 2) end, __concat = function() error(debug.traceback("concat"), 2) end, __close = function() error(debug.traceback("close"), 0) end, __add = function() error(debug.traceback("add"), 0) end})
for _, f in ipairs {function() return bad.x end, function() bad.x = 1 end, function() return -bad end, function() return ~bad end, function() return bad <= 1 end, function() return bad < 1 end, function() return 1 >= bad end, function() return #bad end, function() return bad .. 1 end, function() return bad + 1 end, function() local x <close> = bad end,
    function() bad.x.y() end, function() local t = {} t.a.b.c = 1 end, function() local t = {} t[1][2] = 3 end, function() local t = {} t:nothing() end, function() undefined.x = 1 end, function() undefined() end, function() (1)() end, function() ("x")() end, function() local _ENV = {} x.y = 1 end, function() return bad[nil] end, function() ({})[nil] = 1 end,
    function() for i = 1, 10, 0 do end end, function() for i = "a", 2 do end end, function() for i = 1, {} do end end, function() for i = 1, 2, "x" do end end, function() for i = 1.5, "x" do end end, function() for x in 5 do end end, function() local a <close> = 5 end, function() return 1 < "2" end, function() return {} < {} end, function() return nil .. "x" end, function() return 2^53 | 1.5 end, function() return "a" | 1 end, function() return 1 // 0 end, function() return 1 % 0 end} do
  show(pcall(f))
end
debug.setmetatable(nil, {__call = function(_, a) return "called nil", a end}) show(undefined(3)) debug.setmetatable(nil, nil) debug.setmetatable(print, {__index = function(f, k) return k end}) show(print.x, deep.y) debug.setmetatable(print, nil) debug.setmetatable(true, {__len = function(b) return b and 1 or 0 end}) show(#true, #false) debug.setmetatable(true, nil)
debug.setmetatable(co, {__len = function() return "thread" end}) show(#co, #coroutine.create(print)) debug.setmetatable(co, nil)

-- a chain of coroutines, each resumes the one before: the last level holds a running one but not a new one
do
  local function first() return coroutine.create(function() local i = 1 while true do coroutine.yield(i) i = i + 1 end end) end
  local function after(co)
    return coroutine.create(function()
      while true do
        local ok, i = coroutine.resume(co)
        coroutine.yield(ok and i or "failed")
      end
    end)
  end
  local co, n = first(), 1
  coroutine.resume(co)
  repeat co, n = after(co), n + 1 until select(2, coroutine.resume(co)) == "failed"
  print(n)
end
