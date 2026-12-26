-- Numbers in text with a locale that has a decimal comma, if the system has one.
local found
for _, name in ipairs { "pt_BR", "pt_BR.UTF-8", "de_DE.UTF-8", "cs_CZ.UTF-8" } do
  found = found or os.setlocale(name, "numeric")
end
for _, s in ipairs { "3,4", "3.4", " -,4 ", "+0x,41", "0x.41", "1,5e3", "1.5e3", "1234567890123,456789", "1234567890123.456789", "3,4,5", "3.4,5",
                     "3,4.5", ",", ".", "1,", "1.", "12", "x,1", "1,5e", "" } do
  print(s, tonumber(s) == nil, tonumber(s) and tonumber(s) * 1000)
end
print(3.4, 1e100, -0.5, 2.0, string.format("%.2f %5.1f %g", 1.5, 2.25, 0.1))
print(string.format("%q %q %q", 0.1, 2.0, 7), 1.5 .. "", 2.0 .. "", string.format("%s", 3.0))
print(pcall(function() return "1,5" + 1 end))
print(load("return 3.4")(), load("return 1.5e3")(), load("return (3,4)"))
os.setlocale("C")
print(tonumber("3,4"), tonumber("3.4"), 3.4)
