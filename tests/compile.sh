#!/bin/sh
set -eu
lua=$(realpath "${1:-bin/lua}")
bench=$(realpath "$(dirname "$0")/bench")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
fail() { echo "unexpected success: $*" >&2; exit 1; }
reject() { if "$@" >log 2>&1; then fail "$@"; fi; }

# Native compilation without any companion library, even at link time.
cp "$lua" ./compiler
for name in fib integers sieve float; do
  ./compiler compile "$bench/$name.lua" -o "$name"
  "$lua" "$bench/$name.lua" > expected
  "./$name" > actual
  cmp expected actual
  if nm "$name" | grep -Eq 'nula_|nulaRun|nulaDispatch|NimMain|luaL?_'; then fail "runtime in $name"; fi
done
./compiler compile --emit-leng "$bench/sieve.lua" -o sieve.c.nif
grep -q '(call alloc.0 2000000 1)' sieve.c.nif
grep -q '(call release.0' sieve.c.nif
if grep -E 'NimMain|nulaRun|nulaDispatch|nula_op' sieve.c.nif; then fail 'runtime in IR'; fi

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

for code in 'print(load("return 1")())' 'local t={} local i=1 i=0 t[i]=true' \
    'local t={} t[0]=true' 'local t={} local alias=t' 'local x=0 x=1.5' 'local ='; do
  echo "$code" > unsupported.lua
  reject ./compiler compile unsupported.lua
  test ! -e unsupported
  reject ./compiler compile --emit-leng unsupported.lua
  test ! -e unsupported.c.nif
done
reject ./compiler compile --general compile
reject ./compiler compile missing.lua
reject ./compiler compile --emit-leng compile -o compile
ln -s absent symlink
reject ./compiler compile --emit-leng compile -o symlink
test ! -e absent
reject env CC=/bin/false ./compiler compile compile -o aborted
test ! -e aborted
test -z "$(find . -name '.nula-*' -print)"
echo 'compile tests passed'
