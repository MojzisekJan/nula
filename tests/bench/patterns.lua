local line = "The quick brown fox, key = value ; jumps over 12345 lazy dogs at 10:42:07 on 2024-05-06. "
local text = line:rep(200)
local total = 0
for round = 1, 12 do
  for w in text:gmatch("%a+") do total = total + #w end
  for y, m, d in text:gmatch("(%d%d%d%d)%-(%d%d)%-(%d%d)") do total = total + y + m + d end
  total = total + select(2, text:gsub("%s+", " ")) + #text:gsub("(%w+) = (%w+)", "%2 = %1")
  total = total + #text:gsub("%w+", string.upper)
  local at = 1
  while true do
    local first, last = text:find("lazy", at, true)
    if not first then break end
    at = last + 1
    total = total + first
  end
end
print(total)
