# The interpreter.
#
# `run` executes instructions until the frame marked `lkFresh` returns. A call of a Lua function pushes a frame and goes
# on in the same loop, and so do `pcall`, `pairs` and metamethods. Only native functions that call back start `execute`
# again.
#
# When an instruction needs a metamethod, the call gets a place above the registers of the function. When it has
# returned, `finishOp` looks at the instruction again and does the rest, so nothing about the call waits on the native
# stack and a coroutine can stop inside. A coroutine is a State of its own. `resume` executes it, and `yield` leaves
# `execute` like an error does, but all frames stay.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, opcodes, tables, state, arith, collector, files, chunks, texts, bytes
from syntax import TooDeep

type Regs = ptr UncheckedArray[Value]

const MaxChain = 2000

proc startCall(L: State; fn, nargs, nres: int; link: Link): bool {.raises.}
proc call*(L: State; fn, nargs, nres: int) {.raises.}
proc protectedCall*(L: State; fn, nargs: int): bool {.raises.}

# ---- metamethods for instructions ----

proc metaPlace(L: State): int {.inline.} =
  ## Where the frame at the top calls metamethods. The place before it holds the number of operands of `..`.
  let f = addr rawData(L.frames)[L.nf - 1]
  result = int(f.base) + rawData(L.stack)[int(f.fn)].cl.p.maxStack + 1

proc currentIns(L: State): Ins {.inline.} = rawData(L.frames)[L.nf - 1].ip[]

proc setResult(L: State; v: Value) =
  let i = currentIns(L)
  L.stack[int(L.frames[L.nf - 1].base) + int(i.a)] = v

const Positive = {opEq, opLt, opLe, opEqK, opLtK, opLeK, opGtK, opGeK}         ## these jump if the comparison is true

proc jumpOn(L: State; i: Ins; cond: bool) =
  ## The rest of a comparison.
  let wanted = i.op in Positive
  let f = addr L.frames[L.nf - 1]
  if cond == wanted: setPc(L, f, pcOf(L, f) + int(i.b))

proc continueConcat(L: State; count: int) {.raises.}

proc finishOp(L: State) {.raises.} =
  ## The metamethod has returned: ends the instruction that called it.
  let i = currentIns(L)
  let f = addr L.frames[L.nf - 1]
  case i.op
  of opSetTabUp, opSetTable, opSetInt, opSetField: discard
  of opClose, opReturn:                     # perhaps there is another variable
    let pc = pcOf(L, f) - 1
    setPc(L, f, pc)
    if L.hookMask != 0: L.hooks.oldPc = -1 - pc
  of opConcat:
    let at = metaPlace(L)
    let count = int(L.stack[at - 1].i)
    moveValue(addr L.stack[int(f.base) + int(i.b) + count - 1], addr L.stack[at])
    continueConcat(L, count)
  else:
    let at = metaPlace(L)
    if i.op >= opEq and i.op <= opNotGeK:
      let isNegated = ffNegated in f.flags
      f.flags.excl ffNegated
      jumpOn(L, i, truthy(L.stack[at]) != isNegated)
    else: moveValue(addr L.stack[int(f.base) + int(i.a)], addr L.stack[at])

proc prepareLua(L: State; cl: Closure; fn, nargs: int; base, extra: var int) {.raises, alwaysInline.} =
  ## Room for the registers, and the arguments in their places.
  let p {.cursor.} = cl.p
  let np = p.numParams
  base = fn + 1
  extra = 0
  if likely(nargs == np):
    ensureStack(L, base + p.maxStack)
    return
  if p.isVararg and nargs > np:
    base = fn + 1 + nargs
    extra = nargs - np
  ensureStack(L, base + p.maxStack)
  let s = rawData(L.stack)
  if extra > 0:
    for i in 0 ..< np: moveValue(addr s[base + i], addr s[fn + 1 + i])
  else:
    for i in nargs ..< np: setNil(addr s[base + i])

proc enterLua(L: State; cl: Closure; fn, nargs, nres: int; link: Link) {.raises, inline.} =
  var base = 0
  var extra = 0
  prepareLua(L, cl, fn, nargs, base, extra)
  pushFrame(L, fkLua, fn, base, nres, extra, link)

proc reserveMeta(L: State; at: int; f, x, y: ptr Value; z: ptr Value = nil) {.raises, inline.} =
  ## Writes the function and its arguments to `at`. They may be in the stack, which may move.
  if likely(at + 4 + Spare <= L.stack.len):
    let s = rawData(L.stack)
    copyValue(addr s[at], f)
    copyValue(addr s[at + 1], x)
    copyValue(addr s[at + 2], y)
    if z != nil: copyValue(addr s[at + 3], z)
  else:
    var copies = [f[], x[], y[], (if z != nil: z[] else: vNil())]
    ensureStack(L, at + 4)
    for i in 0 .. 3: moveValue(addr L.stack[at + i], addr copies[i])

proc startMeta(L: State; f, x, y: ptr Value) {.raises.} =
  let at = metaPlace(L)
  reserveMeta(L, at, f, x, y)
  let g = addr rawData(L.stack)[at]
  if g.kind == kClosure: enterLua(L, g.cl, at, 2, 1, lkMeta)
  elif not startCall(L, at, 2, 1, lkMeta): finishOp(L)

proc binaryMeta(L: State; a, b: Value; e: Event): ptr Value =
  result = eventOf(L, a, e)
  if result == nil: result = eventOf(L, b, e)

proc stringArith(L: State; op: Op; nat: Native; a, b: Value): bool {.raises, noinline.} =
  ## Calculates with numbers in strings without a call of the metamethod. False if the call is needed, also for the
  ## message about a division by 0.
  var x = vNil()
  var y = vNil()
  if nat.up[0].i != int64(ord(op)) or not toNumber(a, x) or not toNumber(b, y): return false
  if (op == opMod or op == opIdiv) and y.kind == kInt and y.i == 0: return false
  var r = vNil()
  result = tryArith(L, op, x, y, r)
  if result: setResult(L, r)

proc startArith(L: State; op: Op; a, b: ptr Value; ra, rb: int) {.raises.} =
  if a.kind < kTable and b.kind < kTable:
    var r = vNil()
    if tryArith(L, op, a[], b[], r):
      setResult(L, r)
      return
  let f = binaryMeta(L, a[], b[], Event(ord(evAdd) + ord(op) - ord(opAdd)))
  if f == nil: arithError(L, op, a[], b[], ra, rb)
  if f.kind == kNative and f.nat.special == spStrArith and L.hookMask == 0 and stringArith(L, op, f.nat, a[], b[]): return
  startMeta(L, f, a, b)

proc startUnary(L: State; op: Op; v: ptr Value; reg: int) {.raises.} =
  var r = vNil()
  if tryUnary(op, v[], r): setResult(L, r)
  else:
    let f = eventOf(L, v[], (if op == opUnm: evUnm else: evBnot))
    if f == nil: unaryError(L, op, v[], reg)
    startMeta(L, f, v, v)

proc startLength(L: State; v: ptr Value; reg: int) {.raises.} =
  if v.kind == kStr: setResult(L, vInt(v.s.s.len))
  elif v.kind == kTable and v.t.meta != nil and not hasEvent(L, v.t.meta, noLen):
    setResult(L, vInt(length(v.t)))
  else:
    let f = eventOf(L, v[], evLen)
    if f != nil: startMeta(L, f, v, v)
    elif v.kind == kTable: setResult(L, vInt(length(v.t)))
    else: typeError(L, v[], reg, "get length of")

proc startOrder(L: State; a, b: ptr Value; strict: bool) {.raises.} =
  ## Numbers and strings are compared in `run`.
  let f = binaryMeta(L, a[], b[], (if strict: evLt else: evLe))
  if f == nil and not strict:
    let g = binaryMeta(L, b[], a[], evLt)
    if g != nil:
      L.frames[L.nf - 1].flags.incl ffNegated
      startMeta(L, g, b, a)
      return
  if f == nil: orderError(L, a[], b[])
  startMeta(L, f, a, b)

proc needsMeta(a, b: Value): bool {.inline.} =
  ## Is `==` of the two not decided without a metamethod?
  if a.kind == kTable and b.kind == kTable:
    address(a) != address(b) and (a.t.meta != nil or b.t.meta != nil)
  else: a.kind == kUserdata and b.kind == kUserdata and address(a) != address(b)

proc startEquals(L: State; a, b: ptr Value) {.raises.} =
  ## Two different tables or files.
  let f = binaryMeta(L, a[], b[], evEq)
  if f == nil: jumpOn(L, currentIns(L), false)
  else: startMeta(L, f, a, b)

proc continueConcat(L: State; count: int) {.raises.} =
  ## Joins the operands from the right. As many as possible at once, but a metamethod gets only two.
  let i = currentIns(L)
  let first = int(L.frames[L.nf - 1].base) + int(i.b)
  var n = count
  while n > 1:
    let s = cast[Regs](addr rawData(L.stack)[first])
    if canConcat(s[n - 2]) and canConcat(s[n - 1]):
      var k = n - 2
      while k > 0 and canConcat(s[k - 1]): dec k
      let size = joinedSize(s, k, n - k)
      checkMemory(L, size)
      s[k] = joined(s, k, n - k, size)
      n = k + 1
    else:
      let f = binaryMeta(L, s[n - 2], s[n - 1], evConcat)
      if f == nil:
        if canConcat(s[n - 2]): typeError(L, s[n - 1], int(i.b) + n - 1, "concatenate")
        typeError(L, s[n - 2], int(i.b) + n - 2, "concatenate")
      let at = metaPlace(L)
      ensureStack(L, at + 4)
      let now = rawData(L.stack)            # may have moved
      setInt(addr now[at - 1], n - 1)
      startMeta(L, f, addr now[first + n - 2], addr now[first + n - 1])
      return
  setResult(L, L.stack[first])

proc findIndex(L: State; t, k: Value; reg: int; r, holder: var Value): bool {.raises.} =
  ## True: `r` is t[k]. False: `r` is the function that has to be called with `holder` and `k`.
  holder = t
  for step in 0 ..< MaxChain:
    if holder.kind == kTable:
      let p = find(holder.t, k)
      if p != nil and p.kind != kNil:
        r = p[]
        return true
      r = metamethod(L, holder, evIndex)
      if r.kind == kNil: return true
    else:
      r = metamethod(L, holder, evIndex)
      if r.kind == kNil: typeError(L, holder, (if step == 0: reg else: -1), "index")
    if r.kind == kClosure or r.kind == kNative: return false
    holder = r
  fail(L, "'__index' chain too long; possible loop")

