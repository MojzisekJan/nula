#!/bin/bash
# Runs the programs of tests/bench with two programs, one after the other in each round, and prints a Markdown table: the smallest number
# of cycles and of instructions in millions, and the peak memory in megabytes.
#
#   tests/bench.sh ORIGINAL_LUA PROGRAM [NAME...]          ROUNDS=5 changes the number of rounds
#
# Needs perf. Both programs must give the same output.
export LC_ALL=C
original=$(realpath "$1"); program=$(realpath "$2"); shift 2
cd "$(dirname "$0")/bench" || exit 2
[ $# -gt 0 ] || set -- *.lua
work=$(mktemp -d); trap 'rm -r "$work"' EXIT
echo "| Program | Cycles, Lua | Cycles, nula | Ratio | Instructions, Lua | Instructions, nula | Ratio | Memory, Lua | Memory, nula | Ratio |"
echo "|---|---|---|---|---|---|---|---|---|---|"
status=0
for name in "$@"; do
  name=${name%.lua}; : > "$work/counts"
  for _ in $(seq "${ROUNDS:-5}"); do
    for which in original program; do
      perf stat -x, -e cycles:u,instructions:u -o "$work/perf" \
        /usr/bin/time -f "%M" -o "$work/memory" "${!which}" "$name.lua" > "$work/$which" || status=1
      echo "$which $(awk -F, '/^[0-9]/{printf "%s ", $1}' "$work/perf") $(tail -n 1 "$work/memory")" >> "$work/counts"
    done
  done
  cmp -s "$work/original" "$work/program" || { echo "$name: other output" >&2; status=1; }
  awk -v name="$name" '
    { for (i = 2; i <= 4; i++) if (!(($1, i) in best) || $i < best[$1, i]) best[$1, i] = $i }
    END {
      printf "| `%s` |", name
      for (i = 2; i <= 4; i++) {
        unit = i == 4 ? 1024 : 1e6; a = best["original", i] / unit; b = best["program", i] / unit
        printf (i == 4 ? " %.1f | %.1f | %.2f |" : " %.0f | %.0f | %.2f |"), a, b, (a > 0 ? b / a : 0)
      }
      print ""
    }' "$work/counts"
done
exit $status
