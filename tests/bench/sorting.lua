local seed = 42
local function random() seed = (seed * 1103515245 + 12345) % 2147483648 return seed end
local sum = 0
for round = 1, 6 do
  local a, b, c = {}, {}, {}
  for i = 1, 20000 do a[i] = random(); b[i] = {key = random()}; c[i] = "s" .. random() end
  table.sort(a)
  table.sort(b, function(x, y) return x.key < y.key end)
  table.sort(c)
  for i = 1, 20000, 100 do sum = sum + a[i] % 10 + b[i].key % 10 + #c[i] end
end
print(sum)
