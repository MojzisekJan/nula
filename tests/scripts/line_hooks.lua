-- The lines that a hook sees.
local function trace(code, ...)
  local lines = {}
  local f = assert(load(code, "=code"))
  debug.sethook(function(event, line)
    lines[#lines + 1] = line
    if #lines > 200 then error("too many", 0) end
  end, "l")
  local ok, message = pcall(f, ...)
  debug.sethook()
  table.remove(lines, 1)      -- the first and the last line are of this function
  table.remove(lines)
  print(ok, message, table.concat(lines, " "))
end

for _, code in ipairs {
  "if\nmath.sin(1)\nthen\n a = 1\nelse\n a = 2\nend\n",
  "if\nnil\nthen\n a = 1\nelse\n a = 2\nend\n",
  "local x = ...\nif x\nthen\n a = 1\nelseif\nnot x\nthen\n a = 2\nend\n",
  "a = 1\nrepeat\n a = a + 1\nuntil a == 3\n",
  " do\n return\nend\n",
  "local a\na = 1\nwhile a <= 3 do\n a = a + 1\nend\n",
  "while math.sin(1) do\n if math.sin(1)\n then break\n end\nend\na = 1",
  "for i = 1, 3 do\n a = i\nend\n",
  "for i, v in pairs{'a', 'b'} do\n a = tostring(i) .. v\nend\n",
  "for i = 1, 4 do a = 1 end",
  "for i = 4, 1, -1 do a = 1 end a = 2",
  "for i = 1, 3 do end\na = 1",
  "for i = 1, 0 do a = 1 end\na = 1",
  "for _ in pairs{1, 2, 3} do a = 1 end",
  "for i = 1, 2 do for j = 1, 2 do a = j end end",
  "for i = 1, 2 do\n for j = 1, 2 do\n  a = j\n end\nend",
  "for i = 1, 3 do\n if i == 2 then\n  break\n end\n a = i\nend\na = 0",
  "local i = 0 while i < 3 do i = i + 1 end",
  "local i = 0 repeat i = i + 1 until i == 3",
  "local i = 0 while true do i = i + 1 if i == 3 then break end end",
  "local i = 0\nwhile true do\n i = i + 1\n if i == 3 then break end\nend",
  "local i = 0 ::top:: i = i + 1 if i < 3 then goto top end",
  "local i = 0\n::top::\ni = i + 1\nif i < 3 then\n goto top\nend\na = i",
  "for i = 1, 3 do\n if i == 2 then goto continue end\n a = i\n ::continue::\nend",
  "local function f(x)\n return x\nend\na = f(1)\na = f(\n2)\nlocal t = {\n f(1),\n b = f(2),\n [f(3)] = 1,\n 5}\nprint(#t)",
  "local a, b, c = 1,\n 2\na, b = b,\n a\nc = a\n+\nb\n",
  "local a <const> = 5\nlocal b = a\n\nlocal c = a + b\n",
  "local x <close> = setmetatable({}, {__close = function()\n a = 1\nend})\na = 2\n",
  "do\n local x <close> = setmetatable({}, {__close = function()\n  a = 1\n end})\n a = 2\nend\na = 3",
  "local s = 'a'\nlocal u\nu = s ..\n'b' ..\n'c'\nlocal t = {}\nt.x = 1\nt[1] = 3,\n4\n",
  "local t = {f = function(self, a)\n return a\nend}\nt:f(1)\nt\n:f(\n2)\nreturn t.f(t,\n3)",
  "a = 3 > 4 and 1 or\n2\na = nil and\n1\na = not\na\na = a <\n'2'\nif a and\nnot b then\n b = nil\nend",
  "local function g(n)\n if n == 0 then return 0 end\n return g(n - 1)\nend\ng(2)",
  "local function f() end f() f() a = 1",
  "local function f() end\nf()\nf()\na = 1",
  "\n\nlocal t = {1, 2,\n3, 4, 5, 6, 7, 8, 9,\n10}\nlocal u = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10}\n",
  "local up = 1\nlocal function f()\n up = up + 1\n return up\nend\nf()\nup = 3\n",
  "a = (function(...)\n return ...\nend)(1,\n2)\nlocal x, y = ...\n",
  "local x = 1\nlocal f = function() return x end\nx = nil\nlocal y\ny = f()",
  "local co = coroutine.wrap(function()\n coroutine.yield(1)\n a = 2\nend)\nco()\nco()",
  "a = 1\nlocal b = nil + 1\na = 2",
} do trace(code) trace(code, 1) end

-- the hook in tracebacks, and the locals of the function that it interrupts
do
  local function hook(event, line)
    print(event, line, debug.getinfo(1).namewhat, (debug.traceback():match("\n(.-)\n")), (debug.getlocal(2, 1)))
  end
  debug.sethook(hook, "l")
  local a = 0
  a = 1
  debug.sethook()
end

-- the names of functions that the interpreter calls
do
  local name, what
  setmetatable({}, {__gc = function()
    local info = debug.getinfo(1)
    name, what = info.name, info.namewhat
  end})
  repeat collectgarbage() until name
  print(name, what)
end
for _, code in ipairs {"return math.sin('a')", "local s = math.sin return s('a')", "return ('x'):rep({})", "getmetatable(io.stdin).__gc()",
  "return getmetatable(io.stdin).__close()", "return 'a' .. 'b' ..\nnil .. 'c'"} do
  local f = load(code, "=code")
  print(pcall(f))
  print(select(2, xpcall(f, debug.traceback)))
end
