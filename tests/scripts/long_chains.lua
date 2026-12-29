-- Long chains of operators and suffixes are no reason for deep recursion in the compiler.
local function check(name, link, first, count)
  local f, e = load((first or "return a") .. link:rep(count or 200000), "=c", "t", {a = 1})
  print(name, f and "compiled" or e)
  return f
end
for _, link in ipairs {" == a", " < a", " + a == a", " ~= 1", ".a", "[1]", "()", ":m()", "'s'", "{}", "[a](a).a"} do check(link, link) end
for _, link in ipairs {" or a", " and a", " or a == 1", " and a or a"} do check(link, link, nil, 20000) end
check("statement", "()", "a") check("target", ".a", "x = a") check("condition", " == a", "local x <const> = a")
print(load("if a" .. (" and a"):rep(20000) .. " then return 1 end", "=c", "t", {a = 1})(), load("while a" .. (" or a"):rep(20000) .. " do return 2 end", "=c", "t", {a = 1})())
-- and give the same values as short ones
local t = setmetatable({n = 0}, {__call = function(t, x) t.n = t.n + (x or 1) return t end})
t.t = t t[1] = t function t:m(x) t.n = t.n * 2 % 1000003 + x return t end
for _, n in ipairs {1, 15, 16, 17, 31, 32, 33, 34, 48, 49, 50, 1000} do
  local env = {t = t, f = function(...) return ... end, one = 1}
  local function run(source) return assert(load(source, "=c", "t", env))() end
  t.n = 1
  print(n, run("return t" .. (".t(2):m(3)[1]"):rep(n) .. ".n"), run("return one" .. (" == one"):rep(n)), run("return one" .. (" + 1 == one"):rep(n)),
    run("local a = 1 return f(3) * 2" .. (" - a + f(2) ~= 3"):rep(n)), run("local x, y = 5 y = x" .. (" == y == x"):rep(n) .. " return x, y"),
    run("return nil" .. (" or false"):rep(n) .. " or 7"), run("return 1" .. (" and one"):rep(n) .. " and 8"),
    run("local a, b = 1 b = a" .. (" and f(a) or b"):rep(n) .. " return b"), run("return 1 .. (one" .. (" == t.none"):rep(n) .. " and 'x' or 'y')"))
  local up = 2 print(assert(load("local up = ... local function g() return up end return up" .. (" + g() + up"):rep(n) .. ", g(" .. ("g(")
    :rep(n % 50) .. (")"):rep(n % 50) .. ")"))(up))
end
print(pcall(load("local a = {} return a" .. (".b"):rep(40))))
print(pcall(load("local a = 1 return a" .. (" == a"):rep(40) .. " < 2")))
-- chains inside the arguments of chains
do
  local parts, last = {}, {}
  for i = 1, 150 do parts[i] = "return_self" .. ("()"):rep(14) .. "(" last[i] = ")" end
  local env = {} env.return_self = function(x) return x or env.return_self end
  print(load("return " .. table.concat(parts) .. "7" .. table.concat(last), "=c", "t", env)())
end
