# The compile command runs before LUA_INIT or any code from the input.
{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std/[syncio, tempfiles, paths, dirs]
from std/osproc import startProcess, waitForExit, poParentStreams
from std/os import findExe, splitFile, absolutePath, fileExists
import files, chunks, lengout, oslib

const
  nulaLengc {.strdefine.} = "lengc"
  Help = """usage: lua compile [--emit-leng] [--static-only] [--fast-build] [--dynamic-load] [-I dir] [-o output] [--] input.lua
  Compile via Leng and a C compiler without the Lua VM.
  Modules referenced by literal name are bundled when found.
  --emit-leng   write Leng IR instead of an executable
  --static-only   require statically specialized code
  --fast-build skip C optimization for a shorter build
  --dynamic-load compile new Lua text at run time using nulac, lengc and cc
  -I dir       also search this directory for Lua modules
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

proc run(exe, dir: string; args: openArray[string]): bool =
  try:
    let child = startProcess(exe, workingDir = dir, args = args, options = {poParentStreams})
    try: result = waitForExit(child) == 0
    finally: osproc.close(child)
  except: result = false

proc readSource(name: string; source, error: var string): bool =
  clearErrno()
  let f = openFile(name, "r")
  if f == nil:
    error = "cannot open " & name & ": " & errorText(errno())
    return false
  clearErrno()
  source = readFile(f)
  let code = errno()
  result = not hasFailed(f)
  if not result: error = "cannot read " & name & ": " & errorText(code)
  var h = FileHandle(f: f, kind: hkFile)
  discard close(h)

proc generate(input, text, output: string; emitLeng, staticOnly, fastBuild: bool; dir: string; roots: seq[string]; compiler: string): int {.raises.} =
  let source = withoutFirstComment(text)
  var error = ""
  let ir = toLeng(source, input, error, staticOnly, roots, compiler)
  if ir.len == 0:
    if error.len > input.len and error[input.len] == ':' and substr(error,0,input.len-1) == input:
      return fail(error)
    return fail(input & ": " & error)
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
    let opt = if fastBuild: "-O0" else: "-O3"
    var flags = @[opt, "-fwrapv", "-ffp-contract=off", "program.c", "-lm", "-o", "program"]
    if compiler.len > 0: flags.add "-ldl"
    if not run(cc, dir, flags): return fail("C compilation failed")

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
  var fastBuild = false
  var dynamicLoad = false
  var roots: seq[string] = @[]
  var options = true
  var i = 2
  while i < args.len:
    let a = args[i]
    if options and a == "--": options = false
    elif options and a == "--help":
      put(Help)
      return 0
    elif options and a == "-I":
      inc i
      if i >= args.len or args[i].len == 0: return fail("expected directory after -I")
      roots.add args[i]
    elif options and a == "-o":
      inc i
      if i >= args.len or args[i].len == 0 or output.len != 0: return fail("expected one output after -o")
      output = args[i]
    elif options and a == "--emit-leng": emitLeng = true
    elif options and a == "--dynamic-load": dynamicLoad = true
    elif options and a == "--fast-build": fastBuild = true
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
    var compiler = ""
    if dynamicLoad:
      if staticOnly: return fail("--dynamic-load cannot be combined with --static-only")
      compiler = tool("NULAC",splitFile(absolutePath(findExe(args[0]))).dir & "/nulac")
      if compiler.len == 0 or not fileExists(compiler):
        return fail("build nulac beside the CLI or set NULAC to its path")
    var text = ""
    var error = ""
    if not readSource(input, text, error): return fail(error)
    let place = splitFile(absolutePath(output)).dir
    if not dirExists(path(place)): return fail("no directory " & place)
    let dir = createTempDir(".nula-", "", path(place))
    try: result = generate(input, text, output, emitLeng, staticOnly, fastBuild, $dir, roots, compiler)
    finally: removeDir(dir)
  except: result = fail("cannot write the files of the build beside " & output)
