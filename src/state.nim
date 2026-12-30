# The stack of a Lua thread, its frames, and errors.
#
# An error travels as an exception of Nimony: `raises` returns an error code from every proc on the way, and the Lua
# value waits in State.err. The check after a call is cheap (15 instructions for a call that may raise,
# 16 with a bool as result), and catching costs 11. `pcall` is a frame like any other, it needs no nested interpreter.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, names, lexer, tables, bytes, opcodes

const
  MaxStack = 1_000_000
  MaxText* = 0x7FFFFFFF  ## bytes of a string that a function of the library makes
  HandlerStack = 5_000    ## more places for a message handler
  Spare* = 20              ## free places above the registers of each frame, for native functions and calls
  MaxDepth* = 199         ## nested calls of the interpreter

const eventNames*: array[Event, string] =
  ["index", "newindex", "call", "len", "eq", "lt", "le", "concat", "unm", "bnot", "add", "sub", "mul", "mod", "pow",
   "div", "idiv", "band", "bor", "bxor", "shl", "shr", "close", "gc", "mode", "tostring", "name", "pairs", "metatable"]

const statusNames*: array[Status, string] = ["suspended", "running", "normal", "dead"]

proc newState*(g: Global; size: int): State =
  result = State(stack: newSeqOf[Value](size, vNil()), top: 0, frames: newSeqOf[Frame](4, default(Frame)), nf: 0,
    tbc: @[], err: vNil(), depth: 0, guards: 0, nest: 0, status: stSuspended, yielded: false, nyield: 0, failed: false,
    handling: 0, shield: 0, handled: false, handlerOverflow: false, mark: 0,
    inHook: false, hookMask: 0'i32, hooks: nil, g: g)

const SmallMemory = 8 shl 20

proc collectCycles*(g: Global) =
  ## The collector of Nimony starts by itself after a number of objects that lost a reference, however large the live
  ## data is that it has to go through. Here it waits until the memory in use has doubled, like the original.
  GC_fullCollect()
  reached = NoCollection
  GC_disableOrc()
  g.memoryLimit = max(2 * usedMemory(), SmallMemory)

proc newMainState*(): State =
  GC_disableOrc()
  let g = Global(globals: newTable(), registry: newTable(), metas: newSeqOf[LuaTable](ord(high(Kind)) + 1, nil),
    names: newSeqOfCap[StrObj](ord(high(Event)) + 1), kindNames: @[], statusNames: @[],
    hookNames: @[], main: nil, quiet: vNil(), mode: "incremental",
    random: [0'u64, 0'u64, 0'u64, 0'u64],
    final: @[], pending: @[], countdown: 2000, given: 2000, memoryLimit: SmallMemory, nextProbe: 0, probeSteps: 0, stepCredit: 0,
    needsMarks: false, isStopped: false,
    isBusy: false,
    isClosing: false, pause: 200, stepMul: 100, stepSize: 13, minorMul: 20, majorMul: 100, warnings: wnOff)
  for e in low(Event) .. high(Event): g.names.add sharedText(vStr("__" & eventNames[e])).s
  for k in low(Kind) .. high(Kind): g.kindNames.add newStr(kindName(k))
  for s in low(Status) .. high(Status): g.statusNames.add newStr(statusNames[s])
  for text in ["call", "tail call", "return", "line", "count"]: g.hookNames.add sharedText(vStr(text)).s
  result = newState(g, 256)
  result.status = stRunning
  g.main = result
  pin(g.globals, result)

# ---- metatables ----

proc metatable*(L: State; v: Value): LuaTable {.inline.} =
  if v.kind == kTable: v.t.meta elif v.kind == kUserdata: v.ud.meta else: L.g.metas[ord(v.kind)]

proc fieldOf*(L: State; m: LuaTable; e: Event): ptr Value =
  ## The field of the metatable `m`, nil if there is none.
  if m == nil: return nil
  result = findStr(m, rawData(L.g.names)[ord(e)])
  if result != nil and result.kind == kNil: result = nil

proc hasEvent*(L: State; m: LuaTable; flag: Missing): bool {.inline.} =
  ## Only cache a missing key. A nil value in an existing node can change without an insertion.
  const events: array[Missing, Event] = [evGc, evMode, evNewindex, evLen]
  result = false
  if flag in m.e.missing: return false
  let p = findStr(m, rawData(L.g.names)[ord(events[flag])])
  if p == nil: m.e.missing.incl flag
  else: result = p.kind != kNil

proc eventOf*(L: State; v: Value; e: Event): ptr Value =
  ## The metamethod of `v`, nil if there is none. It stays in the metatable.
  if v.kind == kTable: fieldOf(L, v.t.meta, e)
  elif v.kind == kUserdata: fieldOf(L, v.ud.meta, e)
  else: fieldOf(L, rawData(L.g.metas)[ord(v.kind)], e)

proc metamethod*(L: State; v: Value; e: Event): Value =
  let p = eventOf(L, v, e)
  result = if p == nil: vNil() else: p[]

proc typeNameOf*(L: State; v: Value): string =
  ## The field `__name` of the metatable, or the type.
  let name = metamethod(L, v, evName)
  result = if (v.kind == kTable or v.kind == kUserdata) and name.kind == kStr: name.s.s else: typeName(v)

# ---- errors and the stack ----

const NoMemory* = "not enough memory"

proc raiseValue*(L: State; v: Value) {.raises, noreturn.} =
  ## The original knows the error of the allocator by its text, whoever raises it, and calls no message handler for it.
  L.handled = v.kind == kStr and v.s.s == NoMemory
  L.err = v
  raise Failure

const InsSize = sizeof(Ins)

proc pcOf*(L: State; f: ptr Frame): int =
  ## The number of the instruction behind the one that runs in the frame of a Lua function.
  let first = cast[int](rawData(L.stack[f.fn].cl.p.code))
  result = (cast[int](f.ip) - first) div InsSize + 1

proc setPc*(L: State; f: ptr Frame; pc: int) =
  let code = rawData(L.stack[f.fn].cl.p.code)
  f.ip = cast[ptr Ins](cast[int](code) + (pc - 1) * InsSize)

proc currentLine*(L: State; frame: int): int =
  ## 0 if the frame does not belong to a Lua function, -1 without debug information.
  let f = addr L.frames[frame]
  if f.kind != fkLua: return 0
  let p {.cursor.} = L.stack[int(f.fn)].cl.p
  let pc = max(pcOf(L, f) - 1, 0)
  result = if pc < p.lines.len: int(p.lines[pc]) else: -1

proc where*(L: State; frame: int): string =
  ## "file:line: " for a Lua function, else empty.
  if frame < 0 or L.frames[frame].kind != fkLua: return ""
  let line = currentLine(L, frame)
  if line <= 0: return ""
  let p {.cursor.} = L.stack[int(L.frames[frame].fn)].cl.p
  result = chunkId(p.source) & ":" & $line & ": "

proc fail*(L: State; msg: string) {.raises, noreturn.} =
  ## An error in the running function. `pc` of its frame must be up to date.
  var place = where(L, L.nf - 1)
  if place.len == 0 and L.nf > 0 and currentLine(L, L.nf - 1) < 0: place = "?:-1: "
  raiseValue(L, vStr(place & msg))

proc failNative*(L: State; msg: string) {.raises, noreturn.} =
  ## An error that a native function reports about its call.
  raiseValue(L, vStr(where(L, L.nf - 2) & msg))

proc failPlain*(L: State; msg: string) {.raises, noreturn.} =
  ## Without a position.
  raiseValue(L, vStr(msg))

proc checkMemory*(L: State; size: int) {.raises.} =
  ## Everything large asks for itself, everything small in `collectStep`.
  if not hasMemory(size):
    collectCycles(L.g)
    if not hasMemory(size): failPlain(L, NoMemory)

proc checkGrowth*(L: State; len: int; next: var int) {.raises.} =
  ## For a string that grows. `next` is 0 at the beginning.
  if len >= next:
    if next > 0: checkMemory(L, len * 3)
    next = max(len * 2, 1 shl 20)

proc insert*(L: State; t: LuaTable; k, v: Value) {.raises.} =
  ## t[k] = v, where `k` is neither nil nor NaN.
  # An existing slot, even a nil one, cannot grow the table.
  let size = memoryToAdd(t)
  if size > 0 and v.kind != kNil and find(t, k) == nil: checkMemory(L, size)
  set(t, k, v)

proc addKey*(L: State; t: LuaTable; k: Value; v: ptr Value; isTemporary: bool) {.raises.} =
  ## For a string, integer or object that `t` does not have.
  if v.kind != kNil: checkMemory(L, memoryToAdd(t))
  addKey(t, k, v, isTemporary)

proc insertInt*(L: State; t: LuaTable; k: int64; v: Value) {.raises.} =
  let p = findInt(t, k)
  if p != nil: store(t, p, v) else: insert(L, t, vInt(k), v)

proc moreThan(count: int): int =
  ## The next size of an array that grows. Large ones grow by half: the memory of the smaller ones before stays with the
  ## allocator, and after some steps they are together large enough for a new one.
  result = if count < 1 shl 13: count * 2 else: count + count div 2

proc growStack(L: State; size: int) {.raises, noinline.} =
  let limit = if L.handling > 0: MaxStack + HandlerStack else: MaxStack
  if L.handling > 0 and size > limit:
    L.handlerOverflow = true
    failPlain(L, "error in error handling")
  if size > limit: fail(L, "stack overflow")
  checkMemory(L, L.stack.len * 3 * sizeof(Value))
  grow(L.stack, max(size + Spare, min(moreThan(L.stack.len), limit + Spare)), vNil())

proc dropHandlerStack*(L: State) =
  ## The next overflow needs the additional places again.
  if L.handling == 0 and L.stack.len > MaxStack + Spare: shrink(L.stack, MaxStack + Spare)

proc ensureStack*(L: State; size: int) {.raises, inline.} =
  ## Room up to place `size`. May move the stack.
  if unlikely(size + Spare > L.stack.len): growStack(L, size)

proc hasRoom*(L: State; count: int): bool {.inline.} =
  ## Can so many values be pushed?
  L.top + count <= MaxStack

proc startPosition*(i: int64; len: int): int64 =
  ## The first position of a range in a string or its end. Negative numbers count from the end.
  if i > 0: i
  elif i == 0 or i < -int64(len): 1'i64
  else: int64(len) + i + 1

proc push*(L: State; v: sink Value) {.raises, inline.} =
  if L.top >= L.stack.len: ensureStack(L, L.top + 1)
  rawData(L.stack)[L.top] = v
  inc L.top

proc growFrames(L: State) {.noinline.} = growUnsafe(L.frames, moreThan(L.nf))    # `fill` writes all of a frame

proc newFrame*(L: State): ptr Frame {.inline.} =
  if L.nf == L.frames.len: growFrames(L)
  result = addr rawData(L.frames)[L.nf]
  inc L.nf

proc frameAfter*(L: State; frame: ptr Frame): ptr Frame {.inline.} =
  ## Like `newFrame`, `frame` is the one at the top. The address does not depend on the count, which was often written
  ## just before.
  if L.nf == L.frames.len: result = newFrame(L)
  else:
    result = cast[ptr Frame](cast[int](frame) + sizeof(Frame))
    inc L.nf

proc fill*(f: ptr Frame; kind: FrameKind; fn, base, nres, nvar: int; link: Link; isQuick: bool) {.inline.} =
  f.kind = kind
  f.link = link
  f.flags = {}
  f.isQuick = isQuick
  f.places = packed(base, fn)
  f.counts = packed(nres, nvar)

proc pushFrame*(L: State; kind: FrameKind; fn, base, nres, nvar: int; link: Link) {.inline.} =
  let f = newFrame(L)
  fill(f, kind, fn, base, nres, nvar, link, false)
  if kind == fkLua: setPc(L, f, 0)

# ---- messages about operands ----

proc nameOf(L: State; reg: int): string =
  ## Describes a register of the running function. -1 is a value without a name, -2 the first upvalue.
  if L.nf == 0: return ""
  let f = addr L.frames[L.nf - 1]
  if f.kind != fkLua or reg == -1: return ""
  let p {.cursor.} = L.stack[int(f.fn)].cl.p
  if reg < -1: return " (upvalue '" & p.upvals[-2 - reg].name & "')"
  result = describe(registerName(p, pcOf(L, f) - 1, reg))

proc typeError*(L: State; v: Value; reg: int; action: string) {.raises, noreturn.} =
  fail(L, "attempt to " & action & " a " & typeNameOf(L, v) & " value" & nameOf(L, reg))

proc integerError*(L: State; reg: int) {.raises, noreturn.} =
  fail(L, "number" & nameOf(L, reg) & " has no integer representation")

proc callError*(L: State; v: Value) {.raises, noreturn.} =
  var name = ""
  if L.nf > 0 and L.frames[L.nf - 1].kind == fkLua:
    let f = addr L.frames[L.nf - 1]
    let p {.cursor.} = L.stack[int(f.fn)].cl.p
    name = describe(calledName(p, pcOf(L, f) - 1))
  fail(L, "attempt to call a " & typeNameOf(L, v) & " value" & name)

proc libraryName*(L: State; f: Value): string =
  ## "string.rep" for a function that a loaded library has, the name of a module that is a function, else empty.
  result = ""
  let loaded = getStr(L.g.registry, "_LOADED")
  if loaded.kind != kTable: return
  for i in 0 ..< nodeCount(loaded.t):
    let lib = nodeAt(loaded.t, i)
    if lib.kind != kkStr: continue
    if lib.val.kind == f.kind and address(lib.val) == address(f): return lib.s.s
    if lib.val.kind != kTable: continue
    for j in 0 ..< nodeCount(lib.val.t):
      let entry = nodeAt(lib.val.t, j)
      if entry.kind == kkStr and entry.val.kind == f.kind and address(entry.val) == address(f):
        return if lib.s.s == "_G": entry.s.s else: lib.s.s & "." & entry.s.s

proc nativeName*(L: State; isMethod: var bool): string =
  ## The name of the running native function as its caller uses it.
  isMethod = false
  let caller = L.nf - 2
  if caller >= 0 and L.frames[caller].kind == fkLua:
    let p {.cursor.} = L.stack[int(L.frames[caller].fn)].cl.p
    let n = calledName(p, pcOf(L, addr L.frames[caller]) - 1)
    isMethod = n.kind == "method"
    if n.kind.len > 0: return n.name
  let v {.cursor.} = L.stack[int(L.frames[L.nf - 1].fn)]
  result = libraryName(L, v)
  if result.len == 0: result = "?"

proc variableName*(L: State; reg: int): string =
  let f = addr L.frames[L.nf - 1]
  let p {.cursor.} = L.stack[int(f.fn)].cl.p
  result = registerName(p, pcOf(L, f), reg).name
  if result.len == 0: result = "(temporary)"            # a chunk without debug information
