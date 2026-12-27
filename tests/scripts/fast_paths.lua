-- Absent metamethods can be installed after the first lookup and reused after deletion.
local m, log = {}, {}
local t = setmetatable({}, m)
table.insert(t, "a")
assert(#t == 1)
m.__len = function() return 7 end
rawset(m, "__newindex", function(_, k, v) log[k] = v end)
table.insert(t, "b")
assert(#t == 7 and log[8] == "b" and rawget(t, 8) == nil)
m.__len, m.__newindex = nil, nil
t.x = 1
t.x = nil
table.insert(t, "c")
assert(#t == 2 and t[2] == "c")
m.__newindex = log
m.__len = function() return 10 end
t.x = 2
assert(log.x == 2 and t.x == nil and #t == 10)
local finalized = 0
m.__gc = function() finalized = finalized + 1 end
setmetatable({}, m)
collectgarbage()
assert(finalized == 1)

-- Change layouts and method targets at the same instruction. A dump must be independent of past calls.
local function read(o) return o.x + o:get() end
local dump = string.dump(read)
local methods = {get = function(self) return self.x end}
local a = setmetatable({x = 9}, {__index = methods})
local b = {y = 3, z = 4, x = 2, get = function() return 5 end}
for i = 1, 200 do
  a["field" .. i] = i
  assert(read(b) == 7 and read(a) == 18)
end
methods.get = function() return 10 end
assert(read(a) == 19 and string.dump(read) == dump)
assert(load(dump)(b) == 7)

local keys, map = {print, coroutine.create(function() end)}, {}
for i = 1, 500 do
  keys[#keys + 1] = {}
  keys[#keys + 1] = function() return i end
end
for i, k in ipairs(keys) do map[k] = i end
for i, k in ipairs(keys) do
  assert(map[k] == i)
  map[k] = nil
  map[k] = -i
end
local seen = 0
for k, v in pairs(map) do
  assert(keys[-v] == k)
  map[k] = nil
  seen = seen + 1
end
assert(seen == #keys)

local s = "a\0b7"
assert(s:gsub("(.)", function(c) return c:upper() end, 3) == "A\0B7")
assert(s:gsub("(%a)", {b = "B"}) == "a\0B7")
assert(s:gsub("[%d]", "%1%0") == "a\0b77")
assert(s:gsub("^.", "-") == "-\0b7")

-- A hook can disable itself during a loop, including one that jumps to itself.
local hits = 0
debug.sethook(function()
  hits = hits + 1
  if hits == 5 then debug.sethook() end
end, "", 7)
for i = 1, 1000 do end
assert(hits == 5 and debug.gethook() == nil)
print("ok")
