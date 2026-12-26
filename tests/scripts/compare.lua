print(1 == 1.0, 1 < 1.5, 2 > 1.5, 1 <= 1.0, "a" < "b", "a" < "B", "" < "a", "a\0b" < "a\0c", "10" < "9")
print(9007199254740993 == 9007199254740992.0, 9007199254740993 < 9007199254740992.0, 9007199254740993 > 9007199254740992.0)
print(9223372036854775807 < 9223372036854775808.0, 9223372036854775807 == 9223372036854775808.0)
print(9223372036854775807 >= 9223372036854775808.0, -9223372036854775807 - 1 == -9223372036854775808.0)
local nan = 0 / 0
print(nan == nan, nan ~= nan, nan < 1, nan > 1, nan <= 1, nan >= 1, not (nan < 1), 1 < nan, 1 <= nan, nan < nan)
if nan < 1 then print "a" elseif nan >= 1 then print "b" else print "c" end
if not (nan < 1) then print "not less" end
if not (nan > 1.5) then print "not greater" end
print(1 == "1", "1" == 1, nil == false, {} == {}, print == print, 0 == -0, 0.0 == -0.0)
local a, b, c = 1, 2, 2.0
print(a < b, a <= b, a > b, a >= b, b == c, b ~= c, b <= c, b < c)
print(a < 5, 5 < a, a <= 1, 1 <= a, a > 0, 0 > a, a >= 2, 2 >= a, a == 1, a ~= 1, "x" == a, a < 1.5, a >= 0.5)
print(1 and 2, nil and 2, false or "x", nil or false, false and nil, 1 or error("no"), nil == nil and 5)
local t = a < b and "yes" or "no"
print(t, not t, not not t, a > b and "yes" or "no", (a > b) == false)
local x = a == 1 and b == 3 or c == 2 and not (a == 2)
print(x)
local function f(v) if v and (v > 3 or v < 0) and v ~= 7 then return "in" end return "out" end
print(f(1), f(4), f(-1), f(7), f(nil), f(false))