proc lookupSlot(t: LuaTable; k: StrObj; i: ptr Ins): ptr Value {.noinline.} =
  ## A field instruction remembers the last position in the hash part, never a pointer into it.
  result = findStr(t, k)
  if result != nil:
    let slot = (cast[int](result) - cast[int](t.e.nodes)) div sizeof(Node)
    if slot <= 0x7FFFFF: i.b = (i.b and 255'i32) or int32(slot shl 8)

proc fieldSlot(t: LuaTable; k: StrObj; i: ptr Ins): ptr Value {.alwaysInline.} =
  let slot = int(cast[uint32](i.b) shr 8)
  if likely(slot < nodeCount(t)):
    let n = nodeAt(t, slot)
    if likely(cast[uint](n.s) == cast[uint](k) and n.kind == kkStr): return addr n.val
  result = lookupSlot(t, k, i)

proc findField(L: State; t: LuaTable; k: StrObj; isMissing: var bool; site: ptr Ins): ptr Value =
  ## A field that `t` does not have, from the tables behind `__index`. Nil if there is none, which only `isMissing` makes
  ## certain: without it a function has to be called or the chain is long.
  var holder {.cursor.} = t
  isMissing = false
  for step in 0 ..< 8:
    if holder.meta == nil:
      isMissing = true
      return nil
    let next = findStr(holder.meta, L.g.names[ord(evIndex)])
    if next == nil or next.kind == kNil:
      isMissing = true
      return nil
    if next.kind != kTable: return nil
    holder = next.t
    result = if site != nil: fieldSlot(holder, k, site) else: findStr(holder, k)
    if result != nil and result.kind != kNil: return
  result = nil

proc startIndex(L: State; t, k: ptr Value; reg: int) {.raises.} =
  if t.kind == kTable:                  # the usual case: a function for a missing entry
    let f = fieldOf(L, t.t.meta, evIndex)
    if f != nil and f.kind == kClosure:
      let p = find(t.t, k[])
      if p == nil or p.kind == kNil:
        startMeta(L, f, t, k)
        return
  var r = vNil()
  var holder = vNil()
  if findIndex(L, t[], k[], reg, r, holder): setResult(L, r)
  else: startMeta(L, addr r, addr holder, k)

proc storeIndex(L: State; t, k, v: Value; reg: int; f, holder: var Value): bool {.raises.} =
  ## True: done. False: `f` has to be called with `holder`, `k` and `v`.
  holder = t
  for step in 0 ..< MaxChain:
    if holder.kind == kTable:
      let p = find(holder.t, k)
      if p != nil and p.kind != kNil:
        store(holder.t, p, v)
        return true
      f = metamethod(L, holder, evNewindex)
      if f.kind == kNil:
        if k.kind == kNil: fail(L, "table index is nil")
        if k.kind == kFloat and k.f != k.f: fail(L, "table index is NaN")
        if p != nil: store(holder.t, p, v)
        else: insert(L, holder.t, k, v)
        return true
    else:
      f = metamethod(L, holder, evNewindex)
      if f.kind == kNil: typeError(L, holder, (if step == 0: reg else: -1), "index")
    if f.kind == kClosure or f.kind == kNative: return false
    holder = f
  fail(L, "'__newindex' chain too long; possible loop")

proc startSetIndex(L: State; t, k, v: ptr Value; reg: int) {.raises.} =
  let at = metaPlace(L)
  if t.kind == kTable:                  # the usual cases: a key of another type, or a function for a new entry
    let p = find(t.t, k[])
    var f: ptr Value = nil
    if p == nil or p.kind == kNil: f = fieldOf(L, t.t.meta, evNewindex)
    if f == nil:
      if p != nil:
        store(t.t, p, v[])
        return
    elif f.kind == kClosure:
      reserveMeta(L, at, f, t, k, v)
      enterLua(L, L.stack[at].cl, at, 3, 0, lkMeta)
      return
  var f = vNil()
  var holder = vNil()
  if storeIndex(L, t[], k[], v[], reg, f, holder): return
  reserveMeta(L, at, addr f, addr holder, k, v)
  if not startCall(L, at, 3, 0, lkMeta): finishOp(L)

# ---- variables that are closed ----

proc closable(L: State; at: int): Value =
  ## A captured variable is in a cell.
  let v {.cursor.} = L.stack[at]
  result = if v.kind == kCell: v.cell.v else: v

proc addClosable(L: State; at: int) {.raises.} =
  let v = closable(L, at)
  if not truthy(v): return
  if metamethod(L, v, evClose).kind == kNil:
    fail(L, "variable '" & variableName(L, at - int(L.frames[L.nf - 1].base)) & "' got a non-closable value")
  L.tbc.add at

proc startClose(L: State; place: int; error: Value): bool {.raises.} =
  ## Calls the metamethod of the last variable at `place`. True if a Lua function was entered.
  let v = closable(L, pop(L.tbc))
  let f = metamethod(L, v, evClose)
  ensureStack(L, place + 3)
  L.stack[place] = f
  L.stack[place + 1] = v
  L.stack[place + 2] = error
  result = startCall(L, place, 2, 0, lkMeta)

proc closeOne(L: State; place: int) {.raises.} =
  ## For the end of a block or function without an error. The instruction is executed again.
  if not startClose(L, place, vNil()): finishOp(L)

proc closeNext(L: State): bool {.raises.} =
  ## The pcall at the top has caught an error and closes the variables of its functions, false when all are closed.
  while true:
    let base = int(L.frames[L.nf - 1].base)
    if L.tbc.len == 0 or L.tbc[L.tbc.len - 1] < base: return false
    let error = L.stack[base]
    if startClose(L, L.tbc[L.tbc.len - 1] + 1, error): return true

# ---- hooks ----

const
  MaskCall* = 1
  MaskReturn* = 2
  MaskLine* = 4
  MaskCount* = 8

proc freePlace(L: State): int =
  ## Above everything that the function at the top uses.
  result = L.top
  if L.nf > 0 and L.frames[L.nf - 1].kind == fkLua: result = max(result, metaPlace(L))

proc callHook(L: State; event: HookEvent; line, first, count: int) {.raises.} =
  ## `first` and `count` are the arguments or results that the event is about.
  if L.inHook or L.hooks == nil or L.hooks.fn.kind == kNil: return
  if event == heCall and (L.hookMask and MaskCall) == 0: return
  let frame = L.nf - 1
  let top = L.top
  let at = max(freePlace(L), first + count)
  ensureStack(L, at + 3)
  L.stack[at] = L.hooks.fn
  L.stack[at + 1] = vStr(L.g.hookNames[ord(event)])
  L.stack[at + 2] = if line >= 0: vInt(line) else: vNil()
  L.top = at + 3
  L.inHook = true
  L.hooks.transferFrame = if count > 0: frame else: -1
  L.hooks.transferFirst = first - int(L.frames[frame].base) + 1
  L.hooks.transferCount = count
  L.frames[frame].flags.incl ffHook
  var ok = true
  try: call(L, at, 2, 0)
  except: ok = false
  L.inHook = false
  L.hooks.transferFrame = -1
  if not ok: raise Failure
  L.frames[frame].flags.excl ffHook
  L.top = top

proc returnHook(L: State; first, count: int) {.raises.} =
  if (L.hookMask and MaskReturn) != 0: callHook(L, heReturn, -1, first, count)
  if L.nf >= 2 and L.frames[L.nf - 2].kind == fkLua: L.hooks.oldPc = pcOf(L, addr L.frames[L.nf - 2]) - 1

proc traceStep(L: State) {.raises, noinline.} =
  ## Calls the hook for the instruction before `pc`, which was not executed yet.
  let frame = L.nf - 1
  let p {.cursor.} = L.stack[int(L.frames[frame].fn)].cl.p
  let at = pcOf(L, addr L.frames[frame]) - 1
  if L.hooks.oldPc == -1 - at:                    # again, see `finishOp`
    L.hooks.oldPc = at
    return
  if at == 0 and ffEntered notin L.frames[frame].flags:
    L.frames[frame].flags.incl ffEntered
    L.hooks.oldPc = 0
    if (L.hookMask and MaskCall) != 0:
      let event = if ffTail in L.frames[frame].flags: heTailCall else: heCall
      callHook(L, event, -1, int(L.frames[frame].base), p.numParams)
  if (L.hookMask and MaskCount) != 0:
    dec L.hooks.count
    if L.hooks.count <= 0:
      L.hooks.count = L.hooks.base
      callHook(L, heCount, -1, 0, 0)
  if (L.hookMask and MaskLine) != 0:
    let old = if L.hooks.oldPc >= 0 and L.hooks.oldPc < p.code.len: L.hooks.oldPc else: 0
    if p.lines.len == 0:
      if at <= old: callHook(L, heLine, -1, 0, 0)
    elif at <= old or p.lines[at] != p.lines[old]: callHook(L, heLine, int(p.lines[at]), 0, 0)
    L.hooks.oldPc = at

# ---- finalizers ----

proc writeWarning(s: string) =
  complain(s)

proc warning*(L: State; msg: string; continues: bool) =
  ## `continues`: the message has more parts.
  let g = L.g
  if g.warnings != wnContinued and not continues and msg.len > 0 and msg[0] == '@':
    if msg == "@on": g.warnings = wnOn
    elif msg == "@off": g.warnings = wnOff
    return
  if g.warnings == wnOff: return
  if g.warnings == wnOn: writeWarning("Lua warning: ")
  writeWarning(msg)
  g.warnings = if continues: wnContinued else: wnOn
  if not continues: writeWarning("\n")

proc finalize(L: State; t: LuaTable) =
  let f = metamethod(L, vTable(t), evGc)
  if f.kind == kNil: return
  let top = L.top
  let frame = L.nf - 1
  let shield = L.shield
  let inHook = L.inHook
  let error = L.err
  let handled = L.handled
  let at = freePlace(L)
  L.inHook = true
  L.shield = L.nf
  if frame >= 0: L.frames[frame].flags.incl ffFinalizer
  var ok = false
  try:
    ensureStack(L, at + 3)
    L.stack[at] = L.g.quiet
    L.stack[at + 1] = f
    L.stack[at + 2] = vTable(t)
    L.top = at + 3
    ok = protectedCall(L, at, 1)
    if not ok: L.err = L.stack[at + 1]
  except: L.nf = frame + 1
  if frame >= 0: L.frames[frame].flags.excl ffFinalizer
  if not ok:
    let msg = if L.err.kind == kStr: L.err.s.s else: "error object is not a string"
    warning(L, "error in __gc (" & msg & ")", false)
  L.err = error
  L.handled = handled
  L.shield = shield
  L.inHook = inHook
  L.top = top

proc runFinalizers*(L: State) =
  let g = L.g
  if g.isBusy: return
  g.isBusy = true
  var i = 0
  while i < g.pending.len:
    let t = g.pending[i]
    g.pending[i] = nil
    finalize(L, t)
    inc i
  g.pending = @[]
  g.isBusy = false

proc liveTop(L: State; reg: int): int =
  ## The end of the registers in use after an instruction that wrote `reg`. The ones behind may hold old values.
  let f = addr L.frames[L.nf - 1]
  let p {.cursor.} = L.stack[int(f.fn)].cl.p
  var last = reg
  let pc = pcOf(L, f)
  for i in 0 ..< p.locVars.len:
    let v = addr p.locVars[i]
    if v.reg > last and v.startPc <= pc and pc <= v.endPc: last = v.reg
  if p.locVars.len == 0: last = p.maxStack - 1
  result = int(f.base) + last + 1

proc collectStep(L: State) {.raises, noinline.} =
  ## Now and then finalizers have to run, and the memory can be at its end.
  const Largest = 20_000
  let g = L.g
  g.countdown = g.countdown - (g.given - budget)
  budget = high(int)
  var isDue = false
  if g.countdown <= 0:
    g.countdown = MinObjects
    isDue = g.needsMarks and not g.isStopped and not g.isBusy
  let used = usedMemory()
  let isFull = used >= g.memoryLimit
  if isDue or isFull: collectGarbage(L, isDue, isFull, runFinalizers)
  g.given = min(g.countdown, Largest)
  budget = g.given
  # Short-lived strings can exhaust the allocation budget without growing the heap.
  # Probe on growth and periodically even when stable. Large allocations still check individually.
  dec g.probeSteps
  if used >= g.nextProbe or g.probeSteps <= 0:
    checkMemory(L, 1 shl 20)
    g.nextProbe = used + (1 shl 20)
    g.probeSteps = 8

# ---- interruption by a signal ----

# `requestStop` may run at any moment. The loop of the interpreter should not have to ask for it, so its table of jumps
# is overwritten: whatever comes next leads to the label `opInterrupt`.

const OpCount = ord(opNone)

var
  isStopped: bool                       ## a stop was requested and is not done yet
  jumpTable: nil ptr UncheckedArray[pointer]
  savedTable: nil ptr UncheckedArray[pointer]
  interruptTarget: nil pointer

proc requestStop*() =
  ## The main thread gets the error "interrupted!" as soon as it runs Lua code, or when the running native function ends.
  ## For handlers of signals.
  isStopped = true
  let t = jumpTable
  if t != nil:
    for i in 0 ..< OpCount: t[i] = interruptTarget

proc restoreJumps() =
  let t = jumpTable
  let s = savedTable
  if t != nil and s != nil:
    for i in 0 ..< OpCount: t[i] = s[i]

proc interrupt(L: State) {.raises, noinline.} =
  ## The other threads go on, as in the original.
  restoreJumps()
  if L == L.g.main:
    isStopped = false
    L.hookMask = 0
    failNative(L, "interrupted!")

# ---- calls ----

proc moveResults(L: State; first, count, to, wanted: int) =
  ## Moves the results of a function down to its place. Sets the top if the caller wants all of them.
  let s = rawData(L.stack)
  if count == 1 and wanted == 1:
    moveValue(addr s[to], addr s[first])
    return
  let n = if wanted < 0: count else: min(count, wanted)
  for i in 0 ..< n: moveValue(addr s[to + i], addr s[first + i])
  for i in n ..< wanted: s[to + i] = vNil()
  if wanted < 0: L.top = to + n

proc finishFrame(L: State; start, number: int): bool {.raises.} =
  ## Ends the frame at the top, whose results are in the stack, and those that waited only for it.
  ## True if `execute` has to return, otherwise a Lua function goes on.
  var first = start
  var count = number
  while true:
    if L.hookMask != 0: returnHook(L, first, count)
    let f = addr rawData(L.frames)[L.nf - 1]            # stays as it is when it ends
    dec L.nf
    moveResults(L, first, count, int(f.fn), int(f.nres))
    if f.link == lkFresh or L.nf == 0: return true
    let caller = addr rawData(L.frames)[L.nf - 1]
    case caller.kind
    of fkPcall:
      L.guards = int(caller.guards)
      first = int(caller.base) - 1
      count = 2
      if ffClosing in caller.flags:
        if closeNext(L): return false
        L.stack[first] = vBool(false)
      else:
        L.stack[first] = vBool(true)
        count = L.top - first
    of fkPass:
      first = int(caller.base)
      count = if int(caller.nvar) < 0: L.top - first else: int(caller.nvar)
    else:
      if f.link == lkMeta: finishOp(L)
      return false

proc callNative(L: State; nat: Native; fn, nargs, nres: int; link: Link) {.raises.} =
  ensureStack(L, fn + 1 + nargs)
  pushFrame(L, fkNative, fn, fn + 1, nres, 0, link)
  L.top = fn + 1 + nargs
  dec budget
  if budget <= 0: collectStep(L)
  if L.hookMask != 0: callHook(L, heCall, -1, fn + 1, nargs)
  let n = nat.fn(L, fn + 1, nargs)
  if unlikely(isStopped): interrupt(L)
  if L.hookMask != 0: returnHook(L, L.top - n, n)
  dec L.nf
  if n == 1 and nres == 1: moveValue(addr rawData(L.stack)[fn], addr rawData(L.stack)[L.top - 1])
  elif nres != 0: moveResults(L, L.top - n, n, fn, nres)

proc startPcall(L: State; nat: Native; fn, nargs, nres: int; link: Link): bool {.raises.} =
  ## The function and its arguments are at `base`, the handler of xpcall is before them.
  let isX = nat.special == spXpcall
  var base = fn + 1
  if isX:
    let handler = L.stack[fn + 2]
    L.stack[fn + 2] = L.stack[fn + 1]
    L.stack[fn + 1] = handler
    base = fn + 2
  ensureStack(L, fn + 1 + nargs)
  if L.nest + L.depth + L.guards >= MaxDepth: failPlain(L, "C stack overflow")
  pushFrame(L, fkPcall, fn, base, nres, (if isX: 1 else: 0), link)
  L.frames[L.nf - 1].guards = int32(L.guards)
  inc L.guards
  if L.hookMask != 0:
    L.top = fn + 1 + nargs
    callHook(L, heCall, -1, fn + 1, nargs)
  if startCall(L, base, nargs - (base - fn), -1, lkPlain): return true
  dec L.guards
  L.stack[base - 1] = vBool(true)
  if L.hookMask != 0: returnHook(L, base - 1, L.top - base + 1)
  dec L.nf
  moveResults(L, base - 1, L.top - base + 1, fn, nres)
  result = false

proc startPairs(L: State; f: Value; fn, nres: int; link: Link): bool {.raises.} =
  ## pairs(t) with the metamethod `f`, which gives the three results.
  pushFrame(L, fkPass, fn, fn + 1, nres, 3, link)
  ensureStack(L, fn + 4)
  L.stack[fn + 2] = L.stack[fn + 1]
  L.stack[fn + 1] = f
  if L.hookMask != 0:
    L.top = fn + 3
    callHook(L, heCall, -1, fn + 2, 1)
  if startCall(L, fn + 1, 1, 3, lkPlain): return true
  if L.hookMask != 0: returnHook(L, fn + 1, 3)
  dec L.nf
  moveResults(L, fn + 1, 3, fn, nres)
  result = false

proc startDofile(L: State; fn, nargs, nres: int; link: Link): bool {.raises.} =
  ## The loaded function takes the place of the name.
  let hasName = nargs >= 1 and L.stack[fn + 1].kind != kNil
  let name = if not hasName: "" elif L.stack[fn + 1].kind == kStr: L.stack[fn + 1].s.s else: numberToText(L.stack[fn + 1])
  ensureStack(L, fn + 2)
  pushFrame(L, fkPass, fn, fn + 1, nres, -1, link)
  if L.hookMask != 0:
    L.top = fn + 1 + nargs
    callHook(L, heCall, -1, fn + 1, nargs)
  var error = ""
  let f = loadFile(L, name, not hasName, vTable(L.g.globals), error)
  if f.kind == kNil:
    L.top = fn + 2
    raiseValue(L, loadMessage(L, error))
  L.stack[fn + 1] = f
  result = startCall(L, fn + 1, 0, -1, lkPlain)

proc resolveCall(L: State; fn: int; nargs: var int) {.raises.} =
  ## Puts a function at `fn`: a value that is none becomes the first argument of its metamethod.
  while true:
    let kind = rawData(L.stack)[fn].kind
    if kind == kClosure or kind == kNative: return
    ensureStack(L, fn + nargs + 2)
    let s = rawData(L.stack)
    let f = eventOf(L, s[fn], evCall)
    if f == nil: callError(L, s[fn])
    for j in countdown(fn + nargs, fn): moveValue(addr s[j + 1], addr s[j])
    copyValue(addr s[fn], f)
    inc nargs

proc startCall(L: State; fn, nargs, nres: int; link: Link): bool {.raises.} =
  ## Calls stack[fn] with the arguments behind it. True if a Lua function was entered and `run` has to execute it,
  ## false if the results are already in their place.
  var n = nargs
  resolveCall(L, fn, n)
  let f {.cursor.} = rawData(L.stack)[fn]
  if f.kind == kClosure:
    enterLua(L, f.cl, fn, n, nres, link)
    return true
  let nat {.cursor.} = f.nat
  if nat.special == spPcall and n >= 1: return startPcall(L, nat, fn, n, nres, link)
  if nat.special == spXpcall and n >= 2 and L.stack[fn + 2].kind in {kClosure, kNative}:
    return startPcall(L, nat, fn, n, nres, link)
  if nat.special == spPairs and n >= 1:
    let m = metamethod(L, L.stack[fn + 1], evPairs)
    if m.kind != kNil: return startPairs(L, m, fn, nres, link)
  if nat.special == spDofile and (n == 0 or L.stack[fn + 1].kind in {kNil, kStr, kInt, kFloat}):
    return startDofile(L, fn, n, nres, link)
  callNative(L, nat, fn, n, nres, link)
  result = false

proc callOther(L: State; fn, nargs, nres: int): bool {.raises, noinline.} =
  ## The call of a Lua function for a value that is no simple function. True if a Lua function was entered.
  var n = nargs
  resolveCall(L, fn, n)
  let f {.cursor.} = rawData(L.stack)[fn]
  result = f.kind == kClosure
  if result:
    enterLua(L, f.cl, fn, n, nres, lkPlain)
    rawData(L.frames)[L.nf - 1].isQuick = L.hookMask == 0
  else: result = startCall(L, fn, n, nres, lkPlain)

# ---- loops ----

proc loopError(L: State; v: Value; what: string) {.raises, noreturn.} =
  fail(L, "bad 'for' " & what & " (number expected, got " & typeNameOf(L, v) & ")")

proc loopLimit(L: State; start: int64; v: Value; step: int64; limit: var int64): bool {.raises.} =
  ## False if the loop does not run at all.
  if not toInt(v, limit, (if step < 0: rCeil else: rFloor)):
    var f = 0.0
    if not toFloat(v, f): loopError(L, v, "limit")
    if f > 0.0:
      if step < 0: return false
      limit = high(int64)
    else:
      if step > 0: return false
      limit = low(int64)
  result = if step > 0: start <= limit else: start >= limit

proc loopNumber(L: State; v: Value; what: string): float {.raises.} =
  result = 0.0
  if not toFloat(v, result): loopError(L, v, what)

proc prepareLoop(L: State; r: Regs): bool {.raises.} =
  ## Registers: counter or index, remaining rounds or limit, step, variable. False if the loop does not run.
  if r[0].kind == kInt and r[2].kind == kInt:
    let start = r[0].i
    let step = r[2].i
    if step == 0: fail(L, "'for' step is zero")
    var limit = 0'i64
    if not loopLimit(L, start, r[1], step, limit): return false
    let rounds =
      if step > 0: (cast[uint64](limit) - cast[uint64](start)) div cast[uint64](step)
      else: (cast[uint64](start) - cast[uint64](limit)) div (cast[uint64](0'i64 - (step + 1)) + 1'u64)
    setInt(addr r[1], cast[int64](rounds))
    setInt(addr r[3], start)
    return true
  let limit = loopNumber(L, r[1], "limit")
  let step = loopNumber(L, r[2], "step")
  let start = loopNumber(L, r[0], "initial value")
  if step == 0.0: fail(L, "'for' step is zero")
  if (if step > 0.0: limit < start else: start < limit): return false
  setFloat(addr r[0], start)
  setFloat(addr r[1], limit)
  setFloat(addr r[2], step)
  setFloat(addr r[3], start)
  result = true

proc floatLoop(r: Regs): bool =
  let step = r[2].f
  let i = r[0].f + step
  result = if step > 0.0: i <= r[1].f else: r[1].f <= i
  if result:
    setFloat(addr r[0], i)
    setFloat(addr r[3], i)

proc nextEntry(L: State; r: Regs) {.raises.} =
  ## `next` as iterator of a generic loop: r[4], r[5] = next(r[1], r[2]).
  if not next(r[1].t, r[2], addr r[4], addr r[5]): fail(L, "invalid key to 'next'")

proc nextItem(r: Regs): bool =
  ## The step of `ipairs`. False if there may be a metamethod for the entry.
  let i = r[2].i + 1
  let p = findInt(r[1].t, i)
  result = true
  if p == nil or p.kind == kNil:
    if r[1].t.meta != nil: return false
    setNil(addr r[4])
    setNil(addr r[5])
  else:
    copyValue(addr r[5], p)
    setInt(addr r[4], i)

# ---- the loop over the instructions ----

proc isSame(a, b: ptr Value): bool {.inline.} =
  ## Like `rawEquals`, with the usual cases first.
  if a.kind == b.kind:
    if a.kind <= kTrue: return true
    if a.kind == kInt: return a.i == b.i
  elif a.kind notin {kInt, kFloat}: return false
  result = rawEquals(a[], b[])

when defined(gcc) and not defined(macosx) and not defined(lengi):
  # gcc would join the equal ends of the instructions in `run` again. Clang does not know the option, and `gcc` is clang on macOS.
  {.passC: "-fno-crossjumping".}

proc isWhole(v: ptr Value; i: var int64): bool {.inline.} =
  if v.kind == kInt:
    i = v.i
    return true
  if v.kind != kFloat or not (v.f >= -9223372036854775808.0 and v.f < 9223372036854775808.0): return false
  i = int64(v.f)
  result = float(i) == v.f

proc calculate(op: Op; d, x, y: ptr Value): bool {.noinline.} =
  ## d = x op y for floats, or a float and an integer. False if there is an error or a metamethod.
  if x.kind == kInt and y.kind == kInt or not isNumber(x[]) or not isNumber(y[]): return false
  if op == opMod or op == opIdiv:
    setFloat(d, floatArith(op, (if x.kind == kInt: float(x.i) else: x.f), (if y.kind == kInt: float(y.i) else: y.f)))
    return true
  var a = 0'i64
  var b = 0'i64
  result = isWhole(x, a) and isWhole(y, b)
  if result: setInt(d, bitwise(op, a, b))

proc captureVariable(at: ptr Value) =
  let c = Cell(v: vNil())
  moveValue(addr c.v, at)
  at[] = vCell(c)

proc storeTable(at: ptr Value; items, fields: int) =
  at[] = vTable(newTable(items, fields))

proc storeClosure(outer: Closure; number: int; regs: Regs; a: int) =
  let p {.cursor.} = outer.p.protos[number]
  let c = newClosure(p)
  for u in 0 ..< p.upvals.len:
    c.up.data[u] = if p.upvals[u].inStack: regs[p.upvals[u].idx].cell else: outer.up.data[p.upvals[u].idx]
  regs[a] = vClosure(c)

proc directMeta(L: State; caller: ptr Frame; at: int; x, y, z: ptr Value; e: Event): bool {.inline.} =
  ## A Lua function in the metatable of the first operand. A stack that has to grow, varargs and calls
  ## through another metamethod use the general path.
  if x.kind != kTable or x.t.meta == nil: return false
  let f = findStr(x.t.meta, rawData(L.g.names)[ord(e)])
  if f == nil or f.kind != kClosure: return false
  let proto {.cursor.} = f.cl.p
  let n = if z == nil: 2 else: 3
  if proto.isVararg or proto.numParams > n or at + 1 + max(proto.maxStack, n) + Spare > L.stack.len: return false
  let stack = rawData(L.stack)
  copyValue(addr stack[at], f)
  copyValue(addr stack[at + 1], x)
  copyValue(addr stack[at + 2], y)
  if z != nil: copyValue(addr stack[at + 3], z)
  let frame = frameAfter(L, caller)
  fill(frame, fkLua, at, at + 1, (if z == nil: 1 else: 0), 0, lkMeta, false)
  frame.ip = cast[ptr Ins](cast[int](rawData(proto.code)) - sizeof(Ins))
  result = true

proc startOperation(L: State) {.raises, noinline.} =
  ## The rare cases of an instruction, which may call a metamethod or fail. They stand here and not in `run`, whose code
  ## has to fit in the first cache of the processor.
  let f = addr rawData(L.frames)[L.nf - 1]
  let cl {.cursor.} = rawData(L.stack)[int(f.fn)].cl
  let i = f.ip[]
  let regs = cast[Regs](addr rawData(L.stack)[int(f.base)])
  let ks = rawData(cl.p.k)
  let a = int(i.a)
  let b = int(i.sourceB)
  let c = int(i.c)
  template source(): ptr Value =
    ## RK
    (if b >= 0: addr regs[b and 255] else: addr ks[-1 - b])
  template direct(x, y, z: ptr Value; e: Event) =
    if directMeta(L, f, int(f.base) + cl.p.maxStack + 1, x, y, z, e): return
  case i.op
  of opAdd .. opShr: direct(addr regs[b], addr regs[c], nil, Event(ord(evAdd) + ord(i.op) - ord(opAdd)))
  of opAddK .. opShrK: direct(addr regs[b], addr ks[c], nil, Event(ord(evAdd) + ord(i.op) - ord(opAddK)))
  of opUnm: direct(addr regs[b], addr regs[b], nil, evUnm)
  of opBnot: direct(addr regs[b], addr regs[b], nil, evBnot)
  of opLen: direct(addr regs[b], addr regs[b], nil, evLen)
  of opEq, opNe: direct(addr regs[a], addr regs[c], nil, evEq)
  of opLt, opNotLt: direct(addr regs[a], addr regs[c], nil, evLt)
  of opLe, opNotLe: direct(addr regs[a], addr regs[c], nil, evLe)
  of opGetTable: direct(addr regs[b], addr regs[c], nil, evIndex)
  of opSetTable:
    if regs[a].kind == kTable:
      let p = find(regs[a].t, regs[c])
      if p == nil or p.kind == kNil: direct(addr regs[a], addr regs[c], source(), evNewindex)
  else: discard
  case i.op
  of opAdd .. opShr: startArith(L, i.op, addr regs[b], addr regs[c], b, c)
  of opAddK .. opShrK: startArith(L, Op(ord(i.op) - ord(opAddK) + ord(opAdd)), addr regs[b], addr ks[c], b, -1)
  of opUnm, opBnot: startUnary(L, i.op, addr regs[b], b)
  of opLen: startLength(L, addr regs[b], b)
  of opEq, opNe: startEquals(L, addr regs[a], addr regs[c])
  of opLt, opNotLt: startOrder(L, addr regs[a], addr regs[c], true)
  of opLe, opNotLe: startOrder(L, addr regs[a], addr regs[c], false)
  of opLtK, opNotLtK: startOrder(L, addr regs[a], addr ks[c], true)
  of opLeK, opNotLeK: startOrder(L, addr regs[a], addr ks[c], false)
  of opGtK, opNotGtK: startOrder(L, addr ks[c], addr regs[a], true)
  of opGeK, opNotGeK: startOrder(L, addr ks[c], addr regs[a], false)
  of opGetTabUp: startIndex(L, addr cl.up.data[b].v, addr ks[c], -2 - b)
  of opGetTable: startIndex(L, addr regs[b], addr regs[c], b)
  of opGetInt:
    let number = vInt(int64(c))
    startIndex(L, addr regs[b], addr number, b)
  of opGetField: startIndex(L, addr regs[b], addr ks[c], b)
  of opSelf: startIndex(L, addr regs[a + 1], addr ks[c], b)
  of opSetTabUp: startSetIndex(L, addr cl.up.data[a].v, addr ks[c], source(), -2 - a)
  of opSetTable: startSetIndex(L, addr regs[a], addr regs[c], source(), a)
  of opSetInt:
    let number = vInt(int64(c))
    startSetIndex(L, addr regs[a], addr number, source(), a)
  of opSetField: startSetIndex(L, addr regs[a], addr ks[c], source(), a)
  else: discard

proc endMeta(L: State; f: ptr Frame; answer: ptr Value): bool {.noinline.} =
  ## Finishes the work of a metamethod, the frame at the top, which `run` then takes away. False if the instruction that
  ## called it needs more than the answer. Nil is no answer. A pcall that closes variables has no instruction.
  let caller = cast[ptr Frame](cast[int](f) - sizeof(Frame))
  if L.hooks != nil or caller.kind != fkLua: return false
  let i = caller.ip
  case i.op
  of opSetTabUp .. opSetField: discard
  of opGetTabUp .. opGetField, opSelf .. opLen:
    if answer == nil: return false
    moveValue(addr rawData(L.stack)[int(caller.base) + int(i.a)], answer)
  of opEq .. opNotGeK:
    if answer == nil or ffNegated in caller.flags: return false
    if truthy(answer[]) == (i.op in Positive): caller.ip = cast[ptr Ins](cast[int](i) + int(i.b) * sizeof(Ins))
  of opConcat:                              # if these were the last operands
    let s = rawData(L.stack)
    if answer == nil or s[int(caller.base) + s[int(caller.fn)].cl.p.maxStack].i != 1: return false
    moveValue(addr s[int(caller.base) + int(i.a)], answer)
  else: return false
  result = true

proc run(L: State) {.raises.} =
  var regs: Regs
  var ks: Regs
  var cl {.cursor.}: Closure
  var frame: ptr Frame
  var ip: ptr Ins               # the current instruction
  template i(): ptr Ins = ip

  template jump(distance: int) = ip = cast[ptr Ins](cast[int](ip) + distance * sizeof(Ins))

  template enter() =
    ## Continues in the frame at the top. All of it stands at one place, the beginning of the outer loop, because the
    ## C compiler finds better registers then.
    break

  template selectDispatch() =
    # A hook may be installed or removed by a native call. Keep the choice local to this invocation of run,
    # since a nested call can run another coroutine.
    when not defined(lengi):
      {.emit: ["dispatch = ", L.hookMask, " ? tracing : targets;"].}

  template refresh() =
    ## After a native function, which may have moved the stack and the frames. `savePc` was called before.
    frame = addr rawData(L.frames)[L.nf - 1]
    regs = cast[Regs](addr rawData(L.stack)[int(frame.base)])
    selectDispatch()

  template savePc() =
    frame.ip = ip

  template callLua(callee: Closure; fn, nargs, nres: int) =
    ## Enters a function from the frame at the top. What was just written is not read again, a processor needs longer for
    ## that than for all else here.
    var newBase = 0
    var extra = 0
    prepareLua(L, callee, fn, nargs, newBase, extra)
    let f = frameAfter(L, frame)
    fill(f, fkLua, fn, newBase, nres, extra, lkPlain, true)
    if unlikely(L.hookMask != 0):
      f.isQuick = false
      setPc(L, f, 0)
      enter()
    frame = f
    regs = cast[Regs](addr rawData(L.stack)[newBase])
    cl = callee
    ks = rawData(cl.p.k)
    ip = addr rawData(cl.p.code)[0]
    jump -1

  template returnToCaller() =
    ## Like `enter` for a frame below that waits for a call. The next instruction depends on one load only.
    dec L.nf
    frame = cast[ptr Frame](cast[int](frame) - sizeof(Frame))
    ip = frame.ip
    let stack = rawData(L.stack)
    regs = cast[Regs](addr stack[int(frame.base)])
    cl = stack[int(frame.fn)].cl
    ks = rawData(cl.p.k)

  when defined(lengi):
    template startSlowly() =
      savePc()
      startOperation(L)
      enter()
  else:
    template startSlowly() =
      ## All these places jump to the same code.
      {.emit: "goto startSlowly;".}

  template countObject(reg: int) =
    dec budget
    if unlikely(budget <= 0):
      savePc()
      L.top = liveTop(L, reg)
      collectStep(L)
      refresh()

  template base(): int = int(frame.base)

  template operand(x: int32): untyped =
    ## RK
    (if x >= 0: addr regs[int(x and 255'i32)] else: addr ks[-1 - int(x)])

  template isTemporary(x: int32): bool = x >= int32(Temporary)

  template asFloat(v: ptr Value): float = (if v.kind == kFloat: v.f else: float(v.i))

  template numeric(i: ptr Ins; y: ptr Value; intExpr, floatExpr: untyped) =
    let x = addr regs[int(i.b)]
    if likely(x.kind == kInt and y.kind == kInt):
      let a {.inject.} = x.i
      let b {.inject.} = y.i
      setInt(addr regs[int(i.a)], intExpr)
    elif likely(isNumber(x[]) and isNumber(y[])):
      let a {.inject.} = asFloat(x)
      let b {.inject.} = asFloat(y)
      setFloat(addr regs[int(i.a)], floatExpr)
    else: startSlowly()

  template putStr(t: LuaTable; k: Value; x: int32) =
    let v: ptr Value = operand(x)
    let place = findStr(t, k.s)
    if place != nil:
      noteField(t, v.kind)
      putValue(place, v, isTemporary(x))
    else:
      savePc()
      addKey(L, t, k, v, isTemporary(x))

  template putInt(t: LuaTable; k: int64; x: int32) =
    let v: ptr Value = operand(x)
    if not tables.putInt(t, k, v, isTemporary(x)):
      savePc()
      addKey(L, t, vInt(k), v, isTemporary(x))

  template division(i: ptr Ins; y: ptr Value) =
    let x = addr regs[int(i.b)]
    if likely(isNumber(x[]) and isNumber(y[])): setFloat(addr regs[int(i.a)], asFloat(x) / asFloat(y))
    else: startSlowly()

  template withZeroCheck(i: ptr Ins; y: ptr Value; op: Op; intExpr: untyped) =
    let x = addr regs[int(i.b)]
    if likely(x.kind == kInt and y.kind == kInt and y.i != 0):
      let a {.inject.} = x.i
      let b {.inject.} = y.i
      setInt(addr regs[int(i.a)], intExpr)
    elif not calculate(op, addr regs[int(i.a)], x, y): startSlowly()

  template bits(i: ptr Ins; y: ptr Value; op: Op; intExpr: untyped) =
    let x = addr regs[int(i.b)]
    if likely(x.kind == kInt and y.kind == kInt):
      let a {.inject.} = x.i
      let b {.inject.} = y.i
      setInt(addr regs[int(i.a)], intExpr)
    elif not calculate(op, addr regs[int(i.a)], x, y): startSlowly()

  template jumpIf(i: ptr Ins; cond: bool) =
    if cond: jump int(i.b)

  template order(i: ptr Ins; x, y: ptr Value; wanted: bool; intExpr, floatExpr: untyped; strict: bool) =
    if likely(x.kind == kInt and y.kind == kInt):
      let a {.inject.} = x.i
      let b {.inject.} = y.i
      jumpIf(i, intExpr == wanted)
    elif likely(x.kind == kFloat and y.kind == kFloat):
      let a {.inject.} = x.f
      let b {.inject.} = y.f
      jumpIf(i, floatExpr == wanted)
    else:
      var r = false
      if x.kind < kTable and tryOrder(x[], y[], strict, r): jumpIf(i, r == wanted)
      else: startSlowly()

  template getField(i: ptr Ins; t: ptr Value; isCall: untyped) =
    ## `isCall`: methods of strings are found directly.
    var p: ptr Value = nil
    var isNil = false
    if likely(t.kind == kTable):
      when isCall: p = findStr(t.t, ks[int(i.c)].s)
      else: p = fieldSlot(t.t, ks[int(i.c)].s, i)
      if p == nil or p.kind == kNil:
        if t.t.meta == nil:
          p = nil
          isNil = true
        else:
          var isMissing = false
          p = findField(L, t.t, ks[int(i.c)].s, isMissing, (if isCall: i else: nil))
          isNil = isMissing
    elif isCall and t.kind == kStr and L.g.metas[ord(kStr)] != nil:
      let methods = findStr(L.g.metas[ord(kStr)], L.g.names[ord(evIndex)])
      if methods != nil and methods.kind == kTable:
        p = fieldSlot(methods.t, ks[int(i.c)].s, i)
        if p == nil or p.kind == kNil:
          var isMissing = false
          p = findField(L, methods.t, ks[int(i.c)].s, isMissing, nil)
          isNil = isMissing
    if likely(p != nil): copyValue(addr regs[int(i.a)], p)
    elif isNil: setNil(addr regs[int(i.a)])
    else: startSlowly()

  template doReturn(start, number: int) =
    ## Ends the function and goes on in the caller.
    if finishFrame(L, start, number): return
    enter()

  when defined(lengi):
    template label(name: string) = discard
    template next() = discard
  else:
    # Each instruction jumps directly to the next one, so the processor predicts each of these jumps on its own. The list
    # has the order of `Op`. A jump leaves out what Nimony does at the end of a block: before `next` there must be no
    # variable of the branch that owns something.
    template label(name: string) = {.emit: [name, ": ;"].}
    template next() = {.emit: ["++", ip, "; goto *dispatch[*(unsigned char*)", ip, "];"].}
    {.emit: ["static void* targets[] = {&&opMove, &&opLoadI, &&opLoadK, &&opLoadNil, &&opLoadFalse, &&opLoadTrue, &&opGetUpval, ",
      "&&opSetUpval, &&opNewCell, &&opGetCell, &&opSetCell, &&opGetTabUp, &&opGetTable, ",
      "&&opGetInt, &&opGetField, &&opSetTabUp, &&opSetTable, &&opSetInt, &&opSetField, ",
      "&&opNewTable, &&opSelf, &&opAdd, &&opSub, &&opMul, &&opMod, &&opPow, &&opDiv, &&opIdiv, ",
      "&&opBand, &&opBor, &&opBxor, &&opShl, &&opShr, &&opAddK, &&opSubK, &&opMulK, &&opModK, ",
      "&&opPowK, &&opDivK, &&opIdivK, &&opBandK, &&opBorK, &&opBxorK, &&opShlK, &&opShrK, ",
      "&&opUnm, &&opBnot, &&opNot, &&opLen, &&opConcat, &&opJmp, &&opTest, &&opEq, &&opNe, ",
      "&&opLt, &&opNotLt, &&opLe, &&opNotLe, &&opEqK, &&opNeK, &&opLtK, &&opNotLtK, &&opLeK, ",
      "&&opNotLeK, &&opGtK, &&opNotGtK, &&opGeK, &&opNotGeK, &&opCall, &&opTailCall, ",
      "&&opReturn, &&opReturn0, &&opReturn1, &&opForPrep, &&opForLoop, &&opTforPrep, ",
      "&&opTforCall, &&opTforLoop, &&opSetList, &&opClosure, &&opVararg, &&opTbc, &&opClose}; ",
      "static void* saved[", OpCount, "], *tracing[", OpCount, "]; void **dispatch;"].}
    if unlikely(jumpTable == nil):
      {.emit: ["for (int j = 0; j < ", OpCount, "; j++) { saved[j] = targets[j]; tracing[j] = &&trace; } ", savedTable, " = (void*)saved; ",
        interruptTarget, " = &&opInterrupt; ", jumpTable, " = (void*)targets;"].}

  while true:
    frame = addr rawData(L.frames)[L.nf - 1]
    let stack = rawData(L.stack)
    cl = stack[int(frame.fn)].cl
    regs = cast[Regs](addr stack[int(frame.base)])
    ks = rawData(cl.p.k)
    ip = frame.ip
    jump 1
    selectDispatch()
    while true:
      when not defined(lengi):
        {.emit: ["goto *dispatch[*(unsigned char*)", ip, "]; trace: ;"].}
      if L.hookMask != 0:
        if L.hookMask == MaskCount and L.hooks.count > 1 and L.hooks.oldPc >= 0 and ip != addr rawData(cl.p.code)[0]:
          dec L.hooks.count
        else:
          savePc()
          traceStep(L)
          refresh()
      when not defined(lengi):
        {.emit: ["goto *targets[*(unsigned char*)", ip, "];"].}
      case ip.op
      of opMove:
        label "opMove"
        copyValue(addr regs[int(i.a)], addr regs[int(i.b)])
        next()
      of opLoadI:
        label "opLoadI"
        setInt(addr regs[int(i.a)], int64(i.b))
        next()
      of opLoadK:
        label "opLoadK"
        copyValue(addr regs[int(i.a)], addr ks[int(i.b)])
        next()
      of opLoadNil:
        label "opLoadNil"
        for j in int(i.a) .. int(i.a) + int(i.b): setNil(addr regs[j])
        next()
      of opLoadFalse:
        label "opLoadFalse"
        setBool(addr regs[int(i.a)], false)
        next()
      of opLoadTrue:
        label "opLoadTrue"
        setBool(addr regs[int(i.a)], true)
        next()
      of opGetUpval:
        label "opGetUpval"
        copyValue(addr regs[int(i.a)], addr cl.up.data[int(i.b)].v)
        next()
      of opSetUpval:
        label "opSetUpval"
        let v: ptr Value = operand(i.b)
        let d = addr cl.up.data[int(i.a)].v
        if likely(v.kind < kStr and d.kind < kStr):
          copyWords(d, v)
          # A read back into the same register would only copy the value we just stored.
          let read = cast[ptr Ins](cast[int](ip) + sizeof(Ins))
          if read.op == opGetUpval and read.b == int32(i.a) and i.b >= 0 and
              (i.b and 255'i32) == int32(read.a) and L.hookMask == 0: jump 1
        else: putValue(d, v, isTemporary(i.b))
        next()
      of opNewCell:
        label "opNewCell"
        captureVariable(addr regs[int(i.a)])
        next()
      of opGetCell:
        label "opGetCell"
        copyValue(addr regs[int(i.a)], addr regs[int(i.b)].cell.v)
        next()
      of opSetCell:
        label "opSetCell"
        putValue(addr regs[int(i.a)].cell.v, operand(i.b), isTemporary(i.b))
        next()
      of opGetTabUp:
        label "opGetTabUp"
        let t = addr cl.up.data[int(i.b and 255'i32)].v
        getField(i, t, false)
        next()
      of opGetTable:
        label "opGetTable"
        let t = addr regs[int(i.b)]
        let k = addr regs[int(i.c)]
        if likely(t.kind == kTable):
          let p = if k.kind == kInt: findInt(t.t, k.i) elif k.kind == kStr: findStr(t.t, k.s) else: find(t.t, k[])
          if likely(p != nil and p.kind != kNil): copyValue(addr regs[int(i.a)], p)
          elif t.t.meta == nil: setNil(addr regs[int(i.a)])
          else:
            startSlowly()
        else:
          startSlowly()
        next()
      of opGetInt:
        label "opGetInt"
        let t = addr regs[int(i.b)]
        let p = if t.kind == kTable: findInt(t.t, int64(i.c)) else: nil
        if p != nil and p.kind != kNil: copyValue(addr regs[int(i.a)], p)
        elif t.kind == kTable and t.t.meta == nil: setNil(addr regs[int(i.a)])
        else:
          startSlowly()
        next()
      of opGetField:
        label "opGetField"
        let t = addr regs[int(i.b and 255'i32)]
        getField(i, t, false)
        next()
      of opSetTabUp:
        label "opSetTabUp"
        let t = addr cl.up.data[int(i.a)].v
        if likely(t.kind == kTable and t.t.meta == nil): putStr(t.t, ks[int(i.c)], i.b)
        else:
          startSlowly()
        next()
      of opSetTable:
        label "opSetTable"
        let t = addr regs[int(i.a)]
        let k = addr regs[int(i.c)]
        let isRaw = likely(t.kind == kTable and (t.t.meta == nil or not hasEvent(L, t.t.meta, noNewindex)))
        if isRaw and k.kind == kInt: putInt(t.t, k.i, i.b)
        elif isRaw and k.kind == kStr: putStr(t.t, k[], i.b)
        elif isRaw and k.kind >= kTable:
          let v: ptr Value = operand(i.b)
          let place = findObject(t.t, k[])
          if place != nil:
            noteField(t.t, v.kind)
            putValue(place, v, isTemporary(i.b))
          else:
            savePc()
            addKey(L, t.t, k[], v, isTemporary(i.b))
        else:
          startSlowly()
        next()
      of opSetInt:
        label "opSetInt"
        let t = addr regs[int(i.a)]
        if likely(t.kind == kTable and t.t.meta == nil): putInt(t.t, int64(i.c), i.b)
        else:
          startSlowly()
        next()
      of opSetField:
        label "opSetField"
        let t = addr regs[int(i.a)]
        let p = if likely(t.kind == kTable): findStr(t.t, ks[int(i.c)].s) else: nil
        if likely(t.kind == kTable and ((p != nil and p.kind != kNil) or t.t.meta == nil or
            not hasEvent(L, t.t.meta, noNewindex))):
          let v: ptr Value = operand(i.b)
          if p != nil:
            noteField(t.t, v.kind)
            putValue(p, v, isTemporary(i.b))
          else:
            savePc()
            addKey(L, t.t, ks[int(i.c)], v, isTemporary(i.b))
        else: startSlowly()
        next()
      of opNewTable:
        label "opNewTable"
        storeTable(addr regs[int(i.a)], int(i.b), int(i.c))
        countObject(int(i.a))
        next()
      of opSelf:
        label "opSelf"
        copyValue(addr regs[int(i.a) + 1], addr regs[int(i.b and 255'i32)])
        let t = addr regs[int(i.a) + 1]
        getField(i, t, true)
        next()
      of opAdd:
        label "opAdd"
        numeric(i, addr regs[int(i.c)], a + b, a + b)
        next()
      of opSub:
        label "opSub"
        numeric(i, addr regs[int(i.c)], a - b, a - b)
        next()
      of opMul:
        label "opMul"
        numeric(i, addr regs[int(i.c)], a * b, a * b)
        next()
      of opMod:
        label "opMod"
        withZeroCheck(i, addr regs[int(i.c)], opMod, floorMod(a, b))
        next()
      of opIdiv:
        label "opIdiv"
        withZeroCheck(i, addr regs[int(i.c)], opIdiv, floorDiv(a, b))
        next()
      of opDiv:
        label "opDiv"
        division(i, addr regs[int(i.c)])
        next()
      of opBand:
        label "opBand"
        bits(i, addr regs[int(i.c)], opBand, a and b)
        next()
      of opBor:
        label "opBor"
        bits(i, addr regs[int(i.c)], opBor, a or b)
        next()
      of opBxor:
        label "opBxor"
        bits(i, addr regs[int(i.c)], opBxor, a xor b)
        next()
      of opShl:
        label "opShl"
        bits(i, addr regs[int(i.c)], opShl, shiftLeft(a, b))
        next()
      of opShr:
        label "opShr"
        bits(i, addr regs[int(i.c)], opShr, shiftRight(a, b))
        next()
      of opPow:
        label "opPow"
        startSlowly()
      of opAddK:
        label "opAddK"
        numeric(i, addr ks[int(i.c)], a + b, a + b)
        next()
      of opSubK:
        label "opSubK"
        numeric(i, addr ks[int(i.c)], a - b, a - b)
        next()
      of opMulK:
        label "opMulK"
        numeric(i, addr ks[int(i.c)], a * b, a * b)
        next()
      of opModK:
        label "opModK"
        withZeroCheck(i, addr ks[int(i.c)], opMod, floorMod(a, b))
        next()
      of opIdivK:
        label "opIdivK"
        withZeroCheck(i, addr ks[int(i.c)], opIdiv, floorDiv(a, b))
        next()
      of opDivK:
        label "opDivK"
        division(i, addr ks[int(i.c)])
        next()
      of opBandK:
        label "opBandK"
        bits(i, addr ks[int(i.c)], opBand, a and b)
        next()
      of opBorK:
        label "opBorK"
        bits(i, addr ks[int(i.c)], opBor, a or b)
        next()
      of opBxorK:
        label "opBxorK"
        bits(i, addr ks[int(i.c)], opBxor, a xor b)
        next()
      of opShlK:
        label "opShlK"
        bits(i, addr ks[int(i.c)], opShl, shiftLeft(a, b))
        next()
      of opShrK:
        label "opShrK"
        bits(i, addr ks[int(i.c)], opShr, shiftRight(a, b))
        next()
      of opPowK:
        label "opPowK"
        let x = addr regs[int(i.b)]
        if x.kind in {kInt, kFloat} and ks[int(i.c)].kind in {kInt, kFloat}:
          let y = addr ks[int(i.c)]
          let a = if x.kind == kInt: float(x.i) else: x.f
          setFloat(addr regs[int(i.a)], power(a, (if y.kind == kInt: float(y.i) else: y.f)))
          jump 1
          continue
        startSlowly()
      of opUnm:
        label "opUnm"
        let x = addr regs[int(i.b)]
        if x.kind == kInt: setInt(addr regs[int(i.a)], 0'i64 - x.i)
        elif x.kind == kFloat: setFloat(addr regs[int(i.a)], -x.f)
        else:
          startSlowly()
        next()
      of opBnot:
        label "opBnot"
        let x = addr regs[int(i.b)]
        if x.kind == kInt: setInt(addr regs[int(i.a)], not x.i)
        else:
          startSlowly()
        next()
      of opNot:
        label "opNot"
        setBool(addr regs[int(i.a)], not truthy(regs[int(i.b)]))
        next()
      of opLen:
        label "opLen"
        let v = addr regs[int(i.b)]
        if v.kind == kTable and (v.t.meta == nil or noLen in v.t.meta.e.missing):
          let n = length(v.t)
          setInt(addr regs[int(i.a)], n)
        elif v.kind == kStr:
          let n = v.s.s.len
          setInt(addr regs[int(i.a)], n)
        else:
          startSlowly()
        next()
      of opConcat:
        label "opConcat"
        let operands = cast[Regs](addr regs[int(i.b)])
        let size = textsSize(operands, int(i.c))
        if size >= 0 and size < 1 shl 20:
          var text = joinedTexts(operands, int(i.c), size)
          moveValue(addr regs[int(i.a)], addr text)
          countObject(int(i.a))
          jump 1
          continue
        savePc()
        let depth = L.nf
        let target = int(i.a)
        continueConcat(L, int(i.c))
        if L.nf != depth: enter()
        refresh()
        countObject(target)
        next()
      of opJmp:
        label "opJmp"
        jump int(i.b)
        next()
      of opTest:
        label "opTest"
        jumpIf(i, truthy(regs[int(i.a)]) == (i.c != 0'u16))
        next()
      of opEq:
        label "opEq"
        let x = addr regs[int(i.a)]
        let y = addr regs[int(i.c)]
        if needsMeta(x[], y[]):
          startSlowly()
        else: jumpIf(i, rawEquals(x[], y[]))
        next()
      of opNe:
        label "opNe"
        let x = addr regs[int(i.a)]
        let y = addr regs[int(i.c)]
        if needsMeta(x[], y[]):
          startSlowly()
        else: jumpIf(i, not rawEquals(x[], y[]))
        next()
      of opLt:
        label "opLt"
        order(i, addr regs[int(i.a)], addr regs[int(i.c)], true, a < b, a < b, true)
        next()
      of opNotLt:
        label "opNotLt"
        order(i, addr regs[int(i.a)], addr regs[int(i.c)], false, a < b, a < b, true)
        next()
      of opLe:
        label "opLe"
        order(i, addr regs[int(i.a)], addr regs[int(i.c)], true, a <= b, a <= b, false)
        next()
      of opNotLe:
        label "opNotLe"
        order(i, addr regs[int(i.a)], addr regs[int(i.c)], false, a <= b, a <= b, false)
        next()
      of opEqK:
        label "opEqK"
        jumpIf(i, isSame(addr regs[int(i.a)], addr ks[int(i.c)]))
        next()
      of opNeK:
        label "opNeK"
        jumpIf(i, not isSame(addr regs[int(i.a)], addr ks[int(i.c)]))
        next()
      of opLtK:
        label "opLtK"
        order(i, addr regs[int(i.a)], addr ks[int(i.c)], true, a < b, a < b, true)
        next()
      of opNotLtK:
        label "opNotLtK"
        order(i, addr regs[int(i.a)], addr ks[int(i.c)], false, a < b, a < b, true)
        next()
      of opLeK:
        label "opLeK"
        order(i, addr regs[int(i.a)], addr ks[int(i.c)], true, a <= b, a <= b, false)
        next()
      of opNotLeK:
        label "opNotLeK"
        order(i, addr regs[int(i.a)], addr ks[int(i.c)], false, a <= b, a <= b, false)
        next()
      of opGtK:
        label "opGtK"
        order(i, addr ks[int(i.c)], addr regs[int(i.a)], true, a < b, a < b, true)
        next()
      of opNotGtK:
        label "opNotGtK"
        order(i, addr ks[int(i.c)], addr regs[int(i.a)], false, a < b, a < b, true)
        next()
      of opGeK:
        label "opGeK"
        order(i, addr ks[int(i.c)], addr regs[int(i.a)], true, a <= b, a <= b, false)
        next()
      of opNotGeK:
        label "opNotGeK"
        order(i, addr ks[int(i.c)], addr regs[int(i.a)], false, a <= b, a <= b, false)
        next()
      of opCall:
        label "opCall"
        savePc()
        let fn = base() + int(i.a)
        let nargs = if i.b >= 0: int(i.b) else: L.top - fn - 1
        if likely(regs[int(i.a)].kind == kClosure):
          let callee {.cursor.} = regs[int(i.a)].cl
          callLua(callee, fn, nargs, int(i.c) - 1)
        elif likely(regs[int(i.a)].kind == kNative and regs[int(i.a)].nat.special <= spYield):
          callNative(L, regs[int(i.a)].nat, fn, nargs, int(i.c) - 1, lkPlain)
          refresh()
        elif callOther(L, fn, nargs, int(i.c) - 1): enter()
        else: refresh()
        next()
      of opTailCall:
        label "opTailCall"
        savePc()
        let fn = base() + int(i.a)
        var nargs = if i.b >= 0: int(i.b) else: L.top - fn - 1
        if regs[int(i.a)].kind == kNative and regs[int(i.a)].nat.special <= spYield:
          callNative(L, regs[int(i.a)].nat, fn, nargs, -1, lkPlain)
          refresh()
          jump 1                        # opReturn follows
          continue
        if regs[int(i.a)].kind != kClosure: resolveCall(L, fn, nargs)
        if rawData(L.stack)[fn].kind == kClosure:
          # The new function takes the frame and returns to the same caller.
          let place = int(frame.fn)
          let stack = rawData(L.stack)
          let callee {.cursor.} = stack[fn].cl
          for j in 0 .. nargs: moveValue(addr stack[place + j], addr stack[fn + j])
          L.top = place + nargs + 1
          var newBase = 0
          var extra = 0
          if likely(nargs == callee.p.numParams and place + 1 + callee.p.maxStack + Spare <= L.stack.len):
            newBase = place + 1
          else:
            dec L.nf
            prepareLua(L, callee, place, nargs, newBase, extra)
            inc L.nf
          frame.places = packed(newBase, place)
          frame.counts = packed(frame.nres, extra)
          frame.flags = {ffTail}
          if L.hookMask != 0:
            frame.isQuick = false
            setPc(L, frame, 0)
            enter()
          regs = cast[Regs](addr rawData(L.stack)[newBase])
          cl = callee
          ks = rawData(cl.p.k)
          ip = addr rawData(cl.p.code)[0]
          jump -1
        elif startCall(L, fn, nargs, -1, lkPlain): enter()       # opReturn follows
        else: refresh()
        next()
      of opReturn:
        label "opReturn"
        savePc()
        let first = base() + int(i.a)
        let count = if ffClosing in frame.flags: int(frame.nvar) elif i.b >= 0: int(i.b) else: L.top - first
        if unlikely(L.tbc.len > 0 and L.tbc[L.tbc.len - 1] >= base()):
          frame.flags.incl ffClosing
          frame.counts = packed(frame.nres, count)
          closeOne(L, max(metaPlace(L), first + count))
          enter()
        elif likely(frame.isQuick):
          moveResults(L, first, count, int(frame.fn), int(frame.nres))
          returnToCaller()
        elif frame.link == lkMeta and count == 1 and endMeta(L, frame, addr rawData(L.stack)[first]): returnToCaller()
        else: doReturn(first, count)
        next()
      of opReturn0:
        label "opReturn0"
        let f = frame
        if likely(f.isQuick):
          for j in 0 ..< int(f.nres): setNil(addr rawData(L.stack)[int(f.fn) + j])
          if int(f.nres) < 0: L.top = int(f.fn)
          returnToCaller()
        elif f.link == lkMeta and endMeta(L, f, nil): returnToCaller()
        else: doReturn(base(), 0)
        next()
      of opReturn1:
        label "opReturn1"
        let f = frame
        if likely(f.isQuick and int(f.nres) == 1):
          moveValue(addr rawData(L.stack)[int(f.fn)], addr regs[int(i.a)])
          returnToCaller()
        elif f.isQuick and int(f.nres) < 1:
          if int(f.nres) != 0: moveValue(addr rawData(L.stack)[int(f.fn)], addr regs[int(i.a)])
          if int(f.nres) < 0: L.top = int(f.fn) + 1
          returnToCaller()
        elif f.link == lkMeta and endMeta(L, f, addr regs[int(i.a)]): returnToCaller()
        elif f.link == lkFresh and L.hooks == nil and int(f.nres) == 1:
          moveValue(addr rawData(L.stack)[int(f.fn)], addr regs[int(i.a)])
          dec L.nf
          return
        else: doReturn(base() + int(i.a), 1)
        next()
      of opForPrep:
        label "opForPrep"
        savePc()
        if not prepareLoop(L, cast[Regs](addr regs[int(i.a)])): jump int(i.b)
        next()
      of opForLoop:
        label "opForLoop"
        let r = cast[Regs](addr regs[int(i.a)])
        if r[2].kind == kInt:
          let rounds = cast[uint64](r[1].i)
          if rounds > 0'u64:
            let n = r[0].i + r[2].i
            r[1].i = cast[int64](rounds - 1'u64)
            r[0].i = n
            setInt(addr r[3], n)
            jump int(i.b)
        elif floatLoop(r): jump int(i.b)
        next()
      of opTforPrep:
        label "opTforPrep"
        savePc()
        if regs[int(i.a) + 3].kind != kNil: addClosable(L, base() + int(i.a) + 3)
        jump int(i.b)
        next()
      of opTforCall:
        label "opTforCall"
        savePc()
        let r = cast[Regs](addr regs[int(i.a)])
        if r[0].kind == kNative and r[0].nat.special == spNext and r[1].kind == kTable and L.hookMask == 0:
          nextEntry(L, r)
          for j in 2 ..< int(i.c): setNil(addr r[4 + j])
        elif r[0].kind == kNative and r[0].nat.special == spIpairs and r[1].kind == kTable and
            r[2].kind == kInt and L.hookMask == 0 and nextItem(r):
          for j in 2 ..< int(i.c): setNil(addr r[4 + j])
        else:
          for j in 0 .. 2: copyValue(addr r[4 + j], addr r[j])
          if r[4].kind == kClosure:
            let callee {.cursor.} = r[4].cl
            callLua(callee, base() + int(i.a) + 4, 2, int(i.c))
          elif r[4].kind == kNative and r[4].nat.special <= spYield:
            callNative(L, r[4].nat, base() + int(i.a) + 4, 2, int(i.c), lkPlain)
            refresh()
          elif startCall(L, base() + int(i.a) + 4, 2, int(i.c), lkPlain): enter()
          else: refresh()
        next()
      of opTforLoop:
        label "opTforLoop"
        let r = cast[Regs](addr regs[int(i.a)])
        if r[4].kind != kNil:
          r[2] = r[4]
          jump int(i.b)
        next()
      of opSetList:
        label "opSetList"
        let t {.cursor.} = regs[int(i.a)].t
        let wanted = int(i.b) and 255
        let count = if wanted != AllItems: wanted else: L.top - base() - int(i.a) - 1
        let first = (int(i.b) shr 8 shl 16 or int(i.c)) * FieldsPerFlush
        if count >= 1 shl 16:
          savePc()
          checkMemory(L, (first + count) * sizeof(Value))
        reserveItems(t, first + count)
        for j in 1 .. count:
          let v = addr regs[int(i.a) + j]
          noteItem(t, v.kind)
          moveValue(itemAt(t, first + j - 1), v)
        next()
      of opClosure:
        label "opClosure"
        storeClosure(cl, int(i.b), regs, int(i.a))
        countObject(int(i.a))
        next()
      of opVararg:
        label "opVararg"
        savePc()
        let have = int(frame.nvar)
        let isOpen = i.c == 0'u16
        let wanted = if isOpen: have else: int(i.c) - 1
        let first = int(i.a)
        let to = base() + first
        ensureStack(L, to + wanted)
        refresh()
        let source = cast[Regs](addr rawData(L.stack)[base() - have])
        for j in 0 ..< min(have, wanted): regs[first + j] = source[j]
        for j in have ..< wanted: setNil(addr regs[first + j])
        if isOpen: L.top = to + wanted
        next()
      of opTbc:
        label "opTbc"
        savePc()
        addClosable(L, base() + int(i.a))
        next()
      of opClose:
        label "opClose"
        if L.tbc.len > 0 and L.tbc[L.tbc.len - 1] >= base() + int(i.a):
          savePc()
          closeOne(L, metaPlace(L))
          enter()
        next()
      else:
        when defined(lengi): discard
        else:
          {.emit: "goto startSlowly; opInterrupt: ;".}
          savePc()
          interrupt(L)
          jump -1                       # the instruction did not run yet
          next()
          {.emit: "startSlowly: ;".}
          savePc()
          startOperation(L)
          enter()
      jump 1

# ---- execution, errors and coroutines ----

type Start = enum
  ## What `execute` begins with.
  stCall, stResume, stRecover

proc findPcall(L: State; bottom: int): int =
  ## The innermost protected call that this `execute` is responsible for, or -1.
  result = L.nf - 1
  while result >= bottom and L.frames[result].kind != fkPcall: dec result
  if result < bottom: result = -1

proc handleOnce(L: State; at, fn: int): bool =
  let frames = L.nf
  result = true
  try:
    ensureStack(L, fn + 2)
    L.stack[fn] = L.stack[int(L.frames[at].base) - 1]
    L.stack[fn + 1] = L.err
    call(L, fn, 1, 1)
    L.err = move(L.stack[fn])
  except:
    L.nf = frames
    result = false

proc handle(L: State; at: int) =
  ## Calls the handler of xpcall while the frames of the error are still there. If it fails, it is called for its own
  ## error.
  let f = L.frames[L.nf - 1]
  var fn = max(L.top, int(f.base))
  if f.kind == fkLua: fn = max(fn, int(f.base) + L.stack[int(f.fn)].cl.p.maxStack)
  let outer = L.handling
  L.handling = L.nf
  L.handled = false
  var tries = 0
  while not handleOnce(L, at, fn) and not L.handled:
    inc tries
    if tries == MaxDepth or L.handlerOverflow:
      L.handlerOverflow = false
      L.err = vStr("error in error handling")
      break
  L.handling = outer
  L.handled = true

proc recover(L: State; at: int): bool {.raises.} =
  ## The pcall in frame `at` gets the error. True if `execute` has to return.
  if int(L.frames[at].nvar) == 1 and not L.handled: handle(L, at)
  L.handled = false
  L.nf = at + 1
  L.guards = int(L.frames[at].guards) + 1          # closing is still inside the call
  let base = int(L.frames[at].base)
  L.frames[at].flags.incl ffClosing
  L.stack[base] = move(L.err)
  if closeNext(L): return false
  L.stack[base - 1] = vBool(false)
  L.guards = int(L.frames[at].guards)
  dropHandlerStack L
  result = finishFrame(L, base - 1, 2)

proc attempt(L: State; start: Start; x, nargs, nres: int): bool =
  ## False if there was an error.
  result = true
  try:
    let done = case start
      of stCall: not startCall(L, x, nargs, nres, lkFresh)
      of stResume:
        # A plain yield used as a statement has no results to move. With no hook
        # and a Lua caller, popping its native frame is the entire return.
        let f = addr rawData(L.frames)[L.nf - 1]
        if f.nres == 0 and f.link == lkPlain and L.hookMask == 0 and L.nf > 1 and
            rawData(L.frames)[L.nf - 2].kind == fkLua:
          dec L.nf
          false
        else: finishFrame(L, L.top - nargs, nargs)
      of stRecover: recover(L, x)
    if not done: run L
  except: result = false

proc handleOuter*(L: State) =
  ## The message handler has to see all frames, so it runs before a native function catches the error.
  let outer = findPcall(L, 0)
  if outer >= max(L.handling, L.shield) and outer >= 0 and int(L.frames[outer].nvar) == 1 and not L.handled:
    handle(L, outer)

proc loadMessage*(L: State; error: string): Value =
  ## What `loadChunk` says. A chunk with too much nesting is an error of the running function in the original, so the
  ## message handler sees it.
  result = vStr(error)
  if error == TooDeep:
    L.err = result
    L.handled = false
    let top = L.top
    handleOuter L
    L.top = top                       # a handler that failed leaves it anywhere
    L.handled = false
    result = move L.err

proc catch(L: State; bottom, guards: int) {.raises, noinline.} =
  ## After an error above frame `bottom`: goes on in the protected calls there, if there are any.
  var ok = false
  while not ok and not L.yielded:
    let at = findPcall(L, bottom)
    if at < 0:
      handleOuter L
      if L == L.g.main or bottom > 0: L.nf = bottom      # the frames of a dead coroutine can still be looked at
      L.guards = guards
      dec L.depth
      raise Failure
    ok = attempt(L, stRecover, at, 0, 0)

proc execute(L: State; start: Start; bottom, x, nargs, nres: int) {.raises.} =
  ## Runs everything above frame `bottom` until it is done, or until the thread yields.
  if start != stResume and L.nest + L.depth + L.guards >= MaxDepth: fail(L, "C stack overflow")
  let guards = L.guards
  inc L.depth
  if not attempt(L, start, x, nargs, nres): catch(L, bottom, guards)
  dec L.depth

proc runClosure(L: State; cl: Closure; fn, nargs, nres: int): bool =
  result = true
  try:
    enterLua(L, cl, fn, nargs, nres, lkFresh)
    run L
  except: result = false

proc call*(L: State; fn, nargs, nres: int) {.raises.} =
  ## For native functions: calls and waits for the results.
  let f = addr rawData(L.stack)[fn]
  if f.kind == kClosure:
    if L.nest + L.depth + L.guards >= MaxDepth: fail(L, "C stack overflow")
    let bottom = L.nf
    let guards = L.guards
    inc L.depth
    if not runClosure(L, f.cl, fn, nargs, nres): catch(L, bottom, guards)
    dec L.depth
  elif f.kind == kNative and f.nat.special <= spIpairs: callNative(L, f.nat, fn, nargs, nres, lkFresh)
  else: execute(L, stCall, L.nf, fn, nargs, nres)

proc putArguments(L: State; f, x, y: ptr Value; nargs: int): int {.raises, inline.} =
  result = L.top
  ensureStack(L, result + 3)
  let s = rawData(L.stack)
  copyValue(addr s[result], f)
  copyValue(addr s[result + 1], x)
  if nargs > 1: copyValue(addr s[result + 2], y)
  L.top = result + 1 + nargs

proc callValue*(L: State; f, x, y: Value; nargs = 2): Value {.raises.} =
  ## Calls `f` with one or two arguments, for one result.
  let fn = putArguments(L, addr f, addr x, addr y, nargs)
  call(L, fn, nargs, 1)
  result = move(rawData(L.stack)[fn])
  L.top = fn

proc callTest*(L: State; f, x, y: Value): bool {.raises.} =
  ## The same for a function that gives true or false.
  let fn = putArguments(L, addr f, addr x, addr y, 2)
  call(L, fn, 2, 1)
  result = truthy(rawData(L.stack)[fn])
  L.top = fn

proc protectedCall*(L: State; fn, nargs: int): bool {.raises.} =
  ## Like `pcall`: stack[fn + 1] is the function. The results are in stack[fn] ..< top, true or false first.
  execute(L, stCall, L.nf, fn, nargs + 1, -1)
  result = truthy(L.stack[fn])

proc closeAll(L: State) =
  ## Closes all variables of a thread that will not go on. An error of a metamethod replaces the one before.
  L.nf = 0
  while L.tbc.len > 0:
    let at = L.tbc[L.tbc.len - 1]
    L.top = at + 1
    let v = closable(L, at)
    discard pop(L.tbc)
    let f = metamethod(L, v, evClose)
    let error = if L.failed: L.err else: vNil()
    try: discard callValue(L, f, v, error)
    except:
      L.nf = 0
      L.failed = true

proc closeThread*(L, co: State): bool =
  ## True if there was no error, otherwise it is in co.err.
  co.nest = L.nest + L.depth + L.guards
  co.guards = 0
  co.depth = 2            # nothing can yield now
  co.status = stRunning
  L.status = stNormal
  co.nf = 0
  closeAll co
  L.status = stRunning
  co.depth = 0
  co.status = stDead
  result = not co.failed
  co.failed = false
  co.stack = @[]
  co.frames = @[]
  co.top = 0

proc resume*(L, co: State; nargs: int): bool {.raises.} =
  ## Goes on in a suspended thread. The arguments are at its top, afterwards co.nyield values are there.
  co.status = stRunning
  L.status = stNormal
  co.nest = L.nest + L.depth + L.guards
  result = true
  try:
    if co.nf == 0: execute(co, stCall, 0, co.top - nargs - 1, nargs, -1)
    else: execute(co, stResume, 0, 0, nargs, 0)
  except: result = false
  L.status = stRunning
  if co.yielded:
    co.yielded = false
    co.status = stSuspended
  else:
    co.status = stDead
    co.nyield = if result: co.top else: 0
    co.failed = not result

proc yieldValues*(L: State; n: int) {.raises.} =
  ## The last `n` values of the stack are for the thread that called `resume`.
  if L == L.g.main: fail(L, "attempt to yield from outside a coroutine")
  if L.depth > 1: fail(L, "attempt to yield across a C-call boundary")
  L.nyield = n
  L.yielded = true
  raise Failure

proc finishState*(L: State) =
  ## The end of the program: closes the variables of the main thread and runs all finalizers.
  let g = L.g
  g.main.depth = 0
  closeAll(g.main)
  g.isBusy = false
  g.isClosing = true
  while g.final.len > 0:
    let t = pop(g.final)
    t.e.isFinal = false
    g.pending.add t
  runFinalizers(g.main)

proc closeState*(L: State) =
  ## Also frees the memory.
  let g = L.g
  finishState(L)
  dropTexts()
  dropCutTexts()
  # The collector does not follow `Global`, so a table that refers to the main thread would never be freed.
  unpin(g.globals)
  g.globals = nil
  g.registry = nil
  for i in 0 ..< g.metas.len: g.metas[i] = nil
  g.main = nil

# ---- operations for native functions ----

proc getIndex*(L: State; t, k: Value): Value {.raises.} =
  result = vNil()
  var holder = vNil()
  if not findIndex(L, t, k, -1, result, holder): result = callValue(L, result, holder, k)

proc setIndex*(L: State; t, k, v: Value) {.raises.} =
  var f = vNil()
  var holder = vNil()
  if storeIndex(L, t, k, v, -1, f, holder): return
  let fn = L.top
  push(L, f)
  push(L, holder)
  push(L, k)
  push(L, v)
  call(L, fn, 3, 0)
  L.top = fn

proc rawStore*(L: State; t: LuaTable; k, v: Value) {.raises.} =
  if k.kind == kNil: fail(L, "table index is nil")
  if k.kind == kFloat and k.f != k.f: fail(L, "table index is NaN")
  insert(L, t, k, v)

proc isEqual*(L: State; a, b: Value): bool {.raises.} =
  if not needsMeta(a, b): return rawEquals(a, b)
  let f = binaryMeta(L, a, b, evEq)
  result = f != nil and truthy(callValue(L, f[], a, b))

proc isLess*(L: State; a, b: Value): bool {.raises.} =
  result = false
  if tryOrder(a, b, true, result): return
  let f = binaryMeta(L, a, b, evLt)
  if f == nil: orderError(L, a, b)
  result = truthy(callValue(L, f[], a, b))

proc lengthOf*(L: State; v: Value): int64 {.raises.} =
  let f = metamethod(L, v, evLen)
  if f.kind == kNil:
    if v.kind == kTable: return length(v.t)
    if v.kind == kStr: return int64(v.s.s.len)
    typeError(L, v, -1, "get length of")
  result = 0
  if not toInt(callValue(L, f, v, v), result): failNative(L, "object length is not an integer")
