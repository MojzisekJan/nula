#!/bin/bash
# Compare standalone programs with the reference interpreter. Report
# compatibility gaps without normalizing diagnostics, paths or addresses.
# Give both executables the same argv[0] for the CLI error prefix.
# tests/native-compat.sh /path/to/lua5.4 bin/lua [--dynamic-load] > native-compat.csv
set -eu
ref=$(realpath "$1")
compiler=$(realpath "$2")
shift 2
if (( $# > 1 )) || [[ $# = 1 && "${1:-}" != --dynamic-load ]]; then exit 2; fi
root=$(realpath "$(dirname "$0")")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ulimit -c 0
run() {
  (ulimit -v 1048576; ulimit -f 16384; timeout 30 bash -c 'exec -a lua "$@"' _ "$@" </dev/null)
}
echo 'group,script,valid_lua,linked,lua_exit,native_exit,same_stdout,same_stderr,result'
for group in scripts features; do
  for source in "$root/$group"/*.lua; do
    file=$(basename "$source")
    dir="$work/$group/${file%.lua}"
    mkdir -p "$dir"
    cd "$dir"
    cp "$source" .
    valid=yes
    SOURCE="$file" "$ref" -E -e 'if not loadfile(os.getenv("SOURCE"),"t") then os.exit(1) end' || valid=no
    printf '%s,%s,%s,' "$group" "$file" "$valid"
    if ! timeout 180 "$compiler" compile --fast-build "$@" "$file" -o program >build.log 2>&1; then
      if [ "$valid" = no ]; then
        echo 'no,,,,,syntax-error'
      else
        cat build.log >&2
        echo 'no,,,,,build-failed'
      fi
      continue
    fi
    case "$file" in
      interruption.lua|memory_errors.lua|options.lua)
        # These tests relaunch the interpreter via arg[-1].
        echo 'yes,,,,,interpreter-cli'
        continue ;;
    esac
    a=0
    b=0
    run "$ref" -E "$file" >lua.out 2>lua.err || a=$?
    run ./program >native.out 2>native.err || b=$?
    out=yes
    err=yes
    cmp -s lua.out native.out || out=no
    cmp -s lua.err native.err || err=no
    if (( a >= 124 || b >= 124 )); then result=interrupted
    elif (( a != b )); then result=status
    elif [ "$out" = no ]; then result=stdout
    elif [ "$err" = no ]; then result=stderr
    else result=match
    fi
    echo "yes,$a,$b,$out,$err,$result"
  done
done
