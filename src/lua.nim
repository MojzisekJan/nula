# The program: lua [options] [script [arguments]]

{.feature: "lenientnils".}
{.feature: "assumeSync".}

when defined(linux) and defined(nulaStatic) and not defined(lengi):
  # Keep position independence while avoiding the shared library mappings at startup.
  {.passL: "-static-pie".}

const canCompile = defined(linux) and defined(amd64) and not defined(lengi)
when canCompile: import compilecmd

import std/cmdline
import value, tables, state, vm, args, files, chunks
import baselib, packlib, corolib, tablib, iolib, oslib, strlib, mathlib, utf8lib, debuglib

const
  Version = "Lua 5.4.9  Copyright (C) 1994-2026 Lua.org, PUC-Rio"
  Usage = """
Available options are:
  -e stat   execute string 'stat'
  -i        enter interactive mode after executing 'script'
  -l mod    require library 'mod' into global 'mod'
  -l g=mod  require library 'mod' into global 'g'
  -v        show version information
  -E        ignore environment variables
  -W        turn warnings on
  --        stop handling options
  -         stop handling options and execute stdin
"""

proc cIsatty(fd: cint): cint {.importc: "isatty", header: "<unistd.h>".}

type Options = object
  program: string       ## the name before messages, empty in the interactive mode
  args: seq[string]     ## with the name of the program at 0
  script: int           ## index of its name, 0 if there is none
  isInteractive, showsVersion, hasCode, ignoresEnvironment: bool

proc complain(program, msg: string) =
  if program.len > 0: complain(program & ": ")
  complain(msg & "\n")

proc errorText(L: State; e: Value; otherwise = "(error message not a string)"): string =
  if e.kind == kStr or isNumber(e): toText(L, e) else: otherwise

# ---- running chunks ----

proc messageHandler(L: State; base, n: int): int {.nimcall, raises.} =
  ## Adds the list of calls to an error.
  let v = L.stack[base]
  result = 1
  var msg = ""
  if v.kind == kStr or isNumber(v): msg = toText(L, v)
  else:
    let f = metamethod(L, v, evTostring)
    if f.kind != kNil:
      let r = callValue(L, f, v, vNil(), 1)
      if r.kind == kStr:
        push(L, r)
        return
    msg = "(error object is a " & typeName(v) & " value)"
  push(L, vStr(traceback(L, msg, true, 1)))

when not defined(lengi):
  type
    SignalSet {.importc: "sigset_t", header: "<signal.h>".} = object
    SignalAction {.importc: "struct sigaction", header: "<signal.h>".} = object
      sa_handler: proc (signal: cint) {.cdecl.}
      sa_mask: SignalSet
      sa_flags: cint

  var
    SIGINT {.importc: "SIGINT", header: "<signal.h>".}: cint
    SIG_DFL {.importc: "SIG_DFL", header: "<signal.h>".}: proc (signal: cint) {.cdecl.}

  proc sigaction(signal: cint; action: ptr SignalAction; old: nil pointer): cint {.importc: "sigaction", header: "<signal.h>".}
  proc sigemptyset(s: ptr SignalSet): cint {.importc: "sigemptyset", header: "<signal.h>".}

  proc setHandler(signal: cint; handler: proc (signal: cint) {.cdecl.}) =
    ## Without the flag SA_RESTART, so that a function that waits for input ends.
    var action {.noinit.}: SignalAction
    action.sa_handler = handler
    action.sa_flags = 0'i32
    discard sigemptyset(addr action.sa_mask)
    discard sigaction(signal, addr action, nil)

  proc onInterrupt(signal: cint) {.cdecl.} =
    setHandler(signal, SIG_DFL)         # the next one ends the program
    requestStop()

proc runCall(L: State; o: Options; fn, nargs: int): bool =
  ## Calls the function at stack[fn + 1], its arguments begin at fn + 3. The results are at fn + 1 ..< top. An error is
  ## reported.
  L.stack[fn] = getStr(L.g.registry, "lua")
  L.stack[fn + 2] = getStr(L.g.registry, "message handler")
  result = false
  when not defined(lengi): setHandler(SIGINT, onInterrupt)
  try:
    result = protectedCall(L, fn, nargs + 1)
    when not defined(lengi): setHandler(SIGINT, SIG_DFL)
    if not result:
      let e = L.stack[fn + 1]
      complain(o.program, errorText(L, e))
  except: complain(o.program, "error in error handling")
  if not result: L.top = 0

proc callFunction(L: State; o: Options; f: Value; arguments: seq[Value]): bool {.raises.} =
  L.top = 0
  push(L, vNil())
  push(L, f)
  push(L, vNil())
  for a in arguments: push(L, a)
  result = runCall(L, o, 0, arguments.len)

