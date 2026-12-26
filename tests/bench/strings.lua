local seen, total = {}, 0
for round = 1, 20 do
  local s = ""
  for i = 1, 5000 do s = s .. (i % 10) end
  total = total + #s
  for i = 1, 20000 do
    local key = "key" .. i % 1000 .. "/" .. round
    seen[key] = (seen[key] or 0) + 1
  end
end
print(total, seen["key7/3"])
