local words = {}
for i = 1, 2000 do words[i] = "word" .. i * 7919 % 100003 end
local count, total = {}, 0
for round = 1, 1500 do
  for i = 1, #words do
    local w = words[i]
    count[w] = (count[w] or 0) + i % 3
  end
end
for round = 1, 200 do
  for k, v in pairs(count) do if v % 2 == 0 then total = total + #k + v end end
end
for i = 1, 800000 do
  local p = {name = "n", size = i, next = false, kind = "k"}
  p.size = p.size + 1
  p.kind = nil
  total = total + p.size % 10
end
for round = 1, 100 do
  local t = {}
  for i = 1, #words do t[words[i]] = i end
  for i = 1, #words, 2 do t[words[i]] = nil end
  for k, v in next, t do total = total + v end
end
print(total)
