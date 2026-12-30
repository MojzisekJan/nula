local function show(...) print(select("#", ...), ...) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
-- sub, byte, char, rep, reverse, lower, upper, len
for i = -7, 7 do print(i, ("hello"):sub(i), ("hello"):sub(i, i), ("hello"):sub(2, i), ("hello"):byte(i)) end
print(("hello"):sub(math.mininteger, math.maxinteger), ("hello"):sub(3.0), ("x"):sub("1"))
show(("hello"):byte(1, -1)); show(("hello"):byte(10)); show((""):byte(1, -1)); show(("a\0b"):byte(1, -1))
print(string.char(), string.char(72, 105), #string.char(0, 255), ("ab"):rep(3), ("ab"):rep(3, "-"), ("ab"):rep(0), ("ab"):rep(-1), (""):rep(100))
print(("Hello"):reverse(), (""):reverse(), ("HeLLo 1é"):lower(), ("HeLLo 1é"):upper(), ("a\0b"):len(), string.len(12))
try(string.char, 256); try(string.char, -1); try(string.char, "x"); try(string.rep, "x", 1 << 40); try(string.rep, "x"); try(string.sub); try(string.sub, "x", {})
try(string.sub, "x", 1.5); try(string.len, nil); try(string.upper, {}); try(string.reverse); try(("x").rep, "x", 1e100); try(string.byte, "x", 1, "y"); try(string.dump, print)
-- the metatable
print(("x").len == string.len, ("x").nothing, #"abc", ("%d"):format(3), getmetatable("").__index == string)
try(function() return ("x").a.b end); try(function() ("x").a = 1 end); try(function() return ("x"):nothing() end)
-- arithmetic
print("10" + 5, "3" * "4", "0x10" + 0, "1e1" + 0, " 7 " + 0, -"2", -"2.0", "7" // 2, "7" / 2, "7" % "4", "2" ^ 3, 10 - "3", "10" - "3.0")
try(function() return "a" + 1 end); try(function() return 1 + "a" end); try(function() return {} + "1" end); try(function() return "1" + {} end); try(function() return -"x" end); try(function() return "1" & 1 end)
try(function() return "1" // 0 end); try(function() return "1" % 0 end); try(function() return "a" * "b" end)
print("5" + setmetatable({}, {__add = function(a, b) return "meta" .. type(a) end}))
print("10" == 10, "10" .. 5, 1 .. "")
-- format
print(("%d|%5d|%-5d|%05d|%+d|% d|%.3d|%i"):format(42, 42, 42, 42, 42, 42, 42, -42))
print(("%x|%X|%#x|%o|%u|%c|%c"):format(255, 255, 255, 8, 7, 65, "66"))
print(("%f|%.2f|%10.3f|%-10.1f||%+.1f|%e|%.3E|%g|%G|%g"):format(1.5, 1.005, 3.14159, 2.55, 1, 12345.678, 0.00012, 1e20, 1e-10, 100000))
print(("%a|%A|%.2a"):format(1.5, 255.5, 0.1), ("%.99f"):format(1/3), #("%.99f"):format(-1e308))
print(("%s|%10s|%-10s||%.2s|%5.1s|%s|%s|%s"):format("text", "right", "left", "cut", "xyz", nil, true, 12.0))
print(("%q"):format('a "quoted"\n\\ \0\1\0019 \r\t\127é'), ("%q|%q|%q|%q"):format(1, math.mininteger, true, nil))
print(("%q|%q|%q|%q|%q"):format(0.1, 1/0, -1/0, 0/0, 1e100), ("%%|%5s%%"):format("x"))
print(("%s"):format(setmetatable({}, {__tostring = function() return "object" end})), ("%s"):format("a\0b") == "a\0b")
print(("%p"):format(1), (function(a, b) return ("%p"):format(a) ~= ("%p"):format(b) end)({}, {}), ("%p"):format(print) == ("%p"):format(print), ("%10p|"):format(nil))
print(("%d"):format("10"), ("%d"):format(3.0), ("%s %s"):format(1, 2, 3), ("%5.2s|"):format("abc"), ("%.0f"):format(0.5), ("%5c|%-5c|"):format(65, 66))
print(("%.20s"):format(("x"):rep(200)), #("%s"):format(("x"):rep(2000)), ("%-99s"):format("x"):len())
for _, f in ipairs{"%d", "%", "%y", "%10", "%0100d", "%100d", "%.100f", "%#d", "%+x", "%05s", "%.3c", "%.3p", "%5q", "%ld", "%-+ #0-+ #0-+ #0-+ #0-+ #0d", "%1$d", "%*d", "%.3.3f", "%-010d", "% 5.3i"} do
  print(f, pcall(string.format, f, 1))
end
try(string.format); try(string.format, "%d"); try(string.format, "%d", "x"); try(string.format, "%d", 1.5); try(string.format, "%s"); try(string.format, "%q", {}); try(string.format, "%5s", "a\0"); try(string.format, "%c", "x"); try(string.format, "%f", {})
for _, s in ipairs {"", "a", "ab", "abcdefghijklmnop"} do
  for _, sep in ipairs {"", ",", "<separator>"} do
    for _, n in ipairs {-1, 0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 33, 100} do
      local parts = {} for i = 1, n do parts[i] = s end
      assert(s:rep(n, sep) == table.concat(parts, sep))
    end
  end
end
print(string.rep(5, 3), string.rep(1.5, 1), ("x"):rep(2, 7))
