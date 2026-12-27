#!/bin/bash
# Compare two programs, alternating the order each round. Report the minimum of each metric.
#
#   tests/bench.sh ORIGINAL_LUA PROGRAM [NAME...]          ROUNDS=5 changes the number of rounds
#
# Needs perf and GNU time. Both programs must succeed and give the same output each round.
set -eu
export LC_ALL=C
original=$(realpath "$1"); program=$(realpath "$2"); shift 2
cd "$(dirname "$0")/bench"
[ $# -gt 0 ] || set -- *.lua
rounds=${ROUNDS:-5}
[[ $rounds =~ ^[1-9][0-9]*$ ]] || { echo "ROUNDS must be a positive integer" >&2; exit 2; }
work=$(mktemp -d); trap 'rm -r "$work"' EXIT
echo "| Program | Cycles M, Lua | Cycles M, nula | Ratio | Instructions M, Lua | Instructions M, nula | Ratio | CPU ms, Lua | CPU ms, nula | Ratio | MiB, Lua | MiB, nula | Ratio |"
echo "|---|---|---|---|---|---|---|---|---|---|---|---|---|"
for name in "$@"; do
  name=${name%.lua}; : > "$work/counts"
  for ((round = 1; round <= rounds; round++)); do
    order="original program"
    if ((round % 2 == 0)); then order="program original"; fi
    for which in $order; do
      if ! perf stat -x, -e cycles:u,instructions:u,task-clock -o "$work/perf" \
          /usr/bin/time -f "%M" -o "$work/memory" "${!which}" "$name.lua" > "$work/$which" 2> "$work/$which.err"; then
        cat "$work/$which.err" >&2
        echo "$name: $which failed in round $round" >&2
        exit 1
      fi
      echo "$which $(awk -F, '/^[0-9]/{printf "%s ", $1}' "$work/perf") $(tail -n 1 "$work/memory")" >> "$work/counts"
    done
    if ! cmp -s "$work/original" "$work/program" || ! cmp -s "$work/original.err" "$work/program.err"; then
      echo "$name: different output in round $round" >&2
      exit 1
    fi
  done
  awk -v name="$name" '
    NF != 5 { bad = 1; exit }
    { for (i = 2; i <= 5; i++) if (!(($1, i) in best) || $i < best[$1, i]) best[$1, i] = $i }
    END {
      if (bad) { print name ": missing performance counters" > "/dev/stderr"; exit 1 }
      printf "| `%s` |", name
      for (i = 2; i <= 5; i++) {
        unit = i == 5 ? 1024 : (i == 4 ? 1 : 1e6)
        a = best["original", i] / unit; b = best["program", i] / unit
        printf (i >= 4 ? " %.2f | %.2f | %.2f |" : " %.0f | %.0f | %.2f |"), a, b, (a > 0 ? b / a : 0)
      }
      print ""
    }' "$work/counts"
done
