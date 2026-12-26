-- Rare arguments of the libraries that are no errors: limits, names of options, tables with metamethods.
local function show(...)
  local list = table.pack(...)
  for i = 1, list.n do
    local v = list[i]
    list[i] = math.type(v) == "float" and ("%.17g"):format(v) or type(v) == "string" and ("%q"):format(v) or tostring(v)
  end
  print((table.concat(list, "\t"):gsub("0x%x+", "ADDRESS")))
end

-- padding, alignment and integers of 9 to 16 bytes
show(string.pack("i1 x i2 x", 1, 2), string.packsize("i1xi2x"))
show(string.pack("!8 b Xd d", 1, 0.5), string.packsize("!8 b Xd d"), string.pack("!4 b Xi8 i2", 1, 2))
show(string.unpack("<i16", string.pack("<i16", -3)), string.unpack(">I12", string.pack(">I12", 7)))
show(string.unpack("!2 b x h", string.pack("!2 b x h", 1, 2)), string.unpack("c0 z", "ab\0"))
show(pcall(string.unpack, "<i9", "\0\0\0\0\0\0\0\x80\0"), pcall(string.unpack, "<i9", "\0\0\0\0\0\0\0\x80\xff"))
show(string.unpack("<f", string.pack("<f", 0.1)), string.unpack(">d", string.pack(">d", -0.0)), string.unpack("<n j", string.pack("<n j", 1e300, -1)))
show(string.unpack("i1", "\1\2\3", -1), string.unpack("", "abc", 4))

