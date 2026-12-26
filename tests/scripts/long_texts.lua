-- string functions on long texts, at their edges, and with replacements that keep or drop parts
local s = string.rep("abc def, ghi\n", 300)
print(#s, s:find("zzz", 1, true), s:find("ghi\n", -4, true), s:find("ghi\n", -3, true), s:find("", #s + 1, true))
print(s:find("i\nabc", 1, true), s:find("i\nabcd", 1, true), s:find("a", #s, true), s:find("\n", #s, true))
print(("aab"):find("ab", 1, true), ("aaab"):find("aab", 1, true), ("a\0b\0c"):find("\0c", 1, true), (""):find("", 1, true))
print(("ab"):find("abc", 1, true), ("abab"):find("abc", 1, true), ("xabcabd"):find("abd"), ("x"):find("", 3, true))
local function sum(t) local h = #t for i = 1, #t do h = (h * 31 + t:byte(i)) % 1000003 end return h end
print(sum(s:reverse()), sum(s:upper()), sum(s:upper():lower()), s:reverse():reverse() == s, (""):reverse() == "")
for n = 0, 17 do local t = ("aBcDeFgHiJkLmNoPq"):sub(1, n) io.write(t:reverse(), t:upper(), t:lower(), t:sub(2, -2), "|") end
print()
print(sum(s:gsub("^abc", "", 1)), (s:gsub("^abc", "", 1)):sub(1, 8), select(2, s:gsub("^bc", "")), sum((s:gsub("e", "%0%0"))))
print(("hello world"):gsub("o", {o = "0"}), ("hello world"):gsub("%w+", function(w) if w == "hello" then return false end return w:upper() end))
print(("abc"):gsub("", "-"), ("abc"):gsub("b*", "x"), ("abc"):gsub("c", ""), ("abc"):gsub(".", ""), ("abc"):gsub("a", "", 0))
print(("abc"):gsub("(b)", "[%1%0%%]"), ("abc"):gsub("()b", "%1"), ("abc"):gsub("b", 7), ("a.b.c"):gsub("%.", "", 1))
print(pcall(string.gsub, "abc", "b", "%2"), pcall(string.gsub, "abc", "b", "%x"), pcall(string.gsub, "ab", "b", function() return {} end))
print(("abcabc"):match("(abc)%1"), ("abcabd"):match("(abc)%1"), ("aa"):match("^(a?)%1$"), ("abab"):match("(ab)()%1"))
for i, v in ipairs({1, 2, nil, 4}) do io.write(i, v, " ") end
for i, v in ipairs(setmetatable({}, {__index = function(_, i) if i < 4 then return i * 2 end end})) do io.write(i, v, " ") end
print(table.unpack({1, 2, nil, 4}, 1, 5))
print(table.unpack(setmetatable({}, {__index = function(_, i) return i * 2 end}), -1, 2))
print(1 << 63, 1 << 64, 1 << -1, -1 >> 1, -1 >> -1, -1 >> 64, 5 & 3.0, pcall(function() return "7" | 8 end), ~5, ~5.0, 2^53 | 0, 3 << 2, 3 >> 1)
local x, y = 6, 2.0
print(x & 3, x | 1, x ~ 5, x << 3, x >> 1, x << y, x >> y, x & y, pcall(function() return x & 1.5 end))
