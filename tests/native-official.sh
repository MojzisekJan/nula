#!/bin/bash
# Diagnostic run for trusted Lua 5.4.9 tests. Compare exit status and
# stdout separately because some tests print timing or random values.
# tests/native-official.sh SUITE LUA_REFERENCE COMPILER [NAME ...]
set -eu
suite=$(realpath "$1")
ref=$(realpath "$2")
compiler=$(realpath "$3")
shift 3
if [ "$#" = 0 ]; then
  set -- api attrib big bitwise bwcoercion calls closure code constructs coroutine cstack db errors \
    events files gc gengc goto literals locals main math nextvar pm sort strings tpack tracegc utf8 vararg verybig
fi
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
ulimit -c 0
echo 'script,compiled,reference_exit,native_exit,same_stdout'
for name do
  [[ $name =~ ^[a-z0-9]+$ ]] || exit 2
  dir=$(mktemp -d "$root/case.XXXXXXXX")
  cd "$dir"
  case $name in
    bitwise) cp "$suite/bwcoercion.lua" . ;;
    cstack|locals) cp "$suite/tracegc.lua" . ;;
  esac
  # Preserve line numbers and the interpreter directive in main.lua.
  line=1
  if [ "$name" = main ]; then line=2; fi
  sed "${line}s/^/_port=true;_soft=true;_U=true;/" "$suite/$name.lua" > "$name.lua"
  if ! timeout 180 "$compiler" compile --fast-build --dynamic-load "$name.lua" -o program >&2; then
    echo "$name.lua,no,,,"
    continue
  fi
  a=0
  b=0
  timeout "${LIMIT:-150}" "$ref" -E "$name.lua" "$name" </dev/null > ref.out 2>ref.err || a=$?
  timeout "${LIMIT:-150}" ./program "$name" </dev/null > native.out 2>native.err || b=$?
  same=no
  if cmp -s ref.out native.out; then same=yes; fi
  echo "$name.lua,yes,$a,$b,$same"
  if (( a != 0 )); then tail -n 8 ref.err >&2; fi
  if (( b != 0 )); then tail -n 8 native.err >&2; fi
done
