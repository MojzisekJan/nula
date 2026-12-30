local function hex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
for _, f in ipairs{"b", "B", "h", "H", "i", "I", "l", "L", "j", "J", "T", "i1", "i3", "i7", "i8", "i12", "i16", "I5", ">i4", "<i4", "=i4", ">i16"} do
  local s = string.pack(f, 100)
  print(f, string.packsize(f), hex(s), string.unpack(f, s))
end
for _, f in ipairs{"b", "h", "i3", "i", "l", "i12", ">i5"} do local s = string.pack(f, -2); print(f, hex(s), string.unpack(f, s)) end
for _, f in ipairs{"f", "d", "n", ">f", ">d"} do local s = string.pack(f, 1.5); print(f, hex(s), string.unpack(f, s)) end
print(string.unpack("d", string.pack("d", 0.1)), string.unpack("f", string.pack("f", 0.1)), string.unpack("d", string.pack("d", -1/0)))
print(hex(string.pack("s1", "abc")), hex(string.pack(">s2", "abc")), hex(string.pack("s", "abc")), hex(string.pack("z", "abc")), hex(string.pack("c5", "abc")), hex(string.pack("c0", "")))
print(string.unpack("s1", "\3abcdef"), string.unpack("z", "abc\0def"), string.unpack("c3", "abcdef"), string.unpack("c0", "abc"))
print(hex(string.pack("!4 b i4 b i2 b i8", 1, 2, 3, 4, 5, 6)), string.packsize("!8 b d b"), string.packsize("!4 b Xi4 i4"), string.packsize("<!4 b i8"), string.packsize("b x b"))
print(string.unpack("!4 b i4 b", string.pack("!4 b i4 b", 1, 2, 3))); print(string.unpack("<i2 >i2 =i2", "\1\2\1\2\1\2")); print(string.unpack("i1", "abc", 2)); print(string.unpack("i1", "abc", -1)); print(string.unpack("", "abc", 4)); print(string.pack(" < > = ! ") == "")
print(string.unpack("<I8", ("\255"):rep(8)), string.unpack("<i16", ("\255"):rep(16)), string.unpack("<I16", ("\255"):rep(8) .. ("\0"):rep(8)))
try(string.pack, "i17", 1); try(string.pack, "i0", 1); try(string.pack, "b", 200); try(string.pack, "B", -1); try(string.pack, "B", 256); try(string.pack, "i3", 1 << 40); try(string.pack, "c2", "abc"); try(string.pack, "c", "abc"); try(string.pack, "z", "a\0b"); try(string.pack, "s1", ("x"):rep(300)); try(string.pack, "q", 1); try(string.pack, "i", "x"); try(string.pack, "i"); try(string.pack, "!3 i4", 1); try(string.pack, "Xz"); try(string.pack, "X"); try(string.pack, "Xc1"); try(string.pack, "!17"); try(string.pack, "f", "x")
try(string.unpack, "i4", "abc"); try(string.unpack, "s1", "\5abc"); try(string.unpack, "z", "abc"); try(string.unpack, "i", "abcd", 6); try(string.unpack, "<i16", ("\1"):rep(16)); try(string.packsize, "s"); try(string.packsize, "z"); try(string.packsize, "c2147483647c10"); try(string.packsize, "c99999999999"); try(string.unpack, "i4")
print(string.packsize("i4i4"), string.packsize("c10"), string.packsize(""))
-- all sizes in both orders, with signs, next to texts and zeros
for _, order in ipairs {"<", ">"} do
  for size = 1, 16 do
    for _, v in ipairs {0, 1, -1, 127, -128} do
      local s = string.pack(order .. "i" .. size, v)
      assert(#s == size and string.unpack(order .. "i" .. size, s) == v)
      io.write(s:gsub(".", function(c) return ("%02x"):format(c:byte()) end), " ")
    end
    local s = string.pack(order .. "I" .. size .. "zc7s" .. size, 200, "text", "abc", ("long"):rep(20))
    print(#s, string.unpack(order .. "I" .. size .. "zc7s" .. size, s))
    print(pcall(string.unpack, order .. "i" .. size, ("\x80"):rep(size))) print(pcall(string.unpack, order .. "I" .. size, ("\xff"):rep(size)))
  end
end
print(#string.pack("c3000000", "x"), #string.pack("i1c3000000i1", 1, "x", 2), string.pack("c3000000", "x") == "x" .. ("\0"):rep(2999999))
print(string.unpack("z", "abc\0"), pcall(string.unpack, "z", "abc"), pcall(string.unpack, "z", "abc", 4))
