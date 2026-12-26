# The library `debug`, and the list of calls that an error shows.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import opcodes, value, numbers, tables, state, lexer, names, vm, collector, baselib, args, files, chunks

# ---- levels ----

proc isHidden(L: State; frame: int): bool =
  ## The protected call around a finalizer.
  let f = addr L.frames[frame]
  if f.kind != fkPcall or frame == 0: return false
  let v {.cursor.} = L.stack[int(f.fn)]
  result = v.kind == kNative and v.nat.name.len == 0

proc frameOf(L: State; level: int64): int =
  ## Level 0 is the running function. -1 if there is no such level.
  result = L.nf - 1
  var left = level
  if level < 0: return -1
  while result >= 0:
    if not isHidden(L, result):
      if left == 0: return
      dec left
    dec result

proc functionOf(L: State; frame: int): Value =
  ## The place of the function holds a result when a protected call has ended with an error.
  let v = L.stack[int(L.frames[frame].fn)]
  result = if v.kind == kClosure or v.kind == kNative: v else: vNil()

proc currentPc(L: State; frame: int): int = max(pcOf(L, addr L.frames[frame]) - 1, 0)

proc callerName(L: State; frame: int): Name =
  ## The name that the caller uses for the function.
  result = Name(kind: "", name: "")
  if ffTail in L.frames[frame].flags or frame == 0: return
  let c = if isHidden(L, frame - 1): frame - 2 else: frame - 1
  if c < 0: return
  let f = addr L.frames[c]
  if ffHook in f.flags: return Name(kind: "hook", name: "?")
  if ffFinalizer in f.flags: return Name(kind: "metamethod", name: "__gc")
  if f.kind == fkLua: result = calledName(L.stack[int(f.fn)].cl.p, currentPc(L, c))

# ---- traceback ----

proc functionName(L: State; frame: int): string =
  let f = functionOf(L, frame)
  let library = if f.kind == kNil: "" else: libraryName(L, f)
  if library.len > 0: return "function '" & library & "'"
  let n = callerName(L, frame)
  if n.kind.len > 0: return n.kind & " '" & n.name & "'"
  if f.kind != kClosure: return "?"
  let p {.cursor.} = f.cl.p
  if p.lineDefined == 0: "main chunk" else: "function <" & chunkId(p.source) & ":" & $p.lineDefined & ">"

proc traceback*(L: State; msg: string; hasMsg: bool; level: int64): string =
  const First = 10
  const Last = 11
  result = if hasMsg: msg & "\n" else: ""
  result.add "stack traceback:"
  var count = 0
  for i in 0 ..< L.nf:
    if not isHidden(L, i): inc count
  let skipped = int64(count) - level - First - Last
  var at = level
  while at < int64(count):
    if skipped > 1 and at == level + First:
      result.add "\n\t...\t(skipping " & $(skipped - 1) & " levels)"
      at = at + skipped
      continue
    let frame = frameOf(L, at)
    if frame < 0: break
    let f = functionOf(L, frame)
    result.add "\n\t"
    if f.kind == kClosure:
      result.add chunkId(f.cl.p.source) & ":"
      let line = currentLine(L, frame)
      if line > 0: result.add $line & ":"
    else: result.add "[C]:"
    result.add " in " & functionName(L, frame)
    if ffTail in L.frames[frame].flags: result.add "\n\t(...tail calls...)"
    inc at

proc threadArgument(L: State; base, n: int; skip: var int): State =
  ## An optional thread comes before the other arguments.
  if n > 0 and L.stack[base].kind == kThread:
    skip = 1
    result = L.stack[base].th
  else:
    skip = 0
    result = L