proc runChunk(L: State; o: Options; f: Value; error: string): bool {.raises.} =
  if f.kind == kNil:
    complain(o.program, error)
    result = false
  else: result = callFunction(L, o, f, @[])

proc runString(L: State; o: Options; code, name: string): bool {.raises.} =
  var error = ""
  let f = loadChunk(L, code, name, vTable(L.g.globals), error)
  result = runChunk(L, o, f, error)

proc runFile(L: State; o: Options; name: string; isStdin: bool): bool {.raises.} =
  var error = ""
  let f = loadFile(L, name, isStdin, vTable(L.g.globals), error)
  result = runChunk(L, o, f, error)

proc runLibrary(L: State; o: Options; text: string): bool {.raises.} =
  ## `global=module`, or a module whose name up to a `-` is the name of the variable.
  var at = 0
  while at < text.len and text[at] != '=': inc at
  var global = substr(text, 0, at - 1)
  let module = if at < text.len: substr(text, at + 1) else: text
  if at == text.len:
    at = 0
    while at < text.len and text[at] != '-': inc at
    global = substr(text, 0, at - 1)
  result = callFunction(L, o, getStr(L.g.globals, "require"), @[vStr(module)])
  if result: setStr(L.g.globals, global, (if L.top > 1: L.stack[1] else: vNil()))

# ---- the interactive mode ----

proc prompt(L: State; isFirst: bool): string {.raises.} =
  let v = getStr(L.g.globals, (if isFirst: "_PROMPT" else: "_PROMPT2"))
  result = if v.kind != kNil: display(L, v) elif isFirst: "> " else: ">> "

proc askLine(L: State; isFirst: bool; line: var string): bool {.raises.} =
  put(prompt(L, isFirst))
  discard flush(cStdout)
  line = ""
  result = readLineOf(cStdin, line) or line.len > 0
  if isFirst and line.len > 0 and line[0] == '=': line = "return " & substr(line, 1)

proc isIncomplete(error: string): bool =
  const Mark = "<eof>"
  error.len >= Mark.len and substr(error, error.len - Mark.len) == Mark

proc askChunk(L: State; f: var Value; error: var string): bool {.raises.} =
  ## Reads lines until they are a statement or an expression. False at the end of the input.
  var line = ""
  L.top = 0
  if not askLine(L, true, line): return false
  let env = vTable(L.g.globals)
  f = loadChunk(L, "return " & line & ";", "=stdin", env, error)
  while f.kind == kNil:
    f = loadChunk(L, line, "=stdin", env, error)
    if f.kind != kNil or not isIncomplete(error): break
    var more = ""
    if not askLine(L, false, more): break
    line = line & "\n" & more
  result = true

proc printResults(L: State; o: Options) =
  ## The results are at 1 ..< top.
  let n = L.top - 1
  if n <= 0: return
  try:
    if n + 10 > L.stack.len: ensureStack(L, n + 10)
    for i in countdown(L.top - 1, 1): L.stack[i + 1] = L.stack[i]
    L.stack[0] = L.g.quiet
    L.stack[1] = getStr(L.g.globals, "print")
    L.top = L.top + 1
    if not protectedCall(L, 0, n): complain(o.program, "error calling 'print' (" & errorText(L, L.stack[1], "(null)") & ")")
  except: complain(o.program, "error calling 'print'")

proc interact(L: State; o: Options) {.raises.} =
  var quietOptions = o
  quietOptions.program = ""
  var f = vNil()
  var error = ""
  while askChunk(L, f, error):
    if runChunk(L, quietOptions, f, error): printResults(L, quietOptions)
  put("\n")
  discard flush(cStdout)

# ---- the command line ----

proc showVersion() =
  put(Version & "\n")
  discard flush(cStdout)

proc showUsage(o: Options; bad: string) =
  let needsArgument = bad.len > 1 and (bad[1] == 'e' or bad[1] == 'l')
  complain(o.program, (if needsArgument: "'" & bad & "' needs argument" else: "unrecognized option '" & bad & "'"))
  complain("usage: " & o.program & " [options] [script [args]]\n" & Usage)

