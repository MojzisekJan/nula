#!/bin/sh
set -eu
lua=$(realpath "${1:-bin/lua}")
ref=$(realpath "${LUA_REFERENCE:-$lua}")
bench=$(realpath "$(dirname "$0")/bench")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
fail() { echo "unexpected success: $*" >&2; exit 1; }
reject() { if "$@" >log 2>&1; then fail "$@"; fi; }

# Native compilation without any companion library, even at link time.
cp "$lua" ./compiler
for f in "$bench"/*.lua; do
  name=$(basename "$f" .lua)
  ./compiler compile "$bench/$name.lua" -o "$name"
  "$ref" "$bench/$name.lua" > expected
  "./$name" > actual
  cmp expected actual
  if nm "$name" | grep -Eq 'nula_|nulaRun|nulaDispatch|NimMain|luaL?_'; then fail "runtime in $name"; fi
done
./compiler compile --emit-leng "$bench/sieve.lua" -o sieve.c.nif
grep -q '(call alloc.0 2000000 1)' sieve.c.nif
grep -q '(call release.0' sieve.c.nif
if grep -E 'NimMain|nulaRun|nulaDispatch|nula_op' sieve.c.nif; then fail 'runtime in IR'; fi

cat > tables.lua <<'LUA'
local p = {1.5, 2.5, 3.5}
local q = {name = "point", x = 1, y = 2.5, items = p}
q.x = q.x + 5
q.y = q.y * 2
q.items[1] = q.y
local sum = 0.0
for i = 1, #p do sum = sum + p[i] end
print(q.name, q.x, q.y, #q.items, p[1], sum)

local function square(x)
  local r = {a = x, b = x}
  return r.a * r.b
end
print(square(3), square(4.5))
local function twice(x)
  local v = {x, x}
  local r = {items = v, extra = x}
  return r.items[1] + r.items[2]
end
print(twice(3),twice(1.75))


local n = 100
local dense = {}
for i = 1, n do dense[i] = i * 2 end
for i = 1, #dense do dense[i] = dense[i] + 1 end
print(dense[1], dense[n], #dense)

local v = {}
for i = 1, 257 do table.insert(v, i + 0.25) end
for i, x in ipairs(v) do sum = sum + v[i] + x end
for i = 3, #v, 7 do sum = sum + v[i] end
while #v > 0 do sum = sum + table.remove(v) end
print(#v, sum)

local sparse = {}
sparse[1] = 0
sparse[3] = 10
sparse[3] = 11
local total = 0
for k, x in pairs(sparse) do total = total + k + x end
for i, x in ipairs(sparse) do print(i, x) end
for i = 1, 4 do
  local a = {}
  a[i * 3] = i
  for k, x in pairs(a) do print(k, x) end
  for k, x in ipairs(a) do print(k, x) end
end
local mixed = {}
for i = 1, 8 do mixed[i * 4] = i mixed[i * 3] = i * 2 end
for k, x in pairs(mixed) do total = total + k + x end
print(total)
LUA
./compiler compile --emit-leng tables.lua
grep -q '(object .*slot' tables.c.nif
grep -q '(array (f 64) 3)' tables.c.nif
grep -q '(call grow.0' tables.c.nif
./compiler compile --emit-leng "$bench/inserts.lua" -o inserts.c.nif
grep -q '(call alloc.0 20000 1)' inserts.c.nif

cat > specialize.lua <<'LUA'
local function add(a,b) return a+b end
print(add(1,2), add(4,5), add(1.0,2.0), add(1,2.5))
LUA
./compiler compile --emit-leng specialize.lua
test "$(grep -c '(proc :fn[.]' specialize.c.nif)" = 3

cat > captures.lua <<'LUA'
local function accumulate(x)
  local n = x
  return function(step)
    n = n + step
    return n
  end
end
local a, b = accumulate(1), accumulate(9)
local c = accumulate(0.5)
print(a(2), b(3), a(4), c(1.5), c(2), b(5))
local n = 0
local function bump(k) n = n + k return n end
local function test() return n + bump(1) end
local function pair(x,y) return x*10+y end
print(test(), n)
n = 0
print(n, bump(1), n, n + bump(2), n)
print(pair(n, bump(3)), n, (n) + bump(1), n*2 + bump(1))
if n == bump(1) then print("yes") else print("no") end
local function update(x)
  if x < 0 then return end
  n = n + x
end
update(-1)
update(3)
local function identity(s) return s end
print(identity("100%"), n)
LUA

cat > tail.lua <<'LUA'
local function swap(n,a,b)
  if n > 0 then return swap(n-1,b,a) end
  return a
end
local function fact(n)
  if n > 1 then return n * fact(n-1) else return 1 end
end
print(swap(5000001,10,20), fact(10))
LUA
./compiler compile --emit-leng tail.lua
grep -q '(jmp recur[.]' tail.c.nif
cat > targets.lua <<'LUA'
local x, y = 1, 2
x, x = 10, 20
print(x)
x, y, x = y, x, 7
print(x, y)
local zero = 0.0
local nan = zero / zero
print(nan, -nan, -(-nan), -zero, -(-zero), -1.5)
LUA
for name in specialize captures tail tables targets; do
  ./compiler compile "$name.lua"
  "$lua" "$name.lua" > expected
  "./$name" > actual
  cmp expected actual
done

# Errors in programs without the general runtime.
echo 'local function f(n) return 100 // n end print(f(5)) print(f(0))' > divide.lua
printf 'print("before")\nlocal function f(n)\n  return 100 %% n end\nprint(f(0))' > remainder.lua
echo 'local s = 0 print(1) for i = 1, 5, s do print(i) end' > step.lua
for name in divide remainder step; do
  ./compiler compile --static-only "$name.lua"
  if "$ref" "$name.lua" > expected 2> message; then fail "$name.lua"; fi
  if "./$name" > actual 2> log; then fail "$name"; fi
  cmp expected actual
  # Without the name of the program.
  test "$(head -n 1 message | sed 's/^[^:]*: //')" = "$(sed 's/^[^:]*: //' log)"
done

cat > deep.lua <<'LUA'
print("before")
local function f(n) if n < 0 then return 0 end return f(n + 1) + f(n + 2) end
print(f(1))
LUA
cat > sum.lua <<'LUA'
local function f(n, d) if n < 1 then return 0 end return f(n - 1, d) + f(n - d, d) end
print(f(150000, 150000))
LUA
./compiler compile --static-only --fast-build sum.lua
test "$(./sum)" = 0
./compiler compile --static-only deep.lua
if ./deep > actual 2> log; then fail deep; else test $? = 1; fi
test "$(cat actual)" = before
grep -q 'deep.lua: stack overflow' log

cat > edge.lua <<'LUA'
#!/usr/bin/env lua
local a, b = 0, 0
for i = 13, -2, -3 do
  if i >= 4 then a = a+i elseif i == 1 then b = b-1 else b = b+4 end
end
print(a,b)
repeat a=a-1 until a <= 0
while a < 10 do a=a+1 if a > 4 then break end end
print(a)
for i=-11,12 do
  for j=-4,4 do
    if j ~= 0 then print(i//j, i%j, i << j, i >> j, ~i, i & j, i | j, i ~ j) end
  end
end
local m=0x8000000000000000
print(m//-1,m%-1,m>>-1,m<<-65,m>>64,7<<m)
for i=0x7ffffffffffffffe,0x7fffffffffffffff,2 do print(i) end
for i=m+1,m,-2 do print(i) end
print(1.0, -0.0, 0.1, 1/2, 1.25, 1e-300, "", "100% done", "x\0y")
LUA
"$lua" edge.lua > expected
mkdir 'space dir'
mv edge.lua 'space dir/$name.lua'
LUA_INIT='error("unexpected init")' ./compiler compile 'space dir/$name.lua'
mv 'space dir/$name.lua' compile
'space dir/$name' > actual
cmp expected actual
"$lua" -- compile > actual
cmp expected actual

# Exercise the general path independently of tests/bench.
cat > dynamic.lua <<'LUA'
local function pair(x)
  local function change(n) x = x + n return x end
  return change, function() return x end
end
local f, g = pair(3)
local h, k = pair(50)
print(f(1), h(4), g(), k(), f(-2), g())
local t = {name="left", [0]=false, [100]=2, [1.0]=1}
t.self = t
t[100] = nil
for i = 1, 150 do t[i] = i end
print(t[0], t.self.name, t[1], #t, t[100])
local function values(...) return nil, ..., select("#", ...), ... end
print(values(1,nil,4))
local function forward(...) return ... end
print(select("#",forward()),select("#",(forward())))
local function protect(x) if x then error({value=7}) end return x,3 end
print(pcall(protect,false))
print(xpcall(protect,function(e) return e.value end,true))
local a, b = {}, {}
setmetatable(a,{__newindex=function(t,i,v) b[i]=v end, __index=b})
a[1],a[2]=forward(4,5)
print(a[1],a[2], "0042"+2, "2.5"+4)
local s = string.char(0,255,1).."\0x"
print(#s, s:byte(1,-1))
print(s:sub(1,2)==string.char(0,255), s:find("\0x",1,true))
print(("a1 b2"):gsub("(%a)(%d)", "%2%1"))
do
  local t = setmetatable({}, {__len=function() return math.maxinteger end})
  table.insert(t, "wrapped")
  assert(t[math.mininteger] == "wrapped")
  local function address(s) return string.format("%p",s) end
  local x,y = string.rep("a",40),string.rep("aa",20)
  local first = address(x)
  x = nil
  collectgarbage()
  assert(first == address(y))
  local z = string.rep("b",41)
  assert(address(z) ~= address(string.rep("b",41)))
  local r,n = z:gsub(".",function() return false end)
  assert(n == 41 and address(z) == address(r))
  assert((("abc"):gsub(".",{a="A",c="C"})) == "AbC")
end
print(utf8.len("aλ"),utf8.offset("aλ",-1),utf8.codepoint("aλ",1,-1))
local co=coroutine.create(function(a,b)
  local i,j=coroutine.yield(a+b,a-b)
  return i*j,a,b
end)
print(coroutine.resume(co,7,5))
print(coroutine.resume(co,2,3))
local pause = coroutine.yield
local function indirect(x)
  local v = pause(x+1)
  return v*2
end
local nested = coroutine.wrap(function(x) return indirect(x) end)
print(nested(7),nested(10))
local seq = coroutine.wrap(function(lo,hi)
  for i=lo,hi do
    if i%2 == 0 then coroutine.yield(i,i+1) end
    coroutine.yield(-i)
  end
  return "done"
end)
print(seq(1,4))
for i=1,6 do print(seq()) end
local m={__index={answer=42}}
local obj=setmetatable({},m)
print(obj.answer)
m.__index=function(x,k) return k end
print(obj.answer)
local mixed = {}
for i=1,100 do mixed["key"..i]=i mixed[i]=i+1 end
print(mixed.key13,mixed[99],#mixed)
local growing = "seed"
for i=1,130 do growing = growing .. i end
print(#growing)
local kept = "unchanged"
local alias = kept
for i=1,5 do kept = kept .. i end
print(alias,kept)
local function wrap(x) return setmetatable({x=x},{__concat=function(a,b) return a.x .. b end}) end
print("a" .. 3 .. wrap("b") .. "c" .. 2)
print(table.concat({"x","y","z"},"-"), table.concat({1,2.0,3},":"))
print(0x7fffffffffffffff+1, 0x8000000000000000, "0xff"+1)
local function write(...)
  local name=os.tmpname()
  local out=assert(io.open(name,"wb"))
  out:write(...)
  out:close()
  local inp=assert(io.open(name,"rb"))
  local data=inp:read("a")
  inp:close()
  os.remove(name)
  print(#data,data:byte(1,-1))
end
write("a\0",2.0,"\n")
LUA
./compiler compile --emit-leng dynamic.lua
grep -q '(proc :body[.]' dynamic.c.nif
./compiler compile dynamic.lua
"$ref" dynamic.lua > expected
./dynamic > actual
cmp expected actual

# Bundle transitive modules from a separate search root. Nothing in a
# module should run while compiling, and files can be absent at run time.
mkdir -p lib/a
cat > lib/a/init.lua <<'LUA'
local name = ...
local b = require "b"
loads = (loads or 0) + 1
return {value = name .. b}
LUA
echo 'return "!"' > lib/b.lua
echo 'return message, ...' > env.lua
cat > native.lua <<'LUA'
local a = require "a"
assert(a == require("a") and loads == 1 and a.value == "a!")
package.preload.virtual = function(name, path) return name .. path end
print(require("virtual"))
table.insert(package.searchers, 1, function(name)
  if name=="custom" then return function(key) return key .. "!" end, "data" end
end)
print(require("custom"))
print(arg[0], #arg, arg[1], ...)
local e = _ENV
e.newglobal = "updated"
print(newglobal)
print(assert(loadfile("env.lua","t",{message="hello"}))("x"))
print(assert(load("return n+1", "f", "t", {n=41}))())
print(load("local =", "=bad"))
local parts, i = {"return ", "2+3"}, 0
print(assert(load(function() i=i+1 return parts[i] end))())
local n = 0
for i = 1, "3.5" do n=n+i end
for i = 2.5, 1, -0.5 do n=n+i end
print(n, 2^8, (-7)//3, (31 & 7) << 1, math.type(n))
local function loop(i) if i == 0 then return "ok" end return loop(i-1) end
print(loop(300000))
local data = string.pack("<i4z", -512, "a")
print(string.unpack("<i4z",data))
print(("abc 42"):match("(%a+)%s+(%d+)"),utf8.len("čau"))
local x = 1
local function read() return x end
print(debug.getupvalue(read, 1))
debug.setupvalue(read, 1, 21)
print(read())
do local f <close> = assert(io.tmpfile())
  f:write("line\n", 12)
  f:seek("set")
  print(f:read("l","n"))
end
do local t <close> = setmetatable({}, {__close=function() print("closed") end}) end
LUA
LUA_PATH='lib/?.lua;lib/?/init.lua' "$ref" native.lua abc def ghi > expected
./compiler compile --fast-build -I lib native.lua
mv lib hidden
mv env.lua hidden/
./native abc def ghi > actual
cmp expected actual
reject ./compiler compile -I
reject ./compiler compile --static-only native.lua -o staticnative

# Other functions in the place of those of the coroutine library.
cat > replaced.lua <<'LUA'
local old, wrap = coroutine.yield, coroutine.wrap
coroutine.yield = function(...) return old("mine", ...) end
local co = coroutine.wrap(function(a)
  for i = 1, 2 do local x = coroutine.yield(i + a) print("got", x) end
end)
print(co(10))
print(co("x"))
print(co("y"))
coroutine.yield = function(...) print("no pause", ...) return 5 end
coroutine.wrap(function() local x = coroutine.yield(1) print(x) end)()
coroutine.wrap = function(f) return f end
coroutine.wrap(function() local x = coroutine.yield(2) print(x) end)()
coroutine.yield = old
print(pcall(coroutine.wrap(function() coroutine.yield(3) end)))
LUA
./compiler compile replaced.lua
"$ref" replaced.lua > expected
./replaced > actual
cmp expected actual

# Chains of operators and nested parentheses.
{
  echo 'local a, f = 1, false'
  printf 'print(a'; for i in $(seq 1000); do printf ' + a'; done; echo ')'
  printf 'print(f'; for i in $(seq 1000); do printf ' or f'; done; echo ' or a - 3 * a < 2)'
  printf 'print(1'; for i in $(seq 90); do printf ' + (a'; done
  for i in $(seq 90); do printf ')'; done; echo ')'
  echo 'print(math.type(a))'
} > long.lua
./compiler compile --fast-build long.lua
"$ref" long.lua > expected
./long > actual
cmp expected actual

# Collections inside a function, in a coroutine and beside a suspended one.
cat > memory.lua <<'LUA'
local function kilobytes()
  for line in io.lines("/proc/self/status") do
    local n = line:match("^VmRSS:%s*(%d+)")
    if n then return tonumber(n) end
  end
end
local function work(count)
  local keep, n = {}, 0
  for i = 1, count do
    local t = {i, "text " .. i}
    if i % 1000 == 0 then keep[#keep + 1] = t end
    n = n + #t
  end
  for i, t in ipairs(keep) do assert(t[1] == i * 1000 and t[2] == "text " .. i * 1000) end
  return n
end
print(work(1000000))
local function tail(n) local t = {n} if n == 0 then return t[1] end return tail(n - 1) end
print(tail(1000000))
local function waiting(...)
  local first, list = "first" .. select("#", ...), {...}
  local n = 0
  local function deep(k) local own = {k} if k > 0 then deep(k - 1) else coroutine.yield() end n = n + own[1] end
  while true do deep(20) assert(first == "first2" and list[2] == "b" and n % 210 == 0) end
end
local direct = coroutine.wrap(function(...)
  local s = "x" .. ...
  for i = 1, 100 do coroutine.yield(s .. i) end
end)
local stackful = coroutine.wrap(waiting)
stackful("a", "b")
direct("y")
for i = 1, 50 do
  work(10000)
  stackful()
  assert(direct() == "xy" .. i + 1)
end
print(coroutine.wrap(function() return work(1000000) end)())
local sorted = {}
for i = 1, 20000 do sorted[i] = "k" .. (i * 7919) % 20011 end
table.sort(sorted, function(a, b) local t = {a, b} return t[1] < t[2] end)
for i = 2, #sorted do assert(sorted[i - 1] <= sorted[i]) end
print((("a"):rep(50000):gsub("a", function(c) local t = {c .. "b"} for i = 1, 3 do t[i + 1] = {i} end return t[1] end)):sub(-4))
for k = 1, 60 do
  local s = ("a"):rep(50000):gsub("a", function(c) local t = {c .. "b"} for i = 1, 3 do t[i + 1] = {i} end return t[1] end)
  assert(s == ("ab"):rep(50000))
  if k % 10 == 0 then work(7000) end
end
local closed = 0
local function finalizers()
  for i = 1, 100 do setmetatable({}, {__gc = function() closed = closed + 1 end}) end
  for i = 1, 3 do collectgarbage() end
end
finalizers()
assert(closed > 50)
assert(kilobytes() < 60000)
LUA
./compiler compile memory.lua
"$ref" memory.lua > expected
./memory > actual
cmp expected actual

# Metamethods of numbers and strings do not replace their own operators.
cat > plain.lua <<'LUA'
local function own() return "own" end
local names = {"add", "sub", "mul", "div", "mod", "pow", "idiv", "unm", "band", "bor", "bxor", "shl", "shr", "bnot",
  "concat", "len", "lt", "le", "eq"}
local all = {}
for _, name in ipairs(names) do all["__" .. name] = own end
debug.setmetatable(0, all)
local a, b, big = 7, 2.0, math.maxinteger
print(a + b, a - b, a * b, a / b, a % b, a ^ b, a // b, -a, -b, a & b, a | b, a ~ b, a << b, a >> b, ~a, ~b)
print(big + big, big % a, big // a, big & big, -big, a .. b, a < b, a <= b, b >= b, big <= big, big > big)
print(a & 1.5, ~1.5, 1.5 | a, 1.5 << 1)
print(pcall(function() return #a, a == b end))
local text = getmetatable("")
for _, name in ipairs {"concat", "len", "lt", "le", "eq"} do text["__" .. name] = own end
local s, t = "x", "y"
print(s .. t, s .. 1, #s, s < t, s <= t, s == t, s >= t, s .. t .. a .. s)
print(s < a, s <= a, a < s)
LUA
./compiler compile --fast-build plain.lua
"$ref" plain.lua > expected
./plain > actual
cmp expected actual

# Numbers in files.
cat > numerals.lua <<'LUA'
local name = os.tmpname()
for _, s in ipairs {"12 34", ".5 x", "e5 7", ".e5", "0x 1", "0xg", "0x.8p1z", "-", "- 5", "+7", "1e", "1e+", "1ex", "0x1p", "nan", "inf",
    "00012", "0x", ("1"):rep(199) .. " a", ("1"):rep(200) .. " a", ("1"):rep(250) .. " a", "\n\t 5", "1..2", "1.5.2", "--1", "0e1 5", "ABC", "1_000", "5"} do
  local f = assert(io.open(name, "w")) f:write(s) f:close()
  f = assert(io.open(name))
  print(s:sub(1, 20), f:read("n"), f:read("a"))
  f:close()
end
os.remove(name)
LUA
./compiler compile --fast-build numerals.lua
"$ref" numerals.lua > expected
./numerals > actual
cmp expected actual

# The main chunk calls itself and collects garbage there.
cat > again.lua <<'LUA'
if ... == "inner" then
  for i = 1, 200000 do local t = {i} t[2] = "x" .. i end
  collectgarbage()
  return
end
local keep = {"keep" .. math.type(1), {1, 2, 3}}
debug.getinfo(1, "f").func("inner")
local other = {}
for i = 1, 200 do other[i] = {"junk" .. i, {9, 9, 9}} end
print(keep[1], keep[2][1], keep[2][3], #keep)
LUA
./compiler compile --fast-build again.lua
"$ref" again.lua > expected
./again > actual
cmp expected actual

# debug.getupvalue gives access to the table of globals.
cat > globals.lua <<'LUA'
local _, env = debug.getupvalue(function() return print end, 1)
rawset(env, "newglobal", 5)
print(newglobal)
env.tostring = function() return "changed" end
print(tostring(1))
LUA
./compiler compile --fast-build globals.lua
"$ref" globals.lua > expected
./globals > actual
cmp expected actual

# Unknown globals resolve to nil. A missing module fails at require time.
echo 'assert(missing == nil and not pcall(require, "not.present"))' > missing-module.lua
./compiler compile --fast-build missing-module.lua
./missing-module

# So does a module that cannot be read, unless another directory has it.
if test "$(id -u)" != 0; then
  mkdir closed
  echo 'return 1' > closed/secret.lua
  chmod 000 closed/secret.lua
  echo 'print((require("secret")))' > direct.lua
  ./compiler compile --fast-build -I closed direct.lua
  reject ./direct
  grep -q "module 'secret' not found" log
  rm direct
  echo 'return "open"' > secret.lua
  ./compiler compile --fast-build -I closed direct.lua
  test "$(./direct)" = open
fi

# Invalid source must still fail before a program is installed.
for code in 'local =' 'return return' 'break'; do
  echo "$code" > unsupported.lua
  reject ./compiler compile unsupported.lua
  reject ./compiler compile --emit-leng unsupported.lua
  test ! -e unsupported
  test ! -e unsupported.c.nif
done

# These cases must not enter the unchecked fast path. Some now compile
# with the general representation when --static-only is omitted.

for code in 'print(load("return 1")())' 'local t={} local i=1 i=0 t[i]=true' \
    'local function f(n) if n==0 then return 0 end return 1.5 end print(f(2))' \
    'local function f(x) return function() return x end end local a=f(1) local b=a' \
    'local function f(x) return function() return x end end local a=f(1) print(a)' \
    'local function f(a) return a end print(f(1,2))' \
    'local function f(x) return f(x / 2) end print(f(1))' \
    'local t={} local i=1 local function f() i=0 end f() t[i]=true' \
    'local a={1,2.0}' 'local a={1} print(a[2])' 'local a={1} a[1]=1.0' \
    'local t={x=1} t.y=2' 'local t={x=1} t.x="bad"' 'local t={x=1,x=2}' \
    'local t={} t[2]=1 print(#t)' 'local t={} t[1]=1 t[2]=1.5' \
    'local t={} table.insert(t,1) print(table.remove(t))' \
    'local t={} table.insert(t,1) while #t>0 do print(table.remove(t),table.remove(t)) end' \
    'local t={} table.insert(t,1) for i,v in ipairs(t) do table.insert(t,1) end' \
    'local t={} table.insert(t,1) for i=1,#t do i=0 print(t[i]) end' \
    'local t={} local k=1 t[k*7]=1 local r={a=t} r.a[2]=4' \
    'local t={} t[0]=true' 'local t={} local alias=t' 'local x=0 x=1.5' 'local ='; do
  echo "$code" > unsupported.lua
  reject ./compiler compile --static-only unsupported.lua
  test ! -e unsupported
  reject ./compiler compile --static-only --emit-leng unsupported.lua
  test ! -e unsupported.c.nif
done
reject ./compiler compile --general compile
reject ./compiler compile missing.lua
grep -q 'cannot open missing.lua: No such file' log
reject ./compiler compile compile -o absent/program
grep -q 'no directory .*absent' log
reject ./compiler compile --emit-leng compile -o compile
ln -s absent symlink
reject ./compiler compile --emit-leng compile -o symlink
test ! -e absent
reject env CC=/bin/false ./compiler compile compile -o aborted
test ! -e aborted
test -z "$(find . -name '.nula-*' -print)"
echo 'compile tests passed'
