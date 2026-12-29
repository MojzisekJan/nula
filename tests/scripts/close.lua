-- variables with <close>
local function res(name, log)
  return setmetatable({name = name}, {__close = function(self, err)
    print("close " .. self.name, err)
  end})
end
do
  local a <close> = res("a")
  local b <close> = res("b")
  local n <close> = nil
  local f <close> = false
  print("in block")
end
print("after")
local function many()
  local x <close> = res("x")
  local y <close> = res("y")
  return 1, 2, 3
end
print(many())
local function all(...)
  local x <close> = res("all")
  return ...
end
print(all(), all(1), all(1, nil, 3, nil))
local function tail() local x <close> = res("tail"); return many() end
print((tail()))
-- loops
for i = 1, 3 do
  local x <close> = res("loop" .. i)
  if i == 2 then break end
end
local i = 0
while i < 3 do
  i = i + 1
  local x <close> = res("while" .. i)
  if i == 1 then goto continue end
  print("body", i)
  ::continue::
end
repeat local x <close> = res("repeat") until x
-- closures see the variable
local get
do
  local x <close> = res("captured")
  get = function() return x.name end
end
print(get())
-- generic for closes its fourth value
local function iter(n) return function(_, i) if i < n then return i + 1 end end, nil, 0, res("iterator") end
for i in iter(3) do print(i) end
for i in iter(3) do if i == 2 then break end end
local function early() for i in iter(5) do if i == 2 then return "early", i end end end
print(early())
for i in iter(2) do for j in iter(2) do if j == 2 then goto out end print(i, j) end ::out:: end
print(pcall(function() for i in next, {}, nil, 5 do end end))
-- errors
print(pcall(function()
  local a <close> = res("e1")
  local b <close> = res("e2")
  error("boom")
end))
local function bad(name) return setmetatable({}, {__close = function(_, e) print("bad " .. name, e); error("from " .. name, 0) end}) end
print(pcall(function()
  local a <close> = bad("1")
  local ok <close> = res("between")
  local b <close> = bad("2")
  error("first", 0)
end))
print(pcall(function() local a <close> = bad("3"); local b <close> = bad("4"); return 1 end))
print(xpcall(function() local a <close> = res("h"); error("handled", 0) end, function(m) print("handler", m) return "<" .. m .. ">" end))
print(xpcall(function() local a <close> = bad("x"); error("handled", 0) end, function(m) print("handler", m) return "<" .. m .. ">" end))
print(pcall(function() local x <close> = {} end))
print(pcall(function() local x <close> = 42 end))
print(pcall(function() local y = 1; local x <close> = "s"; y = x end))
print(pcall(function()
  local x <close> = setmetatable({}, {__close = print})
  getmetatable(x).__close = nil
end))
-- nested
local function outer()
  local a <close> = res("outer")
  local ok, e = pcall(function() local b <close> = res("inner"); error("E", 0) end)
  print(ok, e)
  return "done"
end
print(outer())
-- the results survive a function that uses many places
local function wide(...)
  local x <close> = setmetatable({}, {__close = function() local t = {1, 2, 3, 4, 5, 6, 7, 8}; local s = 0; for _, v in ipairs(t) do s = s + v end print(s) end})
  return ...
end
print(wide(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20))
print(select("#", wide(1, nil, nil)))
print(pcall(load(string.dump(function() local a, b <close> = 1, 2 end, true))))
