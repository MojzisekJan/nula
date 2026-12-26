local function show(...) print(select("#", ...), ...) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
print(math.pi, math.huge, -math.huge, math.maxinteger, math.mininteger)
for _, x in ipairs{0, 1, -1, 0.5, -0.5, 3.7, -3.7, 1e15, 1e300, 1/0, -1/0, 5.0, -0.0, math.mininteger, "3.7", "4"} do
  print(x, math.floor(x), math.ceil(x), math.abs(x), math.tointeger(x), math.type(x)); print(math.modf(x)); print(math.frexp(x))
  print(("%.10g %.10g %.10g %.10g"):format(math.sin(x), math.cos(x), math.tan(x), math.atan(x)))
end
print(math.sqrt(2), math.sqrt(-1) ~= math.sqrt(-1), math.exp(1), math.log(10), math.log(8, 2), math.log(1000, 10), math.log(27, 3), math.log(0), math.deg(math.pi), math.rad(180))
print(math.asin(1), math.acos(0), math.atan(1, -1), math.atan(-0.0, -1), math.sinh(1), math.cosh(1), math.tanh(1), math.log10(100), math.pow(2, 10), math.ldexp(1, 10), math.atan2(1, 2))
print(math.max(1, 2.5, -1), math.min(1, 2.5, -1), math.max(1), math.max(1, 1.0), math.max(1.0, 1), math.min(0/0, 1) ~= 1, math.max(-0.0, 0))
print(math.fmod(7, 3), math.fmod(-7, 3), math.fmod(7, -3), math.fmod(7.5, 2), math.fmod(-7.5, 2), math.fmod(5, 1/0), math.fmod(math.mininteger, -1), math.fmod(1, 0.0) ~= 0)
print(math.ult(1, 2), math.ult(-1, 2), math.ult(1, -2), math.type(1), math.type(1.0), math.type("1"), math.type(nil), math.tointeger("x"), math.tointeger({}), math.tointeger(3.5))
try(math.floor, "x"); try(math.floor); try(math.fmod, 1, 0); try(math.max); try(math.type); try(math.tointeger); try(math.abs, {}); try(math.log, 1, "x"); try(math.ult, 1.5, 2); try(math.random, 0, 1, 2); try(math.random, 2, 1); try(math.random, 0.5); try(math.min, 1, {}); try(math.randomseed, "x")
math.randomseed(42); for i = 1, 5 do print(math.random(100), math.random(-10, 10), math.random(0), ("%.14g"):format(math.random())) end
math.randomseed(1, 2); print(math.random(1 << 40), math.random(math.mininteger, math.maxinteger), math.random(3)); show(math.randomseed(7)); print(math.random(1, 1), math.random(1000000))
local lo, hi = 1, 0; for i = 1, 1000 do local r = math.random(); lo = math.min(lo, r); hi = math.max(hi, r) end print(lo >= 0, hi < 1, hi > 0.9)
print(math.abs(math.mininteger), 7 // 0.0, -7 // 0.0, 7 % math.huge, -7 % math.huge, 7.5 // 2, -7.5 // 2, 7 // -2, 7 % -2, -7 % 2, 5.5 % -2)
