-- The signal of Ctrl+C: the running code gets the error "interrupted!", a second signal ends the program.
local program, input, outputs = arg[-1], os.tmpname(), os.tmpname()
local Signal = 'signal = io.popen("sleep 0.2; kill -INT $PPID") '
local function run(name, code, options)
  local f = io.open(input, "w") f:write((options and "" or Signal) .. code) f:close()
  local ok, how, status = os.execute(("'%s' %s < %s > %s 2>&1"):format(program, options or input, options and input or "/dev/null", outputs))
  f = io.open(outputs)
  local out = f:read("a"):gsub(program:gsub("%p", "%%%0"), "PROGRAM"):gsub("0x%x+", "ADDRESS"):gsub(input:gsub("%p", "%%%0"), "INPUT")
  f:close()
  if options then out = out:gsub("%d?>>? ", "") end      -- with readline the original prints no prompts here
  print("--- " .. name, how, status)
  print(out)
end

run("loop", "while true do end")
run("loop with work", "local n = 0 while true do n = n + 1 local t = {n} end")
run("numeric loop", "for i = 1, math.huge do end")
run("in functions", "local function f(n) if n == 0 then while true do end end return (f(n - 1)) end f(3)")
run("tail calls", "local function f() return f() end f()")
run("pcall", "print(pcall(function() while true do end end)) print('after')")
run("xpcall", "print(xpcall(function() while true do end end, function(m) return 'handled ' .. m end))")
run("metamethod", "local t = setmetatable({}, {__index = function() while true do end end}) print(t.x)")
run("callback", "table.sort({3, 2, 1}, function(a, b) while true do end end)")
run("closed variable", "local x <close> = setmetatable({}, {__close = function(_, e) print('closed', (e:match('interrupted!'))) end}) while true do end")
run("with a hook", "debug.sethook(function() end, '', 100) print(pcall(function() while true do end end)) print(debug.gethook())")
-- a coroutine goes on, the main thread is interrupted when it ends
run("coroutine", "local t = os.clock() local c = coroutine.create(function() while os.clock() - t < 0.5 do end print('went on') return 1 end) print(coroutine.resume(c)) print('never')")
run("reading", "local f = io.popen('sleep 1') f:read() print('never')")
run("twice", 'io.popen("sleep 0.4; kill -INT $PPID") while true do pcall(function() while true do end end) end')
run("interactive", Signal .. "while true do end\nprint('goes on')\n1 + 1\n" .. Signal .. "while true do end\n'again'\n", "-i")
os.remove(input) os.remove(outputs)
