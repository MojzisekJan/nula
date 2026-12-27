# The compile command runs before LUA_INIT or any code from the input.
{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std/[syncio, osproc, tempfiles, paths, dirs]
from std/os import findExe, splitFile, absolutePath
import files, chunks, lengout, oslib

const
  nulaLengc {.strdefine.} = "lengc"
  Help = """usage: lua compile [--emit-leng] [--static-only] [-o output] [--] input.lua
  Compile via Leng and a C compiler without the Lua VM.
  Unsupported constructs stop compilation without producing output.
  --emit-leng   write Leng IR instead of an executable
  --static-only   require statically specialized code
  -o output     choose a new file (default: input without .lua, or input.out)
"""

proc linkFile(a, b: cstring): cint {.importc: "link", header: "<unistd.h>".}

proc fail(message: string): int =
  complain("lua compile: " & message & "\n")
  result = 1

proc tool(name, otherwise: string): string {.raises.} =
  var path = ""
  if not environment(name, path) or path.len == 0: path = otherwise
  let exe = findExe(path)
  result = if exe.len > 0: absolutePath(exe) else: ""

proc run(exe, dir: string; args: openArray[string]): bool {.raises.} =
  let child = startProcess(exe, workingDir = dir, args = args, options = {poParentStreams})
  try: result = waitForExit(child) == 0
  finally: close(child)

proc generate(input, output: string; emitLeng, staticOnly: bool; dir: string): int {.raises.} =
  let source = withoutFirstComment(readFile(input))
  var error = ""
  let ir = toLeng(source, input, error, staticOnly)
  if ir.len == 0: return fail(input & ": " & error)
  var file = dir & "/program"
  var label = "Leng"
  if emitLeng:
    writeFile(file, ir)
    label.add " IR"
  else:
    let lengc = tool("LENGC", nulaLengc)
    let cc = tool("CC", "cc")
    if lengc.len == 0 or cc.len == 0:
      return fail("set LENGC and CC to the paths of lengc and a C compiler")
    writeFile(dir & "/program.c.nif", ir)
    if not run(lengc, dir, ["c", "--compileOnly", "--nimcache:.", "program.c.nif"]):
      return fail("lengc failed")
    if not run(cc, dir, ["-O3", "-fwrapv", "-ffp-contract=off", "program.c", "-o", "program"]): return fail("C compilation failed")

  # Install only a finished file, atomically refusing existing files and symlinks.
  var dest = output
  if linkFile(toCString(file), toCString(dest)) != 0: return fail(output & ": " & errorText(errno()))
  complain("lua compile: " & label & " -> " & output & "\n")
  result = 0

proc compileCommand*(args: seq[string]): int =
  var input = ""
  var output = ""
  var emitLeng = false
  var staticOnly = false
  var options = true
  var i = 2
  while i < args.len:
    let a = args[i]
    if options and a == "--": options = false
    elif options and a == "--help":
      put(Help)
      return 0
    elif options and a == "-o":
      inc i
      if i >= args.len or args[i].len == 0 or output.len != 0: return fail("expected one output after -o")
      output = args[i]
    elif options and a == "--emit-leng": emitLeng = true
    elif options and a == "--static-only": staticOnly = true
    elif options and a.len > 0 and a[0] == '-': return fail("unknown option " & a)
    elif input.len != 0 or a.len == 0: return fail("expected one input file")
    else: input = a
    inc i
  if input.len == 0: return fail(Help)
  if output.len == 0:
    let parts = splitFile(input)
    output = if parts.ext == ".lua": substr(input, 0, input.len - 5) else: input & ".out"
    if emitLeng: output.add ".c.nif"
  try:
    let dir = createTempDir(".nula-", "", path(splitFile(absolutePath(output)).dir))
    try: result = generate(input, output, emitLeng, staticOnly, $dir)
    finally: removeDir(dir)
  except: result = fail("cannot read " & input & " or build " & output)
