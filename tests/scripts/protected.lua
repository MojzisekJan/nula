local function thrower(v) error(v, 0) end
print(pcall(pcall, thrower, 1)) print(pcall(function(...) return pcall(...) end, thrower, "a"))
print(select("#", pcall(function() return 1, nil, nil end)))
local function f(...) return pcall(function(...) return ... end, ...) end print(f(1, 2, 3), (f(4)))
print(xpcall(thrower, function(m) return m .. "!" end, "arg")) print(xpcall(thrower, function(m) return pcall(thrower, m .. "?") end, "in"))
print(pcall(load, function() error("reader", 0) end)) print(pcall(function() return load(function() return {} end) end))
local n = 0 local r = load(function() n = n + 1 if n == 1 then return "return function() " elseif n == 2 then return " error('late') end" end end, "=r")() print(pcall(r))
for i = 1, 3 do local ok, e = pcall(function() for j = 1, 5 do if j == i then error(j, 0) end end end) print(ok, e) end
local t = {pcall(function() local a <const> = 5 return a, a end)} print(#t, t[1], t[2], t[3])
local log = "" for _, v in ipairs({1, "x", 2.5}) do local ok, e = pcall(function() return v + 1 end) log = log .. (ok and tostring(e) or "E") .. ";" end print(log)
print(pcall(function() return pcall(function() return pcall(thrower, "deep") end) end))
local function tail() return pcall(thrower, "tail") end print(tail()) print((function() return tail() end)())
print(xpcall(function() local x = nil; x() end, function(m) return (m) end))
print(pcall(function() for i in function() error("iter", 0) end do end end)) print(pcall(xpcall)) print(pcall(xpcall, print))

-- a handler has room after each stack overflow
for i = 1, 3 do
  local function loop(x) return 1 + loop(x) end
  print(xpcall(loop, function(m)
    print(string.find(m, "stack overflow") ~= nil, pcall(loop))
    return i
  end))
end
