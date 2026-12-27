#!/bin/bash
# Time already compiled programs and compare their output with both interpreters.
# tests/bench-compile.sh ORIGINAL_LUA NULA [NAME ...] > runs.csv
set -eu
export LC_ALL=C
original=$(realpath "$1")
nula=$(realpath "$2")
shift 2
cd "$(dirname "$0")/bench"
[ $# -gt 0 ] || set -- *.lua
rounds=${ROUNDS:-5}
[[ $rounds =~ ^[1-9][0-9]*$ ]] || exit 2
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
echo 'program,round,backend,task_clock_ms,cycles_user'
engines=(Lua Nula Leng)
for f in "$@"; do
  name=${f%.lua}
  "$nula" compile "$name.lua" -o "$work/native-$name"
  "$original" "$name.lua" > "$work/expected" 2> "$work/expected.err"
  for ((round=1;round<=rounds;round++)); do
    for ((j=0;j<3;j++)); do
      engine=${engines[(round-1+j)%3]}
      case $engine in
        Lua) cmd=("$original" "$name.lua") ;;
        Nula) cmd=("$nula" "$name.lua") ;;
        Leng) cmd=("$work/native-$name") ;;
      esac
      perf stat -x, -e task-clock,cycles:u -o "$work/perf" "${cmd[@]}" \
        > "$work/output" 2> "$work/error" || { cat "$work/error" >&2; exit 1; }
      cmp "$work/expected" "$work/output"
      cmp "$work/expected.err" "$work/error"
      awk -F, -v prefix="$name,$round,$engine" '
        $3 == "task-clock" { ns=$4 }
        $3 == "cycles:u" { cycles=$1 }
        END {
          if (ns !~ /^[0-9]+$/ || cycles !~ /^[0-9]+$/) exit 1
          printf "%s,%.6f,%s\n", prefix,ns/1000000,cycles
        }' "$work/perf"
    done
  done
done