proc readOptions(o: var Options): int =
  ## 0, or the index of a wrong option.
  var i = 1
  while i < o.args.len:
    let a = o.args[i]
    if a.len == 0 or a[0] != '-' or a.len == 1:
      o.script = i
      return 0
    let isAlone = a.len == 2
    case a[1]
    of '-':
      if not isAlone: return i
      o.script = if i + 1 < o.args.len: i + 1 else: 0
      return 0
    of 'E', 'W', 'i', 'v':
      if not isAlone: return i
      if a[1] == 'E': o.ignoresEnvironment = true
      if a[1] == 'i': o.isInteractive = true
      if a[1] == 'i' or a[1] == 'v': o.showsVersion = true
    of 'e', 'l':
      if a[1] == 'e': o.hasCode = true
      if isAlone:
        inc i
        if i >= o.args.len or (o.args[i].len > 0 and o.args[i][0] == '-'): return i - 1
    else: return i
    inc i
  result = 0

proc runOptions(L: State; o: Options): bool {.raises.} =
  ## Runs the code of -e and -l.
  let last = if o.script > 0: o.script else: o.args.len
  var i = 1
  while i < last:
    let a = o.args[i]
    if a == "-W": warning(L, "@on", false)
    elif a[1] == 'e' or a[1] == 'l':
      var text = substr(a, 2)
      if text.len == 0:
        inc i
        text = o.args[i]
      let ok = if a[1] == 'e': runString(L, o, text, "=(command line)") else: runLibrary(L, o, text)
      if not ok: return false
    inc i
  result = true

proc runInit(L: State; o: Options): bool {.raises.} =
  ## The code in an environment variable, or in the file that it names.
  var name = "LUA_INIT_5_4"
  var code = ""
  if not environment(name, code):
    name = "LUA_INIT"
    if not environment(name, code): return true
  result = if code.len > 0 and code[0] == '@': runFile(L, o, substr(code, 1), false)
    else: runString(L, o, code, "=" & name)

proc scriptArguments(L: State): seq[Value] {.raises.} =
  let t = getStr(L.g.globals, "arg")
  result = @[]
  if t.kind != kTable: failPlain(L, "'arg' is not a table")
  let count = int(cast[int32](lengthOf(L, t)))
  if count >= 1_000_000: failPlain(L, "stack overflow (too many arguments to script)")
  for i in 1 .. count: result.add getInt(t.t, i)

proc runScript(L: State; o: Options; name: string; isStdin: bool): bool {.raises.} =
  var error = ""
  let f = loadFile(L, name, isStdin, vTable(L.g.globals), error)
  if f.kind == kNil:
    complain(o.program, error)
    return false
  var arguments: seq[Value] = @[]
  try: arguments = scriptArguments(L)
  except:
    complain(o.program, errorText(L, L.err))
    return false
  result = callFunction(L, o, f, arguments)

proc runAll(L: State; o: Options): bool {.raises.} =
  if not o.ignoresEnvironment and not runInit(L, o): return false
  if not runOptions(L, o): return false
  if o.script > 0:
    let name = o.args[o.script]
    let isStdin = name == "-" and o.args[o.script - 1] != "--"
    if not runScript(L, o, name, isStdin): return false
  if o.isInteractive: interact(L, o)
  elif o.script == 0 and not o.hasCode and not o.showsVersion:
    if int(cIsatty(0)) != 0:
      showVersion()
      interact(L, o)
    else: return runFile(L, o, "", true) or true
  result = true

proc openLibraries(L: State; o: Options) =
  openBase(L)
  if o.ignoresEnvironment: setStr(L.g.registry, "LUA_NOENV", vBool(true))
  openPackage(L)
  openCoroutine(L)
  openTable(L)
  openIo(L)
  openOs(L)
  openString(L)
  openMath(L)
  openUtf8(L)
  openDebug(L)
  register(L.g.registry, "message handler", messageHandler)
  register(L.g.registry, "lua", luaPcall, spXpcall)
  let arguments = newTable()
  for i in 0 ..< o.args.len: set(arguments, vInt(i - o.script), vStr(o.args[i]))
  setStr(L.g.globals, "arg", vTable(arguments))
  L.g.mode = "generational"

proc main(): int =
  var o = Options(program: paramStr(0), args: @[], script: 0, isInteractive: false,
    showsVersion: false, hasCode: false, ignoresEnvironment: false)
  if o.program.len == 0: o.program = "lua"
  for i in 0 .. paramCount(): o.args.add paramStr(i)
  when canCompile:
    if o.args.len > 1 and o.args[1] == "compile": return compileCommand(o.args)
  let bad = readOptions(o)
  if bad > 0:
    showUsage(o, o.args[bad])
    return 1
  if o.showsVersion: showVersion()
  let L = newMainState()
  openLibraries(L, o)
  result = 1
  try:
    if runAll(L, o): result = 0
  except: discard
  finishState(L)
  if openProcesses == 0 and not defined(lengi): exitWith result         # the system takes the memory back at once
  closeState(L)

let status = main()
GC_fullCollect()        # what is left refers to itself
exitWith status
