#!/bin/sh
# Build the CLI with the same Nimony checkout.
set -eu
cd "$(dirname "$0")/.."
nimony=$(command -v "${NIMONY:-nimony}")
lengc=${LENGC:-"$(dirname "$(realpath "$nimony")")/lengc"}
test -x "$lengc" || { echo "Set LENGC to the lengc executable" >&2; exit 1; }
mkdir -p bin
"$nimony" c --parallelBuild:1 --mm:orc -d:release -d:nulaLengc="$(realpath "$lengc")" -o:bin/lua src/lua.nim
"$nimony" c --parallelBuild:1 --mm:orc -d:release -d:nulaLengc="$(realpath "$lengc")" -o:bin/nulac src/nulac.nim
