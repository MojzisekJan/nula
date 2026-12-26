local bad = {"x =", "x = = 1", "for i = 1 do end", "if x then", "local 5 = 1", "x = 'abc", "x = \"abc\ndef\"", "x = [[abc", "--[[ abc",
  "goto nowhere", "break", "::a:: ::a::", "local x <const> = 1; x = 2", "local x <foo> = 1", "x = 1e", "x = 0x", "x = 3x", "x = '\\q'", "x = '\\300'",
  "x = '\\xZZ'", "x = '\\u{110000000}'", "x = '\\u123'", "return 1 2", "return return", "f(", "f(1", "a.b:c = 1", "a + 1", "(a) = 1", "x = }", "x = {1, 2",
  "function f(a, end", "function f(a b) end", "local function f.x() end", "x = function() ", "do goto l; local a; ::l:: print(a) end", "x = ...; function f() return ... end",
  "x = @", "x = 1 .. ", "x = ~", "for a.b in c do end", "for a, b do end", "while true", "repeat x = 1", "repeat local z until z; until", "x = a.1", "x = a:b", "x, y",
  "x = '\\", "if x then else elseif y then end", "\n\n\nx = = 2", "local a <close>, b <close> = 1, 2", "x = [=abc", "and", "x = 5 y = = 3", "é = 1", "x = '\\400'", "goto = 1",
  "for i = 1, 2, 3, 4 do end", "local function end", "x = not", "x = #", "f{", "f'", "a.b.c", "a[1", "a[1]", "::1::", "return;;", "local x = 1 local function f() x = 2 end; y = = 1"}
for i, s in ipairs(bad) do print(i, load(s)) end
print(load("x = = 1", "@file.lua")) print(load("x = = 1", "=name")) print(load("x = = 1", "line one\nline two"))
print(load("x = = 1", "a very long chunk name that does not fit in the space that there is for names in messages"))
