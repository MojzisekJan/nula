-- The line and the name in messages about code on several lines.
local function e(s) print(select(2, pcall(load(s, "=c")))) end
for _, s in ipairs {
"local a\n for i=1,'a' do \n print(i) \n end", "\n local a \n for k,v in 3 \n do \n print(k) \n end", "\n\n for k,v in \n 3 \n do \n print(k) \n end",
"function a.x.y ()\na=a+1\nend", "a = \na\n+\n{}", "a = \n3\n+\n(\n4\n/\nprint)", "a = \nprint\n+\n(\n4\n/\n7)", "a\n=\n-\n\nprint\n;", "a\n(\n23)\n",
"local a = {x = 13}\na\n.\nx\n(\n23\n)", "local a = {x = 13}\na\n.\nx\n(\n23 + a\n)", "a.b.c\n= 1", "local t = {}\nt.x\n.y\n.z = 1", "local t\nt\n.x = 1", "local t\nt\n[1]\n= \n2", "local t = {}\nt[nil]\n= 2",
"local t = {[1]\n= 1,\n[nil] = 2}", "local t\nreturn #\nt", "local t\nreturn -\nt", "local a, b\nreturn a <\nb", "local a, b\nreturn a\n<\nb", "local a, b\nreturn a ..\nb", "local a, b\nreturn a ..\n'x' ..\nb", "local s = 'a'\nlocal n\ns = s ..\nn", "local s = 'a'\nlocal n\ns = s ..\n'b'\n..\nn",
"local x <close> =\n3", "local function f() local x <close> = setmetatable({}, {__close = function() error('x') end})\nreturn 1\nend\nreturn f()", "for i = 1, 2,\n0 do end", "for i = 1,\n{} do end", "goto x\ndo ::y:: end\n::x:: local t\nif t.x\nthen end",
"local t\nwhile\nt.x do end", "local t\nrepeat\nlocal z\nuntil t\n.x", "local t\nif not\nt.x\nthen end", "local t\nreturn {\nt\n.x}", "local t\nreturn f(\nt\n.x)", "local t\nt:\nf()", "local t = {}\nt\n:f\n()", "local t = {}\nt.f\n()", "return (nil)\n()", "x = 1 ; x\n()", "error(\n'm'\n)", "local a = 1 & 1.5\n", "local a = 2\nlocal b = a &\n1.5", "local a = 1\nlocal b = a //\n0", "return math.floor(\n{}\n)", "string.rep\n()",
"local t = setmetatable({}, {__index = function(t, k) error(k) end})\nlocal x = 1\n  + t.y", "local t = setmetatable({}, {__newindex = function(t, k) error(k) end})\nt.x,\nt.y = 1,\n2",
"local a, b, c = {}\na.x, b\n.x, c = 1,\n2", "local t = {}\nt.x =\n1\nt.y.z =\nt.x",
"local t = {1, 2}\nfor k in next, t do\n t = nil\n error(k)\nend", "local n = 0\nfor k in function()\n n = n + 1\n if n == 2 then error('x', 2) end\n return n\nend do\n n = n + 0\n end"} do e(s) end
