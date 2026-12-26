-- debug.sethook with lines, calls, returns and counts
local log
local function hook(event, line)
  local i = debug.getinfo(2, "nSl")
  log[#log + 1] = event .. ":" .. tostring(line or i.currentline)
end
local function show(mask, f, count)
  log = {}
  debug.sethook(hook, mask, count)
  f()
  debug.sethook()
  print(mask, table.concat(log, " "))
end
local function work(n)
  local s = 0
  for i = 1, n do
    s = s + i
    if s > 2 then
      s = s - 1
    end
  end
  while s > 0 do s = s - 1 end
  repeat s = s + 1 until s == 2
  return s
end
local function calls()
  local a = math.abs(-1)
  local t = setmetatable({}, {__index = function(_, k) return k end})
  local b = t.x
  pcall(error, "x")
  return work(1)
end
for _, mask in ipairs {"l", "c", "r", "cr", "crl"} do
  show(mask, function() work(3) end)
  show(mask, calls)
end
local n = 0
debug.sethook(function() n = n + 1 end, "", 100)
for i = 1, 10000 do end
debug.sethook()
print(n >= 90, debug.gethook())
debug.sethook(hook, "cl", 5)
local h, mask, count = debug.gethook()
debug.sethook()
print(h == hook, mask, count)

-- an error in a hook goes to the running function
print(pcall(function()
  debug.sethook(function() debug.sethook() error("from the hook") end, "l")
  local x = 1
  return x
end))
-- limit of steps
print(pcall(function()
  debug.sethook(function() debug.sethook() error("too long", 0) end, "", 1000)
  while true do end
end))
-- each thread has its own hook
local co = coroutine.create(function() local a = 1; coroutine.yield(); a = 2 end)
log = {}
debug.sethook(co, hook, "l")
coroutine.resume(co)
coroutine.resume(co)
print(#log, debug.gethook())
-- arguments and results of a call
debug.sethook(function(event)
  local i = debug.getinfo(2, "rf")
  if i.func == math.max then
    local r = {}
    for j = i.ftransfer, i.ftransfer + i.ntransfer - 1 do r[#r + 1] = select(2, debug.getlocal(2, j)) end
    print(event, table.concat(r, " "))
  end
end, "cr")
math.max(3, 7, 5)
debug.sethook()
do    -- calls with many results while there is a count hook
  local function f(...) return 3, ... end
  local function g(...) local a, b, c = ... return select("#", ...), a, b, c end
  local a = {}
  for i = 1, 100 do a[i] = i end
  debug.sethook(function() end, "", 1)
  local t = {table.unpack(a)}
  local u = {f(table.unpack(a, 1, 30))}
  local v = {g(f(table.unpack(a, 1, 5)))}
  local w = ""
  for i = 1, 3 do w = w .. i .. select(i, "x", "y", "z") end
  debug.sethook()
  print(#t, #u, u[1], u[31], #v, v[1], v[4], w)
end