-- formats
show(("%5.1s|%-5s|%.0s|%5s"):format("abc", "ab", "abc", 1.0))
show(("%i|%5.3d|%-8.2f|%+.3g|% d|%#o|%#X|%010.3f|%a|%A"):format(3.0, 7, 2.345, 1e10, 5, 8, 255, -3.14159, 1, 0.5))
show(("%q"):format(math.mininteger), ("%q"):format(1 / 0), ("%q"):format(-1 / 0), ("%q"):format(0 / 0), ("%q"):format(0.1), ("%q"):format("a\0001\r\n\"\\\200"))
show(("%s %s"):format(nil, true), ("%.20s"):format(("x"):rep(200)), #("%s"):format(("x"):rep(200)), #("%-5s"):format(("x"):rep(200)))
show(("%p"):format(1), ("%p"):format("abc") == ("%p"):format("abc"), ("%10p"):format(nil), ("%-10p|"):format(2.5), ("%p"):format(print) == ("%p"):format(string.format))
show(("%.99f"):format(1 / 3):sub(-10), #("%99.99f"):format(-1e308), ("%c%c"):format(0, 255))
show(("%.14g"):format(2^63), ("%d"):format("0x10"), ("%x"):format(-1), ("%5c|"):format(65), ("%-3c|"):format(66), ("%%"):format())

-- numbers in texts
for _, s in ipairs {"0x", "0x.", "0x.p1", "0x1p", "0x1p+", "0x1.8", "0x.8p-1", "0xA.8P2", "0x1p99999999999", "0x1p-99999999999", "0x0p5", "-0x8000000000000000",
    "0x1fffffffffffffffff", "0x1.00000000000000000000000000000000000001p1", "0x000000000000000000000000000000000000000000000001p0", "1e400", "-1e400", "1e-400", "1e", "1e+", ".5.", "..5",
    ".", "5.", "+5", "- 5", "--5", "1 2", "1_0", "inf", "nan", "9223372036854775807", "9223372036854775808", "-9223372036854775808", "-9223372036854775809", "\t7\n", "7\0", "", " ", "0x1p2000", "0x1p-1074", "0x3p-1075", "0x1p-1075"} do
  show(s, tonumber(s))
end
show(tonumber("zz", 36), tonumber("-ff", 16), tonumber(" 11 ", 2), tonumber("12", 2), tonumber("", 10), tonumber("1.0", 10), tonumber("-", 10), tonumber("7fffffffffffffffff", 16), tonumber("1 1", 10))

-- comparisons of large integers with floats
local big, floats = {math.maxinteger, math.maxinteger - 1, math.mininteger, math.mininteger + 1, (1 << 53) + 1, -(1 << 53) - 1, 0}, {2.0^63, -2.0^63, 2.0^53, -2.0^53, 1 / 0, -1 / 0, 0 / 0, 1e300, 0.5}
for _, i in ipairs(big) do
  local line = {}
  for _, f in ipairs(floats) do
    for _, b in ipairs {i < f, i <= f, i > f, i >= f, i == f, f < i, f <= i, f > i, f >= i} do line[#line + 1] = b and 1 or 0 end
  end
  print(table.concat(line))
end

-- bit operations with floats and texts as operands
local one = 1.0
show(one & 3, one | 2, one ~ 3, one << 3, 256 >> one, ~one)
for _, f in ipairs {function(a) return a & 3 end, function(a) return 3 | a end, function(a) return ~a end, function(a) return a << 1.5 end, function(a) return 1 >> a end} do
  show(pcall(f, "7")) show(pcall(f, 2.5)) show(pcall(f, 2.0)) show(pcall(f, 2^63)) show(pcall(f, {}))
end
show(1 << 64, 1 << -1, 1 >> -63, 1 << math.mininteger, 1 >> math.mininteger, -1 >> 63, 1 << 63)
show(7 // 2.0, -7 // 2, -7 % 3, 7 % -3, -7.5 % 2, 5 % (1 / 0), -5 % (1 / 0), 5.0 // 0, -5 // 0.0, 0.0 / 0 ~= 0.0 / 0, 2^0.5, 2^-1, math.mininteger // -1, math.mininteger % -1)
show("10" + 5, "0x10" * "2", "3" // "2", "3.0" // 2, "7" % 4, -"2", -"2.0", "2" ^ 2, 10 .. 20)

-- tables that only have metamethods
local log = {}
local proxy = setmetatable({}, {
  __len = function() return 4 end,
  __index = function(_, k) log[#log + 1] = "get " .. k return k * 10 end,
  __newindex = function(_, k, v) log[#log + 1] = "set " .. k .. " " .. tostring(v) end})
show(table.unpack(proxy)) show(table.concat(proxy, ",")) show(table.remove(proxy)) show(table.remove(proxy, 2)) table.insert(proxy, 1, "new")
show(table.move(proxy, 1, 3, 2) == proxy, #table.move(proxy, 1, 3, 1, {}), table.move({1, 2, 3}, 1, 3, 3)[5], table.move({1, 2, 3}, 2, 3, 1)[1])
table.sort(proxy, function(a, b) return a < b end)
print(table.concat(log, "; "))
show(pcall(table.insert, setmetatable({}, {__len = function() return "x" end}), 1))
show(pcall(table.unpack, setmetatable({}, {__len = function() return 2.5 end})))
debug.setmetatable(1, {__index = function(n, k) return k end, __len = function(n) return n end, __newindex = print})
show(table.unpack(3)) show(table.concat(3, "-")) show((5).x, #7)
debug.setmetatable(1, nil)
show(pcall(table.unpack, 3))

-- lengths and keys at the largest integers
local far = {} for i = 0, 62 do far[1 << i] = i end far[math.maxinteger] = "last"
show(#far == math.maxinteger, far[math.maxinteger], #setmetatable({[1] = 1, [2] = 2, [4] = 4}, nil) % 2)
local holes = {n = 1, [1] = 1, [2] = 2, [3] = 3} holes[3] = nil show(#holes, next({}), rawlen("abc"), rawlen({1, 2}))
local t = {} t[2^53] = "float key" show(t[1 << 53], next(t)) t[1.5] = 1 show(t[1.5], t[3 / 2]) t[-0.0] = "zero" show(t[0], t[0.0])

-- closures, locales, ids of upvalues
local a, b = 1, 2
local function f() return a end
local function g() return a, b end
show(debug.upvalueid(f, 1) == debug.upvalueid(g, 1), debug.upvalueid(g, 1) == debug.upvalueid(g, 2), debug.upvalueid(g, 3), debug.upvalueid(print, 1))
show(debug.getupvalue(g, 2), debug.setupvalue(g, 2, 7), b, debug.setupvalue(g, 3, 7), debug.getupvalue(g, 0))
debug.upvaluejoin(f, 1, g, 2) show(f()) show(pcall(debug.upvaluejoin, f, 2, g, 1)) show(pcall(debug.upvaluejoin, print, 1, g, 1))
local wrapped = coroutine.wrap(function() end)
show(debug.getupvalue(wrapped, 1)) show(debug.upvalueid(wrapped, 1) ~= nil, debug.getupvalue(wrapped, 2))
show(os.setlocale("C"), os.setlocale(nil), os.setlocale("does not exist"))
for _, category in ipairs {"all", "collate", "ctype", "monetary", "numeric", "time"} do show(os.setlocale(nil, category), os.setlocale("C", category)) end
show(debug.setuservalue(io.stdout, 1), debug.getuservalue(io.stdout, 1), debug.getuservalue(1), debug.getuservalue({}, 2))
show(pcall(debug.setuservalue, {}, 1)) show(debug.setcstacklimit(100), type(debug.getregistry()), debug.getregistry()._LOADED == package.loaded)

-- characters
show(utf8.char(), utf8.char(0x7fffffff, 0x3ffffff, 0x1fffff, 0xffff, 0x7ff, 0x7f), utf8.len("\u{7fffffff}", 1, -1, true), utf8.len("\u{7fffffff}"))
show(utf8.codepoint("\u{3ffffff}\u{1fffff}", 1, -1, true)) show(utf8.len("\xc0\x80"), utf8.len("\xed\xa0\x80"), utf8.len("\xed\xa0\x80", 1, -1, true), utf8.len("\xf4\x90\x80\x80"), utf8.len("\xe4\xb8"))
show(utf8.offset("a\u{e4}b", 3), utf8.offset("a\u{e4}b", -1), utf8.offset("a\u{e4}b", 0, 3), utf8.offset("abc", 5), utf8.offset("abc", 4), utf8.offset("abc", -4), utf8.offset("", 1))
show(("a\0b"):find("%z"), ("a\0b"):find("[%z]"), ("\127\1 x"):find("%c+"), ("x!y"):gsub("%g", "."), ("aB1_"):gsub("[^%u%d]", "-"), ("ab"):find("%A"), ("]"):find("[]]"), ("a-z"):find("[a%-]+", 2), ("^"):find("[%^]"))
show(("abc"):find("b", -10), ("abc"):find("", 4), ("abc"):find("", 5), ("abc"):find("b", 1, true), ("a.c"):find(".", 2, true), ("abc"):gsub("", "-"), ("abc"):gsub("b*", "<%0>"), ("abc"):gsub("%w", "%%%1", 2))
show(("x"):rep(3, ","), ("x"):rep(0), ("x"):rep(-1), (""):rep(1e9), ("ab"):sub(-1), ("ab"):sub(0, -5), ("ab"):sub(math.mininteger, math.maxinteger), ("ab"):byte(-1, 10), ("a"):byte(5))
