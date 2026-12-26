local function range(n) local i = 0 return function() i = i + 1 if i <= n then return i end end end
local function map(f, it) return function() local v = it() if v ~= nil then return f(v) end end end
local function filter(f, it)
  return function()
    local v = it()
    while v ~= nil and not f(v) do v = it() end
    return v
  end
end
local function step(list, i) i = i + 1 local v = list[i] if v then return i, v end end
local total, list = 0, {}
for i = 1, 1000 do list[i] = i end
for v in filter(function(x) return x % 3 == 0 end, map(function(x) return x * x end, range(1500000))) do
  total = (total + v) % 1000003
end
for round = 1, 1500 do for i, v in step, list, 0 do total = total + v % 5 end end
for round = 1, 1500 do for i, v in ipairs(list) do total = total + v % 5 end end
for round = 1, 1500 do for k, v in pairs(list) do total = total + v % 5 end end
print(total)
