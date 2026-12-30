#!/bin/sh
# Run with LUA_REFERENCE=/path/to/lua5.4 tests/compile-load.sh bin/lua
set -eu
compiler=$(realpath "${1:-bin/lua}")
worker=$(realpath "${NULAC:-$(dirname "$compiler")/nulac}")
ref=$(realpath "${LUA_REFERENCE:-$compiler}")
scripts=$(realpath "$(dirname "$0")")/scripts
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cat > driver.lua <<'LUA'
-- Only the driver exists at compile time. No source on stdin or on disk
-- can be discovered by the ahead-of-time compiler.
-- Closing a suspended thread runs its handlers in that thread.
do
  local target
  target = coroutine.create(function()
    local guard <close> = setmetatable({}, {__close=function()
      assert(coroutine.running() == target)
      assert(not coroutine.isyieldable())
      coroutine.close(target)
    end})
    coroutine.yield()
  end)
  assert(coroutine.resume(target))
  local ok, why = coroutine.close(target)
  assert(not ok and why:find("running coroutine", 1, true))
end
local source = io.read("a")
local name = "=computed chunk"
local e, other = {x=42}, {x=9}
local f = assert(load(source, name, "t", e))
local g = assert(load(source, name, "t", other))
assert(f ~= g)
local bump, read, s = f("hi")
collectgarbage()
print(s, read(), bump(8), read(), e.x)
local a, b, c = g("ok")
collectgarbage()
print(c, b(), a(10), b(), e.x, other.x)
print(debug.getinfo(f,"S").source)
print(load(source, name, "b"))
local i = 0
local function reader()
  i=i+1
  if i==1 then return source:sub(1,7) end
  if i==2 then return source:sub(8) end
end
local _,read2 = assert(load(reader,name,"t",e))("again")
print(read2())
local _,reason = load("local " .. arg[1], "=oops")
print(reason)
local fn = assert(load(arg[2], "=outer"))
print(fn(123))
print(loadedvalue)
-- Suspend a loaded function across collection and call back into the host.
local thread = coroutine.create(assert(load(arg[5], "@generator")))
print(coroutine.resume(thread, function(x) return x*2 end))
collectgarbage()
print(coroutine.resume(thread, 40))
print(coroutine.resume(thread))
local ok, bad, reason = pcall(load, function() error("reader error", 0) end)
print(ok,bad,reason)
local path = arg[3]
local function write(src)
  local file = assert(io.open(path,"wb"))
  assert(file:write(src))
  assert(file:close())
