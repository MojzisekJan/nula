-- Ways through the interpreter that ordinary programs take rarely: slow paths of operators, names of metamethods, hooks around native
-- functions, limits of loops, files, modules that do not compile, errors in message handlers.

-- operators with a constant or with floats
local x, y, big = 3, 7.5, math.maxinteger
print(x ^ 2, y ^ 2, x ^ 0.5, y % 2.5, y // 2.5, y - 2.5, y * 2.5, y / 2.5, -y % 2.5)
print(pcall(function() return ("a") ^ 2 end), pcall(function() return {} ^ 2 end))
print("10" + 1, "0x10" * "2", "3" // "2", "3.0" % 2, 10.0 & x, x | 1.0, 6.0 ~ x, x << 4.0, 256.0 >> x, ~0.0, x >> -2.0)
for _, op in ipairs {"&", "|", "~", "<<", ">>"} do print(pcall(load("return '10' " .. op .. " 3"))) end
print(1 << 62, 1 << 63, 1 << 64, 1 >> -1, 1 << -1, 1 >> math.mininteger, 1 << math.mininteger, 1.0 >> math.mininteger, x >> -2 ^ 63)
print(pcall(function() return "1.5" | 1 end), pcall(function() return 1.5 | 1 end), pcall(function() return 2 ^ 64 | 1 end))
print(math.frexp and math.frexp(5e-324), math.frexp and math.frexp(-2 ^ -1060))

-- the name of a metamethod that runs
local names = {}
local meta = setmetatable({}, {__index = function(_, event) return function() names[#names + 1] = debug.getinfo(1, "n").name return 1 end end})
local mt = {}
for event in ("unm bnot le lt eq len concat add sub mul mod pow div idiv band bor bxor shl shr index newindex call"):gmatch("%a+") do
  mt["__" .. event] = meta[event]
end
local a, b = setmetatable({}, mt), setmetatable({}, mt)
local _ = -a, ~a, a <= b, a < b, a >= b, a > 1, a <= 1, a == b, a ~= b, #a, a .. b, a .. 1, a + b, a - 1, 1 * a, a % 2, a ^ 2, a / 2, a // 2
_ = a & b, a | 1, a ~ b, a << 1, a >> b, a.field, a[1], a[b], a()
a.field = 1 a[1] = 1 a[b] = 1
do local c <close> = setmetatable({}, {__close = function() names[#names + 1] = debug.getinfo(1, "n").name end}) end
print(table.concat(names, " "))
print(pcall(function() return a:method() end))

-- hooks and calls that have no code in Lua
local log = {}
local function hook(event) local i = debug.getinfo(2, "nS") log[#log + 1] = event:sub(1, 1) .. ":" .. tostring(i.name) end
local object = setmetatable({}, {__pairs = ipairs})
debug.sethook(hook, "cr")
for k, v in pairs(object) do end
for k, v in next, {1, 2} do end
for k, v in ipairs {1, 2} do end
pcall(pcall, error, "e")
select(2, xpcall(string.rep, print, "x", 2))
table.sort({3, 1, 2}, function(p, q) return p < q end)
debug.sethook()
print(table.concat(log, " "))

-- limits of loops
for i = 1, -math.huge do print("never") end
for i = 1, math.huge, -1 do print("never") end
for i = math.maxinteger - 1, math.huge do io.write(i, " ") end
for i = math.mininteger + 1, -math.huge, -1 do io.write(i, " ") end
for i = 1, 2.9 do io.write(i, " ") end
for i = -1, -2.9, -1 do io.write(i, " ") end print()

-- long names of chunks
print(load("x =", "=" .. ("name"):rep(20))) print(load("x =", "@" .. ("name"):rep(20))) print(load("x =", ("name "):rep(20)))

-- files
local letters = {} for i = 1, 251 do letters[i] = "l" end
local name = os.tmpname()
local f = io.open(name, "w")
f:setvbuf("full")
print(f:write(("long line "):rep(100), "\nsecond\n\nlast") == f, f:flush() == f, io.flush() == io.stdout)
f:close()
f = io.open(name)
for line in f:lines() do io.write(#line, " ") end
f:seek("set")
for char, line in f:lines(1, "L") do io.write(char, #line, " ") end print()
print((pcall(f.lines, f, "x"))) f:close() print(pcall(f.lines, f))
f = io.open(name) print((pcall(f.lines, f, table.unpack(letters, 1, 250)))) print(pcall(f.lines, f, table.unpack(letters, 1, 251))) f:close()
os.remove(name)

-- libraries in C, and a module that does not compile
print(package.loadlib("./no.so", "*") == nil, (select(3, package.loadlib("./no.so", "f"))) ~= nil)
f = io.open(name .. ".lua", "w") f:write("return return") f:close()
package.path = name:match("^(.*)/") .. "/?.lua"
print((select(2, pcall(require, name:match("[^/]*$"))):gsub("[^%s'\"]*lua_[^%s'\":]*", "FILE")))
os.remove(name .. ".lua")

-- an error in the message handler
print(xpcall(error, function(m) return m, "second" end, "first"))
local depth = 0
print(xpcall(error, function(m) depth = depth + 1 if depth < 5 then error("again " .. depth, 0) end return m end, "first"))
print((xpcall(error, function(m) error(m) end, "first")))
print(select("#", xpcall(error, error, "first")))
