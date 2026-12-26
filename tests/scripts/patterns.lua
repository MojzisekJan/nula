local function show(...) print(select("#", ...), ...) end
local function try(f, ...) print(select(2, pcall(f, ...))) end
show(("hello world"):find("o w")); show(("hello"):find("l")); show(("hello"):find("l", 4)); show(("hello"):find("l", 5)); show(("hello"):find("xyz")); show((""):find("")); show((""):find("", 1)); show((""):find("", 2)); show(("abc"):find("", 10)); show(("abc"):find("b", -1)); show(("abc"):find("b", -2))
show(("a.b"):find(".", 1, true)); show(("a.b"):find("%.")); show(("a+b"):find("+", 1, true)); show(("abc"):find("(b)(c)")); show(("abc"):find("()b()")); show(("a\0b"):find("\0")); show(("a\0b"):find("%z")); show(("aXb"):find("%u"))
show(("key = value"):match("^(%w+)%s*=%s*(%w+)$")); show(("  trim  "):match("^%s*(.-)%s*$")); show(("2024-01-02"):match("(%d+)-(%d+)-(%d+)")); show(("abc"):match("b")); show(("abc"):match("x")); show(("abc"):match("^b")); show(("abc"):match("^b", 2)); show(("hello"):match(".-(l+)(.*)"))
show(("f(a(b)c)d"):match("%b()")); show(("f(a(b)c"):match("%b()")); show(("THE (quick) fox"):find("%((%a+)%)")); show(("THE (quick) fox"):gsub("%f[%a]%a+", string.lower)); show(("a,b,,c"):gsub(",", ";", 2)); show(("hello"):gsub("", "-")); show(("abc"):gsub("%w", "%0%0")); show(("abc"):gsub("(a)(b)", "%2%1")); show(("abc"):gsub("b", "%%"))
show(("hello world"):gsub("o", {o = "0"})); show(("hello world"):gsub("%w+", {hello = "HI", world = false})); show(("abc"):gsub("%w", function(c) if c == "b" then return nil end return c .. c end)); show(("abc"):gsub("(%w)(%w)", function(...) return select("#", ...) end)); show(("abc"):gsub("b", 5)); show(("x=1, y=2"):gsub("(%w)=(%w)", "%2=%1")); show(("abc"):gsub("^a", "x")); show(("aaa"):gsub("^a", "x")); show(("abc"):gsub("$", "!"))
show(("$name is $age"):gsub("%$(%w+)", setmetatable({}, {__index = function(_, k) return "<" .. k .. ">" end})))
show(("abc"):gsub("()", "%1")); show(("aaaa"):gsub("a", "b", 0)); show(("aaaa"):gsub("a", "b", -1)); show(("aaaa"):gsub("a*", "x")); show(("baaac"):gsub("a*", "x")); show(("a b c"):gsub(" ", ""))
for k, v in ("a=1, b=2"):gmatch("(%w+)=(%w+)") do print(k, v) end
for w in ("one two  three"):gmatch("%a+") do print(w) end
for p in ("abc"):gmatch("()") do print(p) end
for w in ("abcabc"):gmatch("a", 3) do print(w) end
for w in ("abc"):gmatch("") do print("[" .. w .. "]") end
for w in ("abc"):gmatch("b", 10) do print("never") end
print(#("x"):rep(1000):match(".*")); print(("[[x]]"):match("%[%[(.-)%]%]"), ("a-b"):match("[a%-]+"), ("a-b"):match("[%a-]+"), ("]"):match("[]]"), ("^"):match("[%^]"), ("a^"):match("[a^]+"), ("5"):match("[^%D]"), ("é"):match("[\xc3][\xa9]"))
for _, class in ipairs{"a", "c", "d", "g", "l", "p", "s", "u", "w", "x", "A", "C", "D", "G", "L", "P", "S", "U", "W", "X"} do
  local n = 0
  for c = 0, 255 do if string.char(c):find("%" .. class) then n = n + 1 end end
  print(class, n)
end
print(("aab"):match("^(a-)b"), ("aab"):match("a?b"), ("aaab"):match("a+"), ("x"):match("a?x"), ("abab"):match("(ab)%1"), ("abac"):match("(a)b%1c"))
for _, p in ipairs{"(", ")", "[a", "[", "[^", "%", "a%", "%b", "%bx", "%f", "%fa", "(()", "%1", "(a)%2", "[a-", "[]", "[%", "[%a", "((a)", ("(a)"):rep(33), ".-(", "(a", "%0"} do print(p:sub(1, 10), pcall(string.find, "abc", p)) end
try(string.gsub, "abc", "b", "%2"); try(string.gsub, "abc", "b", "%x"); try(string.gsub, "abc", "b", "%"); try(string.gsub, "abc", "b"); try(string.gsub, "abc", "b", true); try(string.gsub, "abc", "b", function() return {} end); try(string.gsub, "abc", "b", {b = true}); try(string.gsub, "abc", "(b", "x"); try(string.find, "a"); try(string.match, nil, "x"); try(string.gmatch, "a"); try(string.gsub, "abc", "(b)", "%9")
try(string.gsub, "abc", "b", function() error("inside") end); try(string.gsub, "abc", "b", function() error({}) end == nil)
print(#(("a"):rep(300000)):match(".-b?$")); print(pcall(string.match, ("x"):rep(300), ("x?"):rep(300)))