end
write("\xef\xbb\xbf#!/usr/bin/env lua\nreturn message, ...")
print(assert(loadfile(path, "t",{message="hello"}))("x"))
write("return 2^8, 'changed'")
print(dofile(path))
write("local k = ...; return {key=k, answer=84//2}")
package.path = "./?.lua"
local mod = require(arg[4])
print(mod.key,mod.answer,require(arg[4])==mod)
os.remove(path)
LUA
# The default executable must still work without a worker installed.
echo 'local fn,err=load(io.read("a")); assert(fn==nil and type(err)=="string")' > offline.lua
NULAC=/does/not/exist "$compiler" compile --fast-build offline.lua
echo 'return 1+2' | ./offline
if "$compiler" compile --static-only --dynamic-load driver.lua >/dev/null 2>&1; then exit 1; fi
if NULAC=/does/not/exist "$compiler" compile --dynamic-load driver.lua >/dev/null 2>&1; then exit 1; fi
cat > "worker with spaces" <<'SH'
#!/bin/sh
echo call >> "$LOG"
exec "$WORKER" "$@"
SH
chmod +x "worker with spaces"
export LOG="$tmp/calls" WORKER="$worker"
NULAC="$tmp/worker with spaces" "$compiler" compile --dynamic-load driver.lua
test ! -f "$LOG"
cat > code <<'LUA'
local message = ...
x = x + 1
return function(n) x = x+n; return x end, function() return x end, message.."!"
LUA
set -- '=' 'local n = ...; loadedvalue=n; return assert(load("return " .. n .. " * 2", "@nested"))(), math.sin(0.25), 3.5' generated.lua generated 'local twice=...; local x=coroutine.yield(twice(21)); coroutine.yield(x+2); error("done",0)'
"$ref" driver.lua "$@" <code >expected 2>expected.err
./driver "$@" <code >actual 2>actual.err
cmp expected actual
cmp expected.err actual.err
# One compilation for all three uses of the same (source,name), plus
# invalid syntax, outer and nested functions, and three versions of a file.
# The coroutine body is one additional module.
test "$(wc -l < "$LOG")" = 8
# Names of chunks, messages of files, lines with code and what searchers return
cat > messages.lua <<'LUA'
print(load("x =","ab\0cd")) print(load("x =","=ab\0cd")) print(load("x =\0", nil)) print(load("\0x")) print(debug.getinfo(load("", "@ab\0cd"), "S").source)
print(pcall(load(string.dump(function() local a, b <close> = 1, 2 end, true))))
print(pcall(load(string.dump(function() for a in next, {1}, nil, 2 do end end, true))))
local name = os.tmpname()
local f = io.open(name, "w") f:write("1 2\nx\n") f:close()
print(pcall(io.lines(name, "x"))) print(pcall(io.lines(name, "n", "l", "?"))) print(pcall(io.lines(name, "l", {}))) print(pcall(io.lines(name, -1)))
f = io.open(name) print(pcall(f.read, f, "x")) print(pcall(f.read, f, "l", "?")) print(pcall(f.read, f, {})) print(pcall(f.read, f, -1)) print(pcall(f.read, f, 1 << 40)) print(pcall(function() f:read("q") end)) print(pcall(function() f:read("l", "q") end)) print(pcall(function() io.read("q") end)) print(pcall(io.read, {})) print(pcall(f.read)) print(pcall(f.write)) print(pcall(f.read, 1)) print(pcall(f.write, f, {})) print(pcall(io.write, 1, {}))
print(pcall(function() for l in io.lines(name, "z") do end end)) print(pcall(f.seek, f, "x")) print(pcall(f.setvbuf, f, "x")) print(pcall(f.lines, f, {})) print(pcall(function() f:lines("y")() end))
f:close() print(pcall(f.read, f)) print(pcall(io.open, name, "rw")) print(pcall(io.open, name, "r\0")) print(pcall(io.open, name, "r\0x")) print(pcall(io.open, name, "")) print(pcall(io.open, name, "r+b")) print(pcall(io.open, name, "rbb"))
print(pcall(io.popen, "true", "x")) print(pcall(io.popen, "true", "r\0"))
os.remove(name)
for _, s in ipairs {"x = 1\nand\nnil\n+1", "x = nil\nor\nf\n(\n)", "local x <const> = 1\nand 2\ny = x", "return 1 and\nf(1,\n2)", "return nil\nor ...",
 "local a = 1\nlocal b\n= a +\n2\nif a\nthen b = 2\nelse\nb = 3 end\nfor i = 1,\n3 do\nprint(i)\nend\nrepeat\nlocal z = 1\nuntil\nz\nwhile a do\nbreak end\nlocal function f(x)\nreturn x\nend\nfunction g()\nend\nreturn {1,\n2,\nx = 3,\nf(1)}"} do
  local lines = {} for l in pairs(debug.getinfo(load(s, "=c"), "L").activelines) do lines[#lines + 1] = l end
  table.sort(lines) print(s:gsub("\n", " "), table.concat(lines, " "))
end
local function f(a)
  local b = a
    + 1
  do
    local c <close> = nil
  end
  goto e
  ::e::
  return {
    b,
    function() return 1 end
  }
end
local function show(f) local lines = {} for l in pairs(debug.getinfo(f, "L").activelines) do lines[#lines + 1] = l end table.sort(lines) print(table.concat(lines, " ")) end
show(f) show(f(1)[2]) show(show)
package.searchers = {function() return 5 end, function() return 1.5 end, function() return "\n\ttext" end, function() return true end, function() end}
print(pcall(require, "no such module"))
-- The traceback of an error in __close
local function func2close(f, x, y) return setmetatable({}, {__close = f}) end
local function foo(...)
  local x123 <close> = func2close(function () error("@x123") end)
end
print(xpcall(foo, debug.traceback))
local function bar() do local a <close> = func2close(function () error("@a") end) end end
print(xpcall(bar, debug.traceback))
local function baz() local a <close> = func2close(function () error("@a") end) return 1 end
print(xpcall(baz, debug.traceback))
local function quux() local a <close> = func2close(function () error("@a") end) error("x") end
print(xpcall(quux, debug.traceback))
LUA
"$ref" messages.lua | sed -E 's/0x[0-9a-f]+/address/g' > expected
"$compiler" compile --dynamic-load --fast-build messages.lua
./messages | sed -E 's/0x[0-9a-f]+/address/g' > actual
cmp expected actual
# The lines that a hook sees, handlers for a source text with too much nesting, and lines in messages
for name in line_hooks load_overflow message_lines; do
  cp "$scripts/$name.lua" .
  "$ref" $name.lua > expected
  "$compiler" compile --dynamic-load --fast-build $name.lua
  ./$name > actual
  cmp expected actual
done
# Lists of constants, and chains without a limit of their length
cat > lists.lua <<'LUA'
local function f() return 7, 8 end
local a = {1, 2, 3, 4, 5, 6, 7, 8, 9}
local b = {1, 2.5, -0.0, "a", "b\0c", nil, true, false, 1e300, math.mininteger, -9223372036854775807, 0x7fffffffffffffff, "", f()}
local c = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11", "12", [3] = "x", [12] = "y", [13] = "z", "13"}
local d = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,[1]="k",[50]="l",[51]="m",x=1,55,56,57,58,59,60,f()}
local e = {f(), 1, 2, 3, 4, 5, 6, 7, 8, 9, nil, nil, nil}
local g = {nil, nil, nil, nil, nil, nil, nil, nil, nil}
for _, t in ipairs {a, b, c, d, e, g} do
  local n = 0 for _ in pairs(t) do n = n + 1 end
  io.write(#t, " ", n, ":") for i = 1, 65 do io.write(" ", math.type(t[i]) or type(t[i]), "=", string.format("%q", t[i] == nil and "-" or t[i])) end print(t.x)
end
print(load("return {1,2,3,4,5,6,7,8,9,'x',2.5,1/0}")()[11], 1 / b[3])
local links = {[".a"] = 3000, ["()"] = 3000, [":m()"] = 3000, ["'s'"] = 3000, [" == a"] = 3000, [" and a"] = 3000}
local value = setmetatable({}, {__call = function(t) return t end})
value.a, value.m = value, function(self) return self end
for link, count in pairs(links) do
  local result = assert(load("local a = ... return a" .. link:rep(count)))(value)
  assert(result == value or result == false)
end
local count = 65536 * 50 + 60
local huge = assert(load("return {" .. ("1,"):rep(count - 60) .. ("2,"):rep(60) .. "select(2, 3, 4, 5)}"))()
print(#huge, huge[1], huge[65536 * 50], huge[65536 * 50 + 1], huge[count], huge[count + 1], huge[count + 2])
LUA
"$ref" lists.lua > expected
"$compiler" compile --dynamic-load --fast-build lists.lua
(ulimit -v 4000000; ./lists) > actual
cmp expected actual
# Too many registers are an error as in the interpreter, also in a program
cat > registers.lua <<'LUA'
for n = 246, 257 do
  local f, e = load("local x = ... return select('#', " .. ("x,"):rep(n - 1) .. "x)", "=c")
  print(n, f and f(1), e and e:gsub(" near .*", ""))
end
LUA
"$ref" registers.lua > expected
"$compiler" compile --dynamic-load --fast-build registers.lua
./registers > actual
cmp expected actual
printf 'local x = 1 print(select("#"' > registers.lua
for i in $(seq 260); do printf ', x' >> registers.lua; done
echo '))' >> registers.lua
if "$compiler" compile registers.lua -o refused 2> log; then exit 1; fi
grep -q 'function or expression needs too many registers' log
# An error when the memory is gone can be caught
cat > memory.lua <<'LUA'
local piece = ("x"):rep(1 << 20)
local function eat() local t = {} for i = 1, 1e7 do t[i] = piece .. i end end
print(pcall(eat)) collectgarbage()
print(xpcall(eat, function(m) return "handled " .. m end)) collectgarbage()
do
  local names = {}
  print(pcall(function() for i = 1, 1e9 do names["k" .. i] = i end end))
  print(names.k1, names.k1000)
end
collectgarbage()
print(#(piece .. piece))
eat()
LUA
"$compiler" compile --dynamic-load --fast-build memory.lua
if (ulimit -v 1500000; ./memory) > actual 2> log; then exit 1; fi
printf 'false\tnot enough memory\nfalse\tnot enough memory\nfalse\tnot enough memory\n1\t1000\n2097152\n' | cmp - actual
grep -qx '.*memory: not enough memory' log
if nm driver | grep -Eq 'nulaRun|nulaDispatch|NimMain|luaL?_'; then exit 1; fi
echo 'dynamic load tests passed'
