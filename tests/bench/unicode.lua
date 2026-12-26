local total = 0
local text = string.rep("p\u{159}\u{ed}li\u{161} \u{17e}lu\u{165}ou\u{10d}k\u{fd} k\u{16f}\u{148} \u{4e2d}\u{6587} \u{1f600} plain text ", 300)
for round = 1, 100 do
  total = total + utf8.len(text)
  for at, code in utf8.codes(text) do total = total + code % 7 + at % 3 end
  local out = {}
  for c in text:gmatch(utf8.charpattern) do out[#out + 1] = c end
  total = total + #out
  for i = 1, 200 do total = total + utf8.offset(text, i * 10) % 5 end
  for i = 0x100, 0x1100 do total = total + #utf8.char(i, i + 1) end
  local points = {utf8.codepoint(text, 1, 1000)}
  total = total + #points + #utf8.char(table.unpack(points))
end
print(total)
