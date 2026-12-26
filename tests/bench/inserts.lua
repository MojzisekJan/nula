local total = 0
for round = 1, 40 do
  local a, b, c = {}, {}, {}
  for i = 1, 20000 do a[#a + 1] = i end
  for i = 1, 20000 do table.insert(b, i) end
  for i = 1, 20000 do c[i * 7] = i end
  for i, v in ipairs(a) do total = total + v end
  for k, v in pairs(c) do total = total + k end
  while #b > 0 do total = total + table.remove(b) end
end
for i = 1, 200000 do
  local p = {i, i + 1, i + 2}
  local q = {x = i, y = p}
  total = total + #p + q.x
end
print(total)
