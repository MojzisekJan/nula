local total = 0
local words, numbers = {}, {}
for i = 1, 20000 do words[i] = "w" .. i % 100; numbers[i] = i * 3 end
for round = 1, 60 do
  total = total + #table.concat(words, ", ") + #table.concat(words) + #table.concat(numbers, " ", 1, 10000)
end
for i = 1, 300000 do
  total = total + #table.concat({"<", "b", ">"}) + #("a" .. i .. "b" .. i % 7 .. "c")
end
print(total)
