-- __gc, weak tables, warnings and the options of collectgarbage
local log = {}
local function new(name, f)
  return setmetatable({name = name}, {__gc = f or function(o) log[#log + 1] = o.name end})
end

do
  local a, b, c = new("a"), new("b"), new("c")
end
collectgarbage()
print(table.concat(log, " "))

-- a cycle with a finalizer
log = {}
do
  local x = new("cycle")
  x.self = {x}
end
collectgarbage()
print(log[1])

-- resurrection, and a second finalizer
log = {}
do
  local mt = {}
  mt.__gc = function(o) saved = o; log[#log + 1] = "first" end
  setmetatable({v = 5}, mt)
end
collectgarbage()
print(saved.v, #log)
setmetatable(saved, getmetatable(saved))
saved = nil
collectgarbage()
print(saved.v, #log)
getmetatable(saved).__gc = nil
saved = nil
collectgarbage()

-- __gc must be there when setmetatable is called
do
  local mt = {}
  setmetatable({}, mt)
  mt.__gc = function() print("never") end
end
collectgarbage()

-- weak values, weak keys, both
local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end
local values = setmetatable({}, {__mode = "v"})
local keep = {}
values[1], values[2], values.x, values.s, values.n = {}, keep, {}, "text", 10
values[keep] = function() return keep end
collectgarbage()
print(values[1], values[2] == keep, values.x, values.s, values.n, values[keep])

local keys = setmetatable({}, {__mode = "k"})
keys[{}] = 1
keys[keep] = {}
keys["s"] = {}
collectgarbage()
print(count(keys), type(keys[keep]), type(keys.s))

local both = setmetatable({}, {__mode = "kv"})
both[{}] = keep
both[keep] = {}
both[1] = keep
collectgarbage()
print(count(both), both[1] == keep)

-- ephemerons: a chain of keys that only values refer to
do
  local e = setmetatable({}, {__mode = "k"})
  local first = {}
  local k = first
  for i = 1, 20 do local n = {}; e[k] = n; k = n end
  k = nil
  collectgarbage()
  print(count(e))
  first = nil
  collectgarbage()
  print(count(e))
  -- a value that refers to its own key
  local k2 = {}
  e[k2] = {k2}
  k2 = nil
  collectgarbage()
  print(next(e))
end

-- removing entries while the table is traversed
do
  local w = setmetatable({}, {__mode = "k"})
  for i = 1, 30 do w[{}] = i end
  local n = 0
  for k, v in pairs(w) do n = n + 1; k = nil; collectgarbage() end
  print(n >= 1, count(w) <= 1)
end

-- weak values are removed before the finalizer runs, weak keys after it
do
  local wv = setmetatable({}, {__mode = "v"})
  local wk = setmetatable({}, {__mode = "k"})
  local o = new("o", function(o) print("finalizer", wv[1], wk[o]) end)
  wv[1], wk[o] = o, "still there"
  o = nil
  collectgarbage()
  print(count(wv), count(wk))
end

-- collections start by themselves
do
  local done = false
  new("auto", function() done = true end)
  local n = 0
  while not done do local t = {}; n = n + 1 end
  print("tables", done)
  done = false
  new("auto", function() done = true end)
  while not done do local f = function() return n end end
  print("closures", done)
  done = false
  new("auto", function() done = true end)
  while not done do local s = string.rep("a", 100) end
  print("strings", done)
end

-- errors in finalizers become warnings, which are off
new("error", function() error("lost") end)
collectgarbage()
print(pcall(warn))
print(pcall(warn, 1, {}))
warn("@off")
warn("not shown")

-- collectgarbage inside a finalizer
new("inside", function() print(collectgarbage(), collectgarbage("count")) end)
collectgarbage()

-- the options
collectgarbage("incremental")
print(collectgarbage("generational", 30, 50), collectgarbage("incremental", 150, 200, 10))
print(collectgarbage("setpause", 100), collectgarbage("setstepmul", 300))
print(collectgarbage("setpause", 200), collectgarbage("setstepmul", 100))
print(collectgarbage("stop"), collectgarbage("isrunning"), collectgarbage("restart"), collectgarbage("isrunning"))
print(collectgarbage("collect"), type(collectgarbage("count")), collectgarbage("step"))
print(pcall(collectgarbage, "x"))

-- coroutines keep their values
do
  local w = setmetatable({}, {__mode = "v"})
  local co = coroutine.wrap(function() local t = {}; w[1] = t; coroutine.yield(); return t end)
  co()
  collectgarbage()
  print(w[1] ~= nil)
  local t = co()
  print(w[1] == t)
  t = nil
  collectgarbage()
  print(w[1])
end

-- metatables of a finalizer that is no function
setmetatable({}, {__gc = true})
collectgarbage()

-- the rest runs at the end, the youngest first
for i = 1, 3 do new(i, function(o) print("end", o.name); new("late", print) end) end
E=1
