#!/bin/sh
# Run with LUA_REFERENCE=/path/to/lua5.4 tests/compile-load.sh bin/lua
set -eu
compiler=$(realpath "${1:-bin/lua}")
worker=$(realpath "${NULAC:-$(dirname "$compiler")/nulac}")
ref=$(realpath "${LUA_REFERENCE:-$compiler}")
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
if nm driver | grep -Eq 'nulaRun|nulaDispatch|NimMain|luaL?_'; then exit 1; fi
echo 'dynamic load tests passed'
