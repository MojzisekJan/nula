# Compiler-only worker for the optional dynamic-load backend. The parent
# passes data in a private directory. No Lua code runs in this process.
{.feature: "lenientnils".}
{.feature: "assumeSync".}
import std/[syncio, osproc, cmdline]
from std/os import findExe, absolutePath
import lengout, files, parser

const nulaLengc {.strdefine.} = "lengc"

proc run(tool: string; args: openArray[string]): bool {.raises.} =
  let child = startProcess(tool,args=args,options={poParentStreams})
  try: result = waitForExit(child) == 0
  finally: close(child)

proc main(): int =
  if paramCount() != 1 or (paramStr(1) != "--build-chunk-v2" and paramStr(1) != "--check-chunk-v2"):
    complain("nulac is the compiler worker for lua compile --dynamic-load\n")
    return 1
  try:
    var error = ""
    let source = readFile("input.lua")
    let name = readFile("name")
    if paramStr(1) == "--check-chunk-v2":
      try:
        discard parse(source,name,error)
        return 0
      except:
        writeFile("diagnostic",error)
        return 1
    let ir = pluginLeng(source,name,error)
    if ir.len == 0:
      writeFile("diagnostic",error)
      return 1
    writeFile("chunk.c.nif",ir)
    let lengc = findExe(nulaLengc)
    if lengc.len == 0 or not run(absolutePath(lengc),["c","--compileOnly","--nimcache:.","chunk.c.nif"]):
      writeFile("diagnostic","lengc failed to compile loaded code")
      return 1
    let cc = findExe("cc")
    if cc.len == 0 or not run(absolutePath(cc),["-O0","-fwrapv","-ffp-contract=off","-fPIC","-fvisibility=hidden","-shared","-Wl,-z,defs","chunk.c","-o","chunk.so"]):
      writeFile("diagnostic","C compiler failed to build loaded code")
      return 1
    return 0
  except:
    complain("cannot read source or run the native compiler\n")
    return 1

exitWith main()
