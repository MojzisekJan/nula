-- Keys that move between the array part and the hash part.
local t = {} for i = 64, 1, -1 do t[i] = i end
for i = 2, 62 do t[i] = nil end
t[65] = 65 t[66] = 66
print(t[1], t[2], t[63], t[64], t[65], t[66])
local n, s = 0, 0 for k, v in pairs(t) do n = n + 1 s = s + k end print(n, s)
local c = {[1] = "a", [2] = "b", [3] = "c", "x", "y"} n = 0 for k, v in pairs(c) do n = n + 1 end
print(n, #c, c[1], c[2], c[3])
local d = {"x", nil, "z", [2] = "b"} n = 0 for k in pairs(d) do n = n + 1 end print(n, d[1], d[2], d[3])
for round = 1, 3 do for i = 40, 1, -1 do t[i] = i end for i = 1, 66 do t[i] = nil end end print(next(t), #t)
local seed = 7 local a, b = {}, {}
for i = 1, 60000 do seed = (seed * 16807) % 2147483647
  local k = seed % 150 local v = seed % 3 ~= 0 and i or nil a[k] = v b["k" .. k] = v end
local good = true for k = 0, 149 do if a[k] ~= b["k" .. k] then good = false end end print(good)
n = 0 for k, v in pairs(a) do n = n + 1 if b["k" .. k] ~= v then good = false end end
s = 0 for k, v in pairs(b) do s = s + 1 end print(good, n == s) for k in pairs(a) do a[k] = nil end print(next(a), #a)
