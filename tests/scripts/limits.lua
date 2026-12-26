local function rep(s, n) local r = "" for i = 1, n do r = r .. s end return r end
local function names(p, n) local r = p .. 1 for i = 2, n do r = r .. "," .. p .. i end return r end
local function try(src) print(load(src, "=x")) end
try("local " .. names("a", 201)) print(load("local " .. names("a", 200)) ~= nil)
print(load("x = " .. rep("(", 250) .. "1" .. rep(")", 250)) == nil)
print(load("x = " .. rep("(", 150) .. "1" .. rep(")", 150)) ~= nil)
print(load(rep("do ", 250) .. rep("end ", 250)) == nil, load("x = " .. rep("{", 250) .. rep("}", 250)) == nil, load("x = " .. rep("not ", 250) .. "1") == nil)
print(load("return " .. rep("1 + ", 5000) .. "1")())
print(#load("return '" .. rep("x", 5000) .. "'")())
print(load("return " .. rep("'a' .. ", 150) .. "'b'")())
local src = "local " .. names("a", 150) .. " local " .. names("b", 50) .. " local function f() local " .. names("c", 100) .. " return function() return a1 end end return f"
print(load(src) ~= nil)
local call = "return select('#', " .. rep("nil, ", 200) .. "nil)" print(load(call)())
local up = "" for i = 1, 3 do up = up .. "local " .. names("u" .. i .. "_", 100) .. " return function() " end
local depth = 0 local function f() depth = depth + 1 return 1 + f() end
local ok, m = pcall(f) print(ok, depth > 10000)
local function g() local ok, m = pcall(g) return ok, m end print(type(g()))
print(select("#", table_unpack), pcall(function() local t = {} for i = 1, 300 do t = {t} end return #t end))
local big = {} for i = 1, 300 do big[i] = "x" .. i .. " = " .. i .. " " end
local s = "" for i = 1, 300 do s = s .. big[i] end load(s)() print(x1 + x300, x256, x257)
