local list = nil for i = 1, 200000 do list = {next = list, v = i} end
local n = 0 local p = list while p do n = n + p.v p = p.next end print(n)
list = nil p = nil print("freed")
local f = function() return 0 end for i = 1, 50000 do local g = f f = function() return g end end f = nil print("closures freed")
local t = {} for i = 1, 1000000 do t = setmetatable({}, t) end t = nil collectgarbage() print("metatables freed")
t = setmetatable({}, {}) for i = 1, 300000 do local u = setmetatable({}, getmetatable(t)) setmetatable(t, u) t = u end t = nil collectgarbage() print("exchanged")
