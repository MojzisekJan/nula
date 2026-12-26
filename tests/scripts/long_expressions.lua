-- the values of expressions that need several registers
local function id(...) return ... end
local a, b, c = 2, 3, 5
print(1 + id(a) * 2 - id(b, c), 2 ^ id(a) .. id(b) .. c, 7 - (1 - id(a) - (3 + id(b))), -id(a) + #id("xyz"))
print(a and id(b) or id(c), (id(nil) or id(a)) + (id(b) and 10), not id(a) == false and id(b) > 2, 1 // id(a) + 10 % id(b))
a = 1 + (a and id(a) or 0) * a + (id(false) or a)
b = a and (id(nil) or b + a) and {id(a), b, x = id(a) + 1}
print(a, b[1], b[2], b.x, pcall(function() return 1 + id(nil) end))
print(pcall(function() local q return 1 + q end))
print(pcall(function() return 1 + undefined.x end))
