x = 1 local x = 2 print(x, _G.x, _ENV.x)
local a <const> = 5 local b <const>, c = "s", 3 print(a + 1, b .. c)
local n <close> = nil local f <close> = false
local function env() local _ENV = {y = 7} return y end print(env())
local function env2(_ENV) return z end print(env2({z = 8}))
do local _ENV <const> = {print = print} print(x, w) end
y = nil print(y) y = 1 print(y) _G.y = 3 print(y) _G["z w"] = 1 print(_G["z w"])
local a1, a2 = a1, 5 print(a1, a2)
local z = z print(z)
do local x = x + 1 local x = x + 1 print(x) end print(x)
print(load("return ...")(1, 2)) print(load("syntax error here")) print(load("return x", "c", "t", {x = "env"})())
local parts = {"return ", "1 ", "+ 2"} local i = 0 print(load(function() i = i + 1 return parts[i] end)())
print(load("return 1", "n", "b")) print(load("\27Lua", "n", "t")) print(load("return 1", nil, "bt")())
