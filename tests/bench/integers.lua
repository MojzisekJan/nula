local function gcd(a, b) while b ~= 0 do a, b = b, a % b end return a end
local h, total = 2166136261, 0
for i = 1, 5000000 do
  h = (h ~ (i & 255)) * 16777619 & 0xffffffff
  h = h ~ h >> 15 | i << 3 & 7
end
for i = 1, 200000 do total = total + gcd(i * 12, 7 * i + 360) end
for i = 1, 2000000 do total = total + i // 7 - i % 11 + ~i // 3 end
for i = 1, 400000 do
  local n, bits = i, 0
  while n ~= 0 do n = n & n - 1; bits = bits + 1 end
  total = total + bits
end
print(h, total)
