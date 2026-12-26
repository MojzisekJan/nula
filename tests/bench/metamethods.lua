local V = {}
V.__index = V
local function new(x, y) return setmetatable({x = x, y = y}, V) end
V.__add = function(a, b) return new(a.x + b.x, a.y + b.y) end
V.__mul = function(a, k) return new(a.x * k, a.y * k) end
V.__unm = function(a) return new(-a.x, -a.y) end
V.__eq = function(a, b) return a.x == b.x and a.y == b.y end
V.__lt = function(a, b) return a.x < b.x end
V.__len = function(a) return a.x end
V.__call = function(a, d) return a.x + d end
V.__concat = function(a, b) return (type(a) == "string" and a or "v") .. (type(b) == "string" and b or "v") end
local log, total = {}, 0
local watched = setmetatable({}, {__index = function(t, k) return k * 2 end, __newindex = function(t, k, v) log[k % 10] = v end})
local p, d = new(0, 0), new(1, 2)
for i = 1, 400000 do
  p = p + d * 2
  if p == d or p < d then total = total + 1 end
  total = total + #p % 3 + p(1) % 5 + (-d).x + watched[i] % 7
  watched[i] = i
  if i % 4 == 0 then total = total + #(p .. "a") end
end
print(p.x, p.y, total)
