local byte, char, sub = string.byte, string.char, string.sub
local total, text = 0, string.rep("The quick brown fox jumps over the lazy dog. ", 400)
for round = 1, 90 do
  local out = {}
  for i = 1, #text do
    local c = byte(text, i)
    if c >= 97 and c <= 122 then c = (c - 97 + 13) % 26 + 97 end
    out[i] = char(c)
  end
  total = total + #table.concat(out)
  for i = 1, #text do if sub(text, i, i) == "o" then total = total + 1 end end
  for i = 1, #text - 8, 8 do
    local a, b, c, d = byte(text, i, i + 3)
    total = total + a + b + c + d + #char(a, b, c, d)
  end
end
print(total)
