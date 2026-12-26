local total = 0
for round = 1, 30 do
  local parts = {}
  for i = 1, 10000 do parts[#parts + 1] = string.format("%d:%s;", i, "item") end
  local s = table.concat(parts, ",")
  total = total + #s
  for i = 1, #s, 7 do total = total + s:byte(i) end
  for i = 1, 10000 do total = total + #s:sub(i, i + 10) end
  total = total + #tostring(round * 1.5) + #string.rep("ab", 1000) + #s:upper():reverse()
end
print(total)
