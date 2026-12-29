# Running lengc and the C compiler, for the compile command and its worker.
{.feature: "lenientnils".}
{.feature: "assumeSync".}
import std/osproc

const
  Wrap* = "-fwrapv"                 ## integers wrap around, as in Lua
  NoFusion* = "-ffp-contract=off"   ## each floating-point operation rounds

proc run*(tool: string; args: openArray[string]; dir = ""): bool =
  ## True if the tool started and succeeded.
  try:
    let child = startProcess(tool, workingDir = dir, args = args, options = {poParentStreams})
    try: result = waitForExit(child) == 0
    finally: close(child)
  except: result = false