proc debugTraceback(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  let msg = optional(L, base, n, skip + 1)
  result = 1
  if msg.kind != kStr and msg.kind != kNil and not isNumber(msg):
    push(L, msg)
    return
  let level = optionalInt(L, base, n, skip + 2, (if th == L: 1 else: 0))
  let text = if msg.kind == kStr: msg.s.s elif msg.kind == kNil: "" else: numberToText(msg)
  push(L, vStr(traceback(th, text, msg.kind != kNil, level)))

# ---- getinfo ----

proc addSource(t: LuaTable; f: Value) =
  var source = "=[C]"
  var first = -1
  var last = -1
  var what = "C"
  if f.kind == kClosure:
    let p {.cursor.} = f.cl.p
    source = p.source
    first = p.lineDefined
    last = p.lastLine
    what = if first == 0: "main" else: "Lua"
  setStr(t, "short_src", vStr(chunkId(source)))
  setStr(t, "source", vStr(source))
  setStr(t, "linedefined", vInt(first))
  setStr(t, "lastlinedefined", vInt(last))
  setStr(t, "what", vStr(what))

proc addCounts(t: LuaTable; f: Value) =
  let isLua = f.kind == kClosure
  setStr(t, "nups", vInt(if isLua: f.cl.up.len elif f.kind == kNative: f.nat.up.len else: 0))
  setStr(t, "nparams", vInt(if isLua: f.cl.p.numParams else: 0))
  setStr(t, "isvararg", vBool(not isLua or f.cl.p.isVararg))

proc addName(L: State; t: LuaTable; frame: int) =
  let n = if frame >= 0: callerName(L, frame) else: Name(kind: "", name: "")
  if n.kind.len > 0: setStr(t, "name", vStr(n.name))
  setStr(t, "namewhat", vStr(n.kind))

proc addTransfer(L: State; t: LuaTable; frame: int) =
  let isKnown = frame >= 0 and L.hooks != nil and frame == L.hooks.transferFrame
  setStr(t, "ftransfer", vInt(if isKnown: L.hooks.transferFirst else: 0))
  setStr(t, "ntransfer", vInt(if isKnown: L.hooks.transferCount else: 0))

proc addLines(t: LuaTable; f: Value) =
  ## All lines with an instruction.
  if f.kind != kClosure: return
  let lines = newTable()
  let p {.cursor.} = f.cl.p
  for i in 0 ..< p.lines.len:
    if p.lines[i] > 0'i32: setInt(lines, int64(p.lines[i]), vBool(true))
  setStr(t, "activelines", vTable(lines))

proc debugGetInfo(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  let options = optionalString(L, base, n, skip + 2, "flnSrtu")
  if options.len > 0 and options[0] == '>': argError(L, skip + 2, "invalid option '>'")
  var f = optional(L, base, n, skip + 1)
  var frame = -1
  if f.kind != kClosure and f.kind != kNative:
    frame = frameOf(th, checkInt(L, base, n, skip + 1))
    if frame < 0:
      push(L, vNil())
      return 1
    f = functionOf(th, frame)
  let t = newTable()
  for c in options:
    case c
    of 'S': addSource(t, f)
    of 'l': setStr(t, "currentline", vInt(if frame >= 0 and f.kind == kClosure: currentLine(th, frame) else: -1))
    of 'u': addCounts(t, f)
    of 'n': addName(th, t, frame)
    of 'r': addTransfer(th, t, frame)
    of 't': setStr(t, "istailcall", vBool(frame >= 0 and ffTail in th.frames[frame].flags))
    of 'L': addLines(t, f)
    of 'f': setStr(t, "func", f)
    else: argError(L, skip + 2, "invalid option")
  push(L, vTable(t))
  result = 1

# ---- variables ----

proc localAt(L: State; frame: int; n: int64; name: var string): int =
  ## The place of variable `n`, or -1. Negative numbers are the extra arguments.
  let f = addr L.frames[frame]
  let isLua = f.kind == fkLua
  let base = if f.kind == fkLua: int(f.base) else: int(f.fn) + 1
  if n < 0:
    if not isLua or -n > int64(int(f.nvar)): return -1
    name = "(vararg)"
    return int(f.base) - int(f.nvar) - int(n) - 1
  let limit = if frame == L.nf - 1: L.top else: int(L.frames[frame + 1].fn)
  name = ""
  if isLua:
    var left = n
    let p {.cursor.} = L.stack[int(f.fn)].cl.p
    let pc = currentPc(L, frame)
    for i in 0 ..< p.locVars.len:
      let v = addr p.locVars[i]
      if v.startPc <= pc and pc < v.endPc:
        dec left
        if left == 0:
          name = v.name
          return base + v.reg
  if n <= 0 or int64(limit - base) < n: return -1
  name = if isLua: "(temporary)" else: "(C temporary)"
  result = base + int(n) - 1

proc debugGetLocal(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  let number = checkInt(L, base, n, skip + 2)
  let f = optional(L, base, n, skip + 1)
  if f.kind == kClosure and number > 0 and number <= int64(min(f.cl.p.numParams, f.cl.p.locVars.len)):
    push(L, vStr(f.cl.p.locVars[int(number) - 1].name))
    return 1
  if f.kind == kClosure or f.kind == kNative:
    push(L, vNil())
    return 1
  let frame = frameOf(th, checkInt(L, base, n, skip + 1))
  if frame < 0: argError(L, skip + 1, "level out of range")
  var name = ""
  let at = localAt(th, frame, number, name)
  if at < 0:
    push(L, vNil())
    return 1
  let v = th.stack[at]
  push(L, vStr(name))
  push(L, (if v.kind == kCell: v.cell.v else: v))
  result = 2

proc debugSetLocal(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  let frame = frameOf(th, checkInt(L, base, n, skip + 1))
  let number = checkInt(L, base, n, skip + 2)
  if frame < 0: argError(L, skip + 1, "level out of range")
  checkAny(L, base, n, skip + 3)
  var name = ""
  let at = localAt(th, frame, number, name)
  if at < 0: push(L, vNil())
  else:
    let v = L.stack[base + skip + 2]
    if th.stack[at].kind == kCell: th.stack[at].cell.v = v
    else: th.stack[at] = v
    push(L, vStr(name))
  result = 1

proc upvalueCount(f: Value): int64 = int64(if f.kind == kClosure: f.cl.up.len else: f.nat.up.len)

proc upvalueName(p: Proto; i: int): string =
  result = p.upvals[i - 1].name
  if result == "?": result = "(no name)"        # a chunk without debug information

proc debugGetUpvalue(L: State; base, n: int): int {.nimcall, raises.} =
  let i = checkInt(L, base, n, 2)
  checkFunction(L, base, n, 1)
  let f = L.stack[base]
  if i < 1 or i > upvalueCount(f): return 0
  if f.kind == kClosure:
    push(L, vStr(upvalueName(f.cl.p, int(i))))
    push(L, f.cl.up.data[int(i) - 1].v)
  else:
    push(L, vStr(""))
    push(L, f.nat.up[int(i) - 1])
  result = 2

proc debugSetUpvalue(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 3)
  let i = checkInt(L, base, n, 2)
  checkFunction(L, base, n, 1)
  let f = L.stack[base]
  if i < 1 or i > upvalueCount(f): return 0
  if f.kind == kClosure:
    f.cl.up.data[int(i) - 1].v = L.stack[base + 2]
    push(L, vStr(upvalueName(f.cl.p, int(i))))
  else: return 0            # native functions rely on the types of their values
  result = 1

proc debugUpvalueId(L: State; base, n: int): int {.nimcall, raises.} =
  let i = checkInt(L, base, n, 2)
  checkFunction(L, base, n, 1)
  let f = L.stack[base]
  if i < 1 or i > upvalueCount(f): push(L, vNil())
  elif f.kind == kClosure: push(L, vLight(address(vCell(f.cl.up.data[int(i) - 1]))))
  else: push(L, vLight(address(f) + uint(i)))
  result = 1

proc checkUpvalue(L: State; base, n, arg: int): int {.raises.} =
  let i = checkInt(L, base, n, arg + 1)
  checkFunction(L, base, n, arg)
  if i < 1 or i > upvalueCount(L.stack[base + arg - 1]): argError(L, arg + 1, "invalid upvalue index")
  result = int(i) - 1

proc debugUpvalueJoin(L: State; base, n: int): int {.nimcall, raises.} =
  let a = checkUpvalue(L, base, n, 1)
  let b = checkUpvalue(L, base, n, 3)
  if L.stack[base].kind != kClosure: argError(L, 1, "Lua function expected")
  if L.stack[base + 2].kind != kClosure: argError(L, 3, "Lua function expected")
  let cell = L.stack[base + 2].cl.up.data[b]
  L.stack[base].cl.up.data[a] = cell
  result = 0

# ---- hooks ----

const HookKey = "_HOOKKEY"

proc rememberHook(L, th: State) =
  ## The registry has a table of the hooks of all threads, as in the original.
  let v = getStr(L.g.registry, HookKey)
  var hooks: LuaTable = if v.kind == kTable: v.t else: nil
  if hooks == nil:
    if th.hookMask == 0: return
    hooks = newTable()
    let meta = newTable()
    setStr(meta, "__mode", vStr("k"))
    setMeta(L, vTable(hooks), meta)
    setStr(L.g.registry, HookKey, vTable(hooks))
  set(hooks, vThread(th), (if th.hookMask == 0: vNil() else: th.hooks.fn))

proc debugSetHook(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  result = 0
  th.hookMask = 0
  if th.hooks != nil: th.hooks.fn = vNil()
  rememberHook(L, th)
  if isAbsent(L, base, n, skip + 1): return
  let events = checkString(L, base, n, skip + 2)
  checkFunction(L, base, n, skip + 1)
  let count = int(cast[int32](optionalInt(L, base, n, skip + 3, 0)))
  var mask = 0
  for c in events:
    case c
    of 'c': mask = mask or MaskCall
    of 'r': mask = mask or MaskReturn
    of 'l': mask = mask or MaskLine
    else: discard
  if count > 0: mask = mask or MaskCount
  if mask == 0: return
  if th.hooks == nil:
    th.hooks = Hooks(fn: vNil(), count: 0, base: 0, oldPc: 0, trap: @[ins(opTrap, 0, 0, 0)], trapAt: 0, transferFrame: -1,
      transferFirst: 0, transferCount: 0)
  th.hooks.fn = L.stack[base + skip]
  th.hooks.base = count
  th.hooks.count = count
  th.hookMask = int32(mask)
  for i in 0 ..< th.nf: th.frames[i].isQuick = false
  rememberHook(L, th)

proc debugGetHook(L: State; base, n: int): int {.nimcall, raises.} =
  var skip = 0
  let th = threadArgument(L, base, n, skip)
  if th.hookMask == 0:
    push(L, vNil())
    return 1
  var events = ""
  if (th.hookMask and MaskCall) != 0: events.add 'c'
  if (th.hookMask and MaskReturn) != 0: events.add 'r'
  if (th.hookMask and MaskLine) != 0: events.add 'l'
  push(L, th.hooks.fn)
  push(L, vStr(events))
  push(L, vInt(th.hooks.base))
  result = 3

# ---- the rest ----

proc debugGetMetatable(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  let m = metatable(L, L.stack[base])
  push(L, (if m == nil: vNil() else: vTable(m)))
  result = 1

proc debugSetMetatable(L: State; base, n: int): int {.nimcall, raises.} =
  let m = optional(L, base, n, 2)
  if n < 2 or (m.kind != kNil and m.kind != kTable): argTypeError(L, base, n, 2, "nil or table")
  let meta: LuaTable = if m.kind == kTable: m.t else: nil
  setMeta(L, L.stack[base], meta)
  push(L, L.stack[base])
  result = 1

proc debugGetUserValue(L: State; base, n: int): int {.nimcall, raises.} =
  ## Files have none.
  discard optionalInt(L, base, n, 2, 1)
  push(L, vNil())
  result = 1

proc debugSetUserValue(L: State; base, n: int): int {.nimcall, raises.} =
  discard optionalInt(L, base, n, 3, 1)
  if optional(L, base, n, 1).kind != kUserdata: argTypeError(L, base, n, 1, "userdata")
  checkAny(L, base, n, 2)
  push(L, vNil())
  result = 1

proc debugGetRegistry(L: State; base, n: int): int {.nimcall, raises.} =
  push(L, vTable(L.g.registry))
  result = 1

proc debugSetCStackLimit(L: State; base, n: int): int {.nimcall, raises.} =
  ## Without effect, as in the original.
  discard checkInt(L, base, n, 1)
  push(L, vInt(200))
  result = 1

proc debugLoop(L: State; base, n: int): int {.nimcall, raises.} =
  ## Executes lines from stdin until "cont".
  result = 0
  while true:
    complain("lua_debug> ")
    var line = ""
    if not readLineOf(cStdin, line) or line == "cont": return
    var error = ""
    let f = loadChunk(L, line, "=(debug command)", vTable(L.g.globals), error)
    if f.kind != kNil:
      let fn = L.top
      push(L, L.g.quiet)
      push(L, f)
      let ok = protectedCall(L, fn, 0)
      if not ok: error = display(L, L.stack[fn + 1])
      L.top = fn
    if error.len > 0: complain(error & "\n")

proc openDebug*(L: State) =
  let t = library(L, "debug")
  register(t, "debug", debugLoop)
  register(t, "getuservalue", debugGetUserValue)
  register(t, "gethook", debugGetHook)
  register(t, "getinfo", debugGetInfo)
  register(t, "getlocal", debugGetLocal)
  register(t, "getregistry", debugGetRegistry)
  register(t, "getmetatable", debugGetMetatable)
  register(t, "getupvalue", debugGetUpvalue)
  register(t, "upvaluejoin", debugUpvalueJoin)
  register(t, "upvalueid", debugUpvalueId)
  register(t, "setuservalue", debugSetUserValue)
  register(t, "sethook", debugSetHook)
  register(t, "setlocal", debugSetLocal)
  register(t, "setmetatable", debugSetMetatable)
  register(t, "setupvalue", debugSetUpvalue)
  register(t, "traceback", debugTraceback)
  register(t, "setcstacklimit", debugSetCStackLimit)
