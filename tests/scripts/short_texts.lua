-- Equal and nearly equal short texts, cut out in every length and from every place.
local source = ("abcabcaabbcc\0\0\0a\0b\255\254" .. "0123456789abcdef0123456789abcdeF"):rep(2)
local bad = 0
for round = 1, 3 do
  for len = 0, 18 do
    for i = 1, #source - len + 1 do
      local s = source:sub(i, i + len - 1)
      local bytes = {}
      for j = 1, len do bytes[j] = string.format("%c", source:byte(i + j - 1)) end
      if s ~= table.concat(bytes) or #s ~= len then bad = bad + 1 end
    end
  end
end
print(bad)
local count = {}
for w in ("one two one three two one\0 one\0"):gmatch("[^ ]+") do count[w] = (count[w] or 0) + 1 end
print(count.one, count.two, count.three, count["one\0"])
for b = 0, 255 do assert(string.char(b):byte() == b and #string.char(b) == 1 and string.char(b, b) == ("%c%c"):format(b, b)) end
local weak = setmetatable({}, {__mode = "k"})
weak[("xyz"):sub(1, 2)] = 1
collectgarbage()
print(weak.xy, (("k=v"):gsub("(%w)=(%w)", "%2=%1")))
