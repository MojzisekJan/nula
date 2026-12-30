-- A function called inside an expression or an assignment changes a variable that the same statement reads. The manual leaves the
-- order open, this is the one of the original.
do
  local t, i, old = {}, 1
  old = t
  local function f() t = {} i = 2 return 9 end
  t[i] = f() print(old[1], old[2], t[1], t[2])
  old = t i = 1
  t.x = f() print(old.x, t.x)
  old = t i = 1
  t[i + 0] = f() print(old[1], old[2], t[1], t[2])
  i = 1
  print(i, f(), i)
  i = 1
  print(i + f(), i .. "", i .. f() .. i)
  i = 1
  print(({i, f(), i})[1], i)
end
do
  local n = 1
  local function up(by) n = n + by return n end
  print(n + up(1), up(1) + n, n - up(1) * n, (n + 1) + up(1))
  print(n < up(1), n <= up(1), n == up(1), up(1) == n, n > up(-1), n ~= up(1))
  n = n + up(10) print(n)
  n = up(10) - n print(n)
  print(n +
    up(1) +
    n)
  print(-n + up(1), n // 1 + up(1), "a" .. n .. up(1) .. n)
  if n < up(5) then print("less") else print("not less") end
  local list = {10, 20, 30, 40, 50}
  n = 1
  print(list[n] + up(1), list[up(1)], list[n], ({up(1), n})[2])
end
do
  local t, i = {}, 1
  local function step() i = i + 1 return i end
  t[i], t[step()], t[i] = step(), i, step()
  for k = 1, 5 do io.write(tostring(t[k]), " ") end print(i)
  local a, old = {1}
  old = a
  local function new() a = {7} return 9 end
  i = 1
  a[i], i = new(), 2 print(old[1], a[1], i)
  a, a.x = {}, new() print(a.x)
  old = a
  a.x, a = 1, {} print(old.x, a.x)
  i = 1
  i, a[i] = i + 1, 20 print(i, a[1], a[2])
  local s = {}
  s.a, s.a = 1, 2 print(s.a)
  i, i = 5, 6 print(i)
end
do
  local s, t = 1, {1, 2, 3, 4}
  local function up() s = s + 1 return s end
  print(s + (s + up()), (s) + up(), ((s)) < up(), s .. up())
  for k, v in pairs({[s] = up()}) do print(k, v) end
  s = 1
  t[s], t[up()] = t[up()], t[s] print(t[1], t[2], t[3], t[4])
  local a <const>, b = s, up() print(a, b)
  print(s and up(), s or up(), not s == up(), s ~= up() and s)
end
do
  -- An upvalue is read before the call, a captured variable of the same function after it.
  local n = 1
  local function up() n = n + 10 return n end
  local function inner() return n + up() end
  print(inner(), n + up())
  local t = {}
  local function change() t = {} return 1 end
  local function assign() t.x = change() return t.x end
  local function index() t[1] = change() return t[1] end
  print(assign(), index())
end
-- a constant that does not decide leaves no instruction
local function f(...) return ... end
print(1 and f(1, 2), (nil or f(1, 2)), #{true and f(1, 2, 3)}, select("#", "a" and f(1, 2)), 1 and 2 and nil or false or 7, not (1 and nil), (1 and 2) + 3)
print(pcall(load("local x = 1\nx = 1 and nil +\n1", "=c"))) print(pcall(load("local t = 1 and x.y\n", "=c")))
for _, s in ipairs {"x = 1\nand\nnil\n+1", "x = nil\nor\nf\n(\n)", "local x <const> = 1\nand 2\ny = x", "return 1 and\nf(1,\n2)", "return nil\nor ..."} do
  local lines = {} for l in pairs(debug.getinfo(load(s, "=c"), "L").activelines) do lines[#lines + 1] = l end
  table.sort(lines) print(s:gsub("\n", " "), table.concat(lines, " "))
end
