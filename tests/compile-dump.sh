#!/bin/sh
# Cross-process native dump/load, including captures and stripped metadata.
# Original Lua plays both roles separately with its own chunk format.
set -eu
compiler=$(realpath "${1:-bin/lua}")
ref=$(realpath "${LUA_REFERENCE:-$compiler}")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
cat > save.lua <<'LUA'
local secret = "unrelated literal in enclosing chunk"
local pi <const> = 0x1.921fb54442d18p1
local text <const> = "ab\0cd"
local valid <const> = not false
local x,y = 100,200
local t = {}
function t:add(z)
  return self.n + z + x, y, pi, #text, valid
end
local function make(a)
  return function(b) return a+b end
end
local function save(fn, path, strip)
  local s = string.dump(fn,strip)
  assert(not s:find(secret,1,true))
  local f = assert(io.open(path,"wb"))
  assert(f:write(s))
  assert(f:close())
end
save(t.add,"method",false)
save(make,"factory",true)
save(assert(load("return base + ...")),"top",false)
LUA
cat > read.lua <<'LUA'
local fn = assert(loadfile("method","b",7))
print(fn({n=4},3))
local name,value = debug.getupvalue(fn,1)
print(name,value,debug.setupvalue(fn,2,88))
print(fn({n=1},2))
local make = assert(loadfile("factory","b"))
local info = debug.getinfo(make,"SL")
print(info.source,info.short_src,next(info.activelines)==nil)
local plus = make(37)
collectgarbage()
print(plus(5))
local top = assert(loadfile("top","bt",{base=19}))
print(top(23),debug.getinfo(top,"S").source)
assert(not loadfile("top","t"))
assert(not load("return 3","=text","b"))
LUA
"$compiler" compile --fast-build --dynamic-load save.lua
"$compiler" compile --fast-build --dynamic-load read.lua
"$ref" save.lua
"$ref" read.lua > expected
./save
./read > got
cmp expected got
echo 'native dump tests passed'

# The program contains its source once, not once for each function around a text.
{
  for i in 1 2 3 4 5 6 7 8; do echo 'return function()'; done
  echo 'return "qqqqq"'
  for i in 1 2 3 4 5 6 7 8; do echo 'end'; done
} > nested.lua
"$compiler" compile --emit-leng --dynamic-load nested.lua
test "$(grep -o 'x71.5Cx71.5Cx71.5Cx71.5Cx71' nested.c.nif | wc -l)" = 2
# Validate syntax before execution and keep returned functions alive
# while the code cache discards older unreferenced compiled units.
cat > lifetime.lua <<'LUA'
local pending,keep = {},{}
for i=1,24 do
  local code = "local n="..i.."; return function() n=n+1; return n+x end"
  pending[i] = assert(load(code,"=make"..i,"t",{x=i}))
end
local f,err = load("local "..arg[1],"=bad")
assert(f==nil and type(err)=="string")
collectgarbage()
for i=1,24 do
  local g=pending[i]()
  if i%7==1 then keep[i]=g end
  pending[i]=nil
end
collectgarbage()
local weak=setmetatable({},{__mode="v"})
collectgarbage("stop")
weak[1]={}
for i=1,18 do assert(load("return "..i.."+1","=other"))() end
assert(weak[1] and not collectgarbage("isrunning"))
collectgarbage("restart")
collectgarbage()
assert(not weak[1])
for i,g in pairs(keep) do assert(g()==2*i+1) end
LUA
"$compiler" compile --fast-build --dynamic-load lifetime.lua
"$ref" lifetime.lua '='
./lifetime '='
echo 'compiled function lifetime tests passed'
