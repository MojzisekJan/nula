local name = os.tmpname()
local function plain(...) return (string.gsub(table.concat({...}, " "), name, "FILE", nil)) end
local function show(...)
  local t = table.pack(...)
  for i = 1, t.n do t[i] = tostring(t[i]):gsub("0x%x+", "0x"):gsub(name:gsub("%p", "%%%0"), "FILE") end
  print(table.concat(t, "\t"))
end
local f = assert(io.open(name, "w"))
show(io.type(f), io.type(io.stdout), io.type(1), f)
show(f:write("line 1\n", 2, " ", 3.5, "\n", "\n", "last") == f)
show(f:seek(), f:seek("set", 2), f:seek("cur", 3), f:seek("end"))
show(f:close(), io.type(f), f)
show(pcall(f.write, f, "x"))
show(pcall(f.close, f))

for l in io.lines(name) do show(l) end
for l in io.lines(name, "L") do show(l) end
for a, b in io.lines(name, 1, 2) do show(a, b) break end
f = io.open(name)
show(f:read("l", "n", "n", "l", "L", "a", "a", "l"))
show(f:read(0), f:read("a"), f:read("n"))
show(f:write("x"))
f:seek("set")
show(f:read(3), f:read(0), f:read(100))
f:close()
show(io.open("/does/not/exist"))
for _, mode in ipairs {"rw", "", "x", "r+bb", "w+x", "+r"} do show(mode, pcall(io.open, name, mode)) end
show(pcall(io.lines, "/does/not/exist"))
show(pcall(io.lines, name, "x"))

-- numbers
f = io.open(name, "w")
f:write("0x1F -12 1.5e3 .5 0x.8p1 99999999999999999999 +7 nan 12a")
f:close()
f = io.open(name)
show(f:read("n", "n", "n", "n", "n", "n", "n"))
show(f:read("n"))
show(f:read("a"))
f:close()

-- append and update
f = io.open(name, "w"); f:write("abc"); f:close()
f = io.open(name, "a"); f:write("def"); f:close()
f = io.open(name, "r+"); f:write("X"); f:seek("set", 0); show(f:read("a")); f:close()
f = io.open(name, "rb"); show(f:read(2)); f:close()

-- the default files
local old = io.output()
io.output(name)
io.write("one\ntwo\nthree")
show(io.output() ~= old)
io.close()
io.output(old)
io.input(name)
show(io.read(), io.read("L"), io.read("a"), io.read("l"))
io.close(io.input())
show(pcall(io.read))
io.input(io.stdin)

-- buffers, a closed variable, files that nobody closed
do
  local g <close> = io.open(name, "w")
  show(g:setvbuf("full", 1024), g:setvbuf("no"), g:setvbuf("line"))
  g:write("text")
end
show(io.open(name):read("a"))
f = io.lines(name)
show(f(), f())
show(pcall(f))
local tmp = io.tmpfile()
tmp:write("temporary"); tmp:seek("set"); show(tmp:read("a")); tmp:close()

-- programs
local p = io.popen("echo hello; exit 3")
show(p:read("a"), p:close())
p = io.popen("cat > " .. name, "w")
p:write("through a pipe"); show(p:close())
show(io.open(name):read("a"))
show(pcall(io.popen, "x", "rw"))

show(os.rename(name, name .. ".2"), io.open(name))
show(os.remove(name .. ".2"))
show(os.remove(name))
io.input("/dev/null")
for _, bad in ipairs {function() io.stdout:seek("x") end, function() io.stdout:setvbuf("x") end,
    function() io.stdout.x() end, function() io.type() end, function() io.close(1) end, function() io.read(1, {}) end} do
  show(pcall(bad))
end
show(getmetatable(io.stdout).__name, io.stdout.x)
io.stderr:write("to stderr\n")

-- a float with the value of an integer is written without ".0"
io.write(1.0, " ", -0.0, " ", 2^53, " ", 1e15, " ", 1e100, " ", 2.5, " ", 1/0, " ", 3, " ", 1.0 .. "", "\n")
io.stdout:write(1.0, "\n")
-- the file counts as an argument of the iterator
do
  local name = os.tmpname()
  local f = io.open(name, "w") f:write("1 2\nx\n") f:close()
  print(pcall(io.lines(name, "x"))) print(pcall(io.lines(name, "n", "l", "?"))) print(pcall(io.lines(name, "l", {})))
  for a, b in io.lines(name, "n", 1) do print(a, b) end
  os.remove(name)
end
-- a mode ends at a zero byte
do
  local name = os.tmpname()
  print(io.type(io.open(name, "r\0")), io.type(io.open(name, "rb\0x")), pcall(io.open, name, "\0r")) print(pcall(io.open, name, "rx\0"))
  print(io.popen("echo out", "r\0w"):read("a"), pcall(io.popen, "true", "x\0"))
  os.remove(name)
end
