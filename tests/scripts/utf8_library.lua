local function show(...) print(select("#", ...), ...) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
local s = "aé€😀z"
print(utf8.char(), utf8.char(97, 233, 8364, 128512, 122) == s, #utf8.char(0x7FFFFFFF), utf8.char(0) == "\0"); print(utf8.len(s), utf8.len(""), utf8.len(s, 2), utf8.len(s, 2, 3), utf8.len(s, -1)); show(utf8.len("a\xff")); show(utf8.len("\xc0\x80")); show(utf8.len("\xed\xa0\x80")); show(utf8.len("\xed\xa0\x80", 1, -1, true)); show(utf8.len(s, 3))
show(utf8.codepoint(s, 1, -1)); show(utf8.codepoint(s)); show(utf8.codepoint(s, 2)); show(utf8.codepoint(s, 5, 4))
for p, c in utf8.codes(s) do print(p, c) end
for i = -5, 6 do print(i, utf8.offset(s, i)) end
print(utf8.offset(s, 0, 3), utf8.offset(s, 0, 5), utf8.offset(s, 2, 4), utf8.offset(s, 1, #s + 1), utf8.offset("", 1), utf8.offset("", 0), utf8.offset("", -1))
for c in s:gmatch(utf8.charpattern) do print(#c, c) end
print(#utf8.charpattern)
try(utf8.len, s, 20); try(utf8.len, s, 1, 20); try(utf8.codepoint, s, 3); try(utf8.codepoint, s, 1, 30); try(utf8.codepoint, s, 0); try(utf8.char, -1); try(utf8.char, 1 << 31); try(utf8.char, "x"); try(utf8.offset, s, 1, 3); try(utf8.offset, s, 1, 30); try(utf8.offset, s); try(utf8.codes)
for _, bad in ipairs{"ab\xff", "\xe4", "\x80", "a\xf4\x90\x80\x80", "\xf8\x88\x80\x80\x80"} do print(pcall(function() for p, c in utf8.codes(bad) do print(p, c) end end)); print(pcall(function() for p, c in utf8.codes(bad, true) do print(p, c) end end)) end
print("\u{48}\u{20AC}\u{7FFFFFFF}" == utf8.char(0x48, 0x20AC, 0x7FFFFFFF))
