local t = {1, 2, 3, nil, 5, x = 1, ["y z"] = 2, [10] = 10, [1.0] = "one?", [2^53] = "big"}
print(t[1], t[2], t[5], t.x, t["y z"], t[10], t[2^53], t[9007199254740992], t.none, t[nil])
t[1.0] = "a" t[2] = nil
print(t[1], t[2], t["1"])
local e = {}
print(#e, next(e), #{1, 2, 3}, #{n = 1})
for i = 1, 100 do e[i] = i * i end
print(#e, e[100])
for i = 100, 51, -1 do e[i] = nil end
print(#e)
local s = 0 for k, v in pairs(e) do s = s + k * v end print(s)
for i, v in ipairs({1, 2, nil, 4}) do print(i, v) end
local h = {} for i = 1, 1000 do h["k" .. i] = i end
for i = 1, 1000, 2 do h["k" .. i] = nil end
local n, sum = 0, 0 for k, v in pairs(h) do n = n + 1 sum = sum + v h[k] = nil end
print(n, sum, next(h))
local r = {} for i = 50, 1, -1 do r[i] = i end print(#r)
local neg = {[-1] = "m", [0] = "z"} print(neg[-1], neg[0], #neg)
local keys = {} keys[print] = 1 keys[keys] = 2 keys[true] = 3 keys[1.5] = 4 keys[false] = 5
print(keys[print], keys[keys], keys[true], keys[1.5], keys[false])
local m = {{1, 2}, {3, 4, a = {b = {c = 7}}}} print(m[2][1], m[2].a.b.c, #m, m[1][3])
m[2].a.b.c = nil m[1][1], m[1][2] = m[1][2], m[1][1] print(m[2].a.b.c, m[1][1], m[1][2])
local i = 1 i, m[i] = i + 1, 20 print(i, m[1], m[2] ~= nil)
print(pcall(function() e[nil] = 1 end)) print(pcall(function() e[0 / 0] = 1 end))
print(pcall(next, {}, "nokey")) print(e[0 / 0])
local big = {} for j = 1, 200 do big[#big + 1] = j end print(#big, big[200])
local q = {first = 1, last = 0}
for j = 1, 100 do q.last = q.last + 1 q[q.last] = j if j > 10 then q[q.first] = nil q.first = q.first + 1 end end
print(q.first, q.last, q[q.first], q[q.last])
print(rawlen({1, 2}), rawlen("abc"), rawequal(t, t), rawget(t, "x"), rawset(t, "w", 9) == t, t.w)
print(#{f = 1, 1, 2, (function() return 3, 4 end)()}, #{(function() return 3, 4 end)(), 1})
