-- The options of the program and its interactive mode. The script starts the interpreter again, which gets its input from a file.
local program, input, outputs = arg[-1], os.tmpname(), os.tmpname()
local function write(text) local f = io.open(input, "w") f:write(text) f:close() end
local function run(arguments, text, environment, noList)
  write(text or "")
  local ok, how, code = os.execute(("%s '%s' %s < %s > %s 2>&1"):format(environment or "", program, arguments, input, outputs))
  local f = io.open(outputs)
  local out = f:read("a"):gsub(program:gsub("%p", "%%%0"), "PROGRAM"):gsub("0x%x+", "ADDRESS"):gsub(input:gsub("%p", "%%%0"), "INPUT")
  f:close()
  if arguments:find("-i", 1, true) then out = out:gsub("%d?>>? ", "") end      -- with readline the original prints no prompts here
  if noList then out = out:gsub("\n\t[^\n]*", "") end
  print((("--- %s %s: %s %s"):format(environment or "", arguments, how, code):gsub(input:gsub("%p", "%%%0"), "INPUT")))
  print(out)
end

run("-v") run("-e 'print(1)'") run("-e'print(1)' -e 'print(2, ...)' ") run("-e") run("-l") run("-e -v") run("-x") run("-vv") run("-i1") run("--x") run("-W1") run("-E1")
run("-e 'x = = 1'") run("-e 'error(\"text\")'") run("-e 'error({})'") run("-e 'error(nil)'") run("-e 'error(12)' -e 'print(2)'")
run("-e 'error(setmetatable({}, {__tostring = function() return \"from __tostring\" end}))'")
run("-e 'error(setmetatable({}, {__tostring = function() return 1 end}))'")
run("-e 'error(setmetatable({}, {__tostring = function() error(\"inside\") end}))'", nil, nil, true)       -- the list of calls is another one
run("-", "print('stdin', ...) print(arg[0], #arg, arg[1])") run("- a b", "print('stdin', ...) print(arg[0], #arg, arg[2], arg[-1] ~= nil, arg[-2])")
run("", "print('no option', ...)") run("", "error('in stdin')") run("--", "print('two dashes')") run("-- /does/not/exist") run("/does/not/exist") run("''")
run("-e 'arg = 1' -", "print(1)") run("-e 'arg = {5, 6, 7}' - a", "print(...)")
run("-e 'arg = nil' /does/not/exist") run("-e 'arg = nil' -", "x = = 1") run("-e 'arg = setmetatable({5, 6, 7}, {__len = function() return 2 end})' -", "print(...)")
run("-e 'setmetatable(arg, {__len = function() error(\"in __len\") end})' -", "print(1)") run("-e 'setmetatable(arg, {__len = function() return \"x\" end})' -", "print(1)") run("-e 'require = nil' -l string")
run("-l string -e 'print(string)'") run("-l s=string -e 'print(s == string)'") run("-l string-x") run("-lutf8 -e 'print(utf8.char(65))'") run("-l does.not.exist", nil, "LUA_PATH='?.none' LUA_CPATH='?.none'")
run("-W -e 'warn(\"a\", \"b\") warn(\"@off\") warn(\"c\") warn(\"@on\") warn(\"d\") warn(\"@unknown\") warn()'") run("-e 'warn(\"not shown\") warn(\"@on\") warn(\"shown\") warn(\"@\", \"on\") warn(\"\")'")
run("-e 'warn(\"@on\") setmetatable({}, {__gc = function() error(\"in a finalizer\") end})'") run("-e 'warn(\"@on\") setmetatable({}, {__gc = function() error({}) end})'")

run("-e 'print(2)'", nil, "LUA_INIT='print(1)'") run("-e 'print(2)'", nil, "LUA_INIT_5_4='print(3)' LUA_INIT='print(1)'") run("-E -e 'print(2)'", nil, "LUA_INIT='print(1)'")
run("-v", nil, "LUA_INIT='error(1)'") run("-v", nil, "LUA_INIT='x ='") run("-v", nil, "LUA_INIT='@/does/not/exist'") run("-e 'print(x)'", "x = 'from a file'", "LUA_INIT=@" .. input)
run("-e 'print(package.path) print(package.cpath)'", nil, "LUA_PATH='a;;b' LUA_CPATH=';;'") run("-e 'print(package.path) print(package.cpath)'", nil, "LUA_PATH_5_4='x' LUA_PATH='a;;b' LUA_CPATH='a;;'")
run("-E -e 'print(package.path == \"a\")'", nil, "LUA_PATH=a")

run("-i", "1 + 1\n=2, 3\nx = 5\nx\nfor i = 1, 2 do\nprint(i)\nend\nlocal y = 1\ny\nf(\n)\nx =\n\n= =\nerror('text')\nerror({})\nnil\n'a', nil, nil\nreturn 1, 2\n(function() end)()\n[[a\nb]]\n1 2\nprint(")
run("-i -e 'print(1)'", "x = 1\nx") run("-i", "_PROMPT = '1> '\n_PROMPT2 = setmetatable({}, {__tostring = function() return '2> ' end})\nprint(\n1)\n_PROMPT = nil\n1\n")
run("-i", "print = nil\n1\nprint = function() error('in print') end\n1\nprint = 5\n1\n") run("-i", "os.exit(3)") run("-i", "os.exit(true, true)") run("-i /does/not/exist", "1") run("-i -v", "table.unpack({}, 1, 1000000)\n2")
run("-i", "print = function() error({}) end\n1")
-- what waits in the buffer of the output comes after messages, except that `print` leaves nothing there
run("-e 'io.write(1) error(2)'") run("-e 'print(1) io.write(2) io.stderr:write(3) print(4)'") run("-e 'io.write(1) os.execute(\"echo 2\") print(3)'") run("-e 'io.write(1) warn(\"@on\") warn(\"w\") io.write(2)'")
run("-", "debug.debug()\nprint('in debug.debug')\nx y\nerror('text')\nerror({})\nlocal a = 1\ncont\nprint('after')") run("-", "debug.debug()")
run("-e 'local t = setmetatable({}, {__close = function() print(\"closed\") end}) local x <close> = t os.exit(5, true)'") run("-e 'os.exit(false)'") run("-e 'os.exit(260)'")
run("-e 'io.stdout:setvbuf(\"full\") io.write(\"kept until the end\") os.exit(true)'") run("-e 'coroutine.wrap(function() os.exit(4, true) end)()'")
run("-e 'io.write(\"a\") io.stderr:write(\"b\") print(io.read(\"n\", \"l\", \"L\", 2, \"a\"))'", " 12 x\nline\nrest of it") run("-e 'for l in io.lines() do io.write(l, \"|\") end print(io.read())'", "1\n2\n\n3")
run("-e 'print(loadfile()) print(dofile())'", "return ...") run("-e 'print(pcall(dofile))'", "return 1 +") run("-e 'print(load(io.lines(nil, \"L\")))'", "x = 1\ny = ")
os.remove(input) os.remove(outputs)
