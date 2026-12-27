#!/bin/bash
# Runs the official test suite of Lua 5.4.9, https://www.lua.org/tests/lua-5.4.9-tests.tar.gz, file by file.
#
#   tests/official.sh FOLDER_OF_THE_SUITE PROGRAM [NAME...]
#
# The files are not changed. _port leaves out what depends on the system, _soft (SOFT=false for the long version) keeps
# the tests short. The parts that need the internal C library T are left out by the suite itself.
#
# One place in gc.lua cannot work here: lines 559 to 569 stop the collector and wait until garbage has doubled the
# memory. This interpreter counts references, so garbage never stays. These lines are emptied in the copy.
suite=$(realpath "$1"); program=$(realpath "$2"); shift 2
[ $# -gt 0 ] || set -- api attrib big bitwise bwcoercion calls closure code constructs coroutine cstack db errors \
  events files gc gengc goto literals locals main math nextvar pm sort strings tpack tracegc utf8 vararg verybig
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
cp -r "$suite" "$work/suite"
cd "$work/suite" || exit 1
sed '559,569s/.*//' gc.lua > gc.new && mv gc.new gc.lua
failed=0
for name in "$@"; do
  args=("$name.lua")
  if [ "$name" = big ] && [ "${SOFT:-true}" = false ]; then
    # In the long suite big.lua yields once to all.lua.
    args=(-e 'local f = coroutine.wrap(assert(loadfile("big.lua"))); assert(f() == "b"); assert(f() == "a")')
  fi
  if timeout -k 5 "${LIMIT:-60}" "$program" -W -e "_port=true; _soft=${SOFT:-true}; _U=true" "${args[@]}" \
      > "$work/output" 2>&1 < /dev/null
  then echo "ok      $name"
  else echo "FAILED  $name"; tail -n 8 "$work/output" | cut -c 1-300; failed=1
  fi
done
exit $failed
