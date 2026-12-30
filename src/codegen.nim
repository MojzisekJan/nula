# The code generator: a syntax tree to prototypes with instructions.
#
# Local variables have fixed registers from the bottom of the frame, temporary values are above them like on a stack.
# A variable that a closure captures lives in a cell, and its register holds the cell. Every pass over its declaration
# makes a new cell, so each round of a loop has its own variable and nothing has to be done when a block ends.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, opcodes, syntax, parser, tables, lexer, bytes

const
  MaxRegisters = 254      ## as in the original
  All = -1                ## as many results as there are
  NoJump = -1
  LongChain = 16          ## links of a chain of operators or suffixes that are done with nested calls

type
  Jump = object
    pc, label: int

  JumpList = int
    ## The last one of some jumps that go to the same place, or NoJump. Until then `b` of each has the one before it.

  Fn = object
    ## A function that is being generated.
    p: Proto
    free: int             ## first free register
    level: int            ## registers that belong to variables
    active: seq[int]      ## visible variables, the same as in the parser
    debugIndex: seq[int]  ## for each of them its entry in Proto.locVars, or -1
    jumps: seq[Jump]      ## to labels, patched at the end
    constants: LuaTable   ## constant -> index

  Gen = object
    longTexts: LuaTable  ## equal long strings of a chunk are one object, the short ones are in `sharedText`
    t: Tree
    error: string
    work: seq[int32]     ## operands that wait, each user takes only what it has added
    line: int            ## where the expression or statement is that needs registers now
    depth: int           ## calls of `exprNext` inside each other
    ready: int32         ## the first operand whose value is in the next free register already, or 0
    lines: seq[seq[int32]]   ## with a place for each function of the chunk if someone wants them

# ---- instructions ----

proc fail(g: var Gen; line: int; msg: string) {.raises, noreturn.} =
  g.error = chunkId(g.t.source) & ":" & $line & ": " & msg
  raise SyntaxError

proc emit(f: var Fn; op: Op; a, b, c, line: int): int {.discardable.} =
  result = f.p.code.len
  f.p.code.add ins(op, a, b, c)
  f.p.lines.add int32(line)

proc lastLine(f: Fn): int =
  ## The line of the last instruction, for one that the original does not have.
  if f.p.lines.len == 0: 0 else: int(f.p.lines[f.p.lines.len - 1])

proc here(f: Fn): int {.inline.} = f.p.code.len

proc patch(f: var Fn; at, target: int) = f.p.code[at].b = int32(target - at - 1)

proc addJump(f: var Fn; list: var JumpList; at: int) =
  f.p.code[at].b = int32(list)
  list = at

proc patchAll(f: var Fn; list: JumpList; target: int) =
  var at = list
  while at != NoJump:
    let before = int(f.p.code[at].b)
    patch(f, at, target)
    at = before

proc reserve(g: var Gen; f: var Fn; n: int) {.raises.} =
  f.free = f.free + n
  if f.free > MaxRegisters:
    fail(g, g.line, "function or expression needs too many registers")
  if f.free > f.p.maxStack: f.p.maxStack = f.free

proc constantKey(v: Value): Value =
  # 1 and 1.0 are the same key of a table, but not the same constant, and nil is no key. No constant is a light userdata,
  # and the number for nil is a NaN.
  case v.kind
  of kFloat: vLight(cast[uint](v.f))
  of kNil: vLight(high(uint))
  else: v

proc checkMemory(g: var Gen; size: int) {.raises.} =
  if not hasMemory(size):
    g.error = "not enough memory"
    raise SyntaxError

proc constant(g: var Gen; f: var Fn; v: Value): int {.raises.} =
  let key = constantKey(v)
  let old = get(f.constants, key)
  if old.kind == kInt: return int(old.i)
  checkMemory(g, memoryToAdd(f.constants))
  result = f.p.k.len
  if v.kind == kStr and v.s.s.len > LongText:
    let same = get(g.longTexts, v)
    if same.kind == kNil:
      set(g.longTexts, v, v)
      f.p.k.add v
    else: f.p.k.add same
  else: f.p.k.add (if v.kind == kStr: sharedText(v) else: v)
  set(f.constants, key, vInt(result))

proc kind(g: Gen; n: int32): NodeKind {.inline.} = g.t.nodes[int(n)].kind

proc isConstant(g: Gen; n: int32): bool = kind(g, n) in {nNil, nTrue, nFalse, nNumber, nString}

proc constantOf(g: Gen; n: int32): Value =
  let e = g.t.nodes[int(n)]
  case e.kind
  of nNil: vNil()
  of nTrue: vBool(true)
  of nFalse: vBool(false)
  else: g.t.literals[int(e.a)]

proc isMulti(g: Gen; n: int32): bool = kind(g, n) in {nCall, nMethod, nVararg}

# ---- variables ----

proc isCaptured(g: Gen; v: int32): bool = g.t.variables[int(v)].captured

proc activate(g: var Gen; f: var Fn; v, reg: int) =
  ## The register already has the value.
  f.active.add v
  if g.t.variables[v].attrib == atConstant:
    f.debugIndex.add -1
    return
  g.t.variables[v].reg = reg
  f.level = reg + 1
  if g.t.variables[v].captured: emit(f, opNewCell, reg, 0, 0, lastLine(f))
  f.debugIndex.add f.p.locVars.len
  f.p.locVars.add LocVar(name: g.t.variables[v].name, startPc: here(f), endPc: high(int), reg: reg)

proc closesFrom(g: Gen; f: Fn; active: int): bool =
  ## Is there a variable that must be closed when all behind `active` go out of scope?
  for i in active ..< f.active.len:
    if g.t.variables[f.active[i]].attrib == atClose: return true
  result = false

proc registerOf(g: Gen; f: Fn; active: int): int =
  ## The first register of the variables behind `active`.
  for i in active ..< f.active.len:
    if g.t.variables[f.active[i]].attrib != atConstant: return g.t.variables[f.active[i]].reg
  result = f.level

proc endScope(g: Gen; f: var Fn; active: int; line: int; close = true) =
  if close and closesFrom(g, f, active): emit(f, opClose, registerOf(g, f, active), 0, 0, line)
  f.level = registerOf(g, f, active)
  for i in active ..< f.active.len:
    if f.debugIndex[i] >= 0: f.p.locVars[f.debugIndex[i]].endPc = here(f)
  shrink(f.active, active)
  shrink(f.debugIndex, active)
  f.free = f.level

# ---- expressions ----

proc exprTo(g: var Gen; f: var Fn; n: int32; t: int) {.raises.}
proc call(g: var Gen; f: var Fn; n: int32; results: int): int {.raises.}
proc condJump(g: var Gen; f: var Fn; n: int32; wanted: bool; jumps: var JumpList) {.raises.}
proc exprNext(g: var Gen; f: var Fn; n: int32): int {.raises, discardable.}
proc table(g: var Gen; f: var Fn; n: int32; t: int) {.raises.}
proc closure(g: var Gen; f: var Fn; n: int32; t: int) {.raises.}

proc isArith(g: Gen; n: int32): bool = kind(g, n) == nBinary and g.t.nodes[int(n)].op <= oShr

proc firstOperand(g: Gen; n: int32): int32 =
  ## The operand that the code for `n` begins with, if it can have a long chain of links to the left. Else 0.
  let e = g.t.nodes[int(n)]
  result = 0
  case e.kind
  of nIndex, nCall, nMethod: result = e.a
  of nBinary:
    if e.op != oConcat: result = e.a
    if isArith(g, n):
      while isArith(g, result): result = g.t.nodes[int(result)].a
  else: discard
  if kind(g, result) notin {nIndex, nCall, nMethod, nBinary}: result = 0

proc startChain(g: var Gen; f: var Fn; n: int32) {.raises.} =
  ## Evaluates some inner parts of a long chain before `n`, the innermost first. Each one goes to the register where the
  ## next one looks for its first operand, so the code is the same as with a nested call for each link.
  var parts: seq[int32] = @[]
  var part = firstOperand(g, n)
  var links = 1
  while part != 0:
    if links mod LongChain == 0: parts.add part
    part = firstOperand(g, part)
    inc links
  let base = f.free
  while parts.len > 0:
    let next = parts.pop()
    g.depth = 0
    exprNext(g, f, next)
    f.free = base
    g.ready = next
  g.depth = 0

proc exprNext(g: var Gen; f: var Fn; n: int32): int {.raises, discardable.} =
  ## The value goes to the next free register.
  if n == g.ready:
    g.ready = 0
    result = f.free
    reserve(g, f, 1)
    return
  g.line = int(g.t.nodes[int(n)].at)
  let depth = g.depth
  g.depth = depth + 1
  if depth >= LongChain: startChain(g, f, n)
  if kind(g, n) in {nCall, nMethod}:
    result = call(g, f, n, 1)
    reserve(g, f, 1)
  else:
    result = f.free
    exprTo(g, f, n, result)             # its operands can use the same register
    reserve(g, f, 1)
  g.depth = depth

proc operand(g: var Gen; f: var Fn; n: int32): int {.raises.} =
  ## The register of a variable, or a temporary one.
  let e = g.t.nodes[int(n)]
  if e.kind == nLocal and not isCaptured(g, e.a): result = g.t.variables[int(e.a)].reg
  elif e.kind == nParen: result = operand(g, f, e.a)
  else: result = exprNext(g, f, n)

# A captured variable is read from its cell as late as a variable in a register: after the calls in the other operand, which
# may change it.

proc withoutParens(g: Gen; n: int32): int32 =
  result = n
  while kind(g, result) == nParen: result = g.t.nodes[int(result)].a

proc isCell(g: Gen; n: int32): bool =
  let e = g.t.nodes[int(withoutParens(g, n))]
  result = e.kind == nLocal and isCaptured(g, e.a)

proc lateOperand(g: var Gen; f: var Fn; n: int32): int {.raises.} =
  ## For a captured variable only the register, `loadLate` follows.
  if not isCell(g, n): return operand(g, f, n)
  result = f.free
  reserve(g, f, 1)

proc loadLate(g: Gen; f: var Fn; n: int32; reg, line: int) =
  if isCell(g, n): emit(f, opGetCell, reg, g.t.variables[int(g.t.nodes[int(withoutParens(g, n))].a)].reg, 0, line)

proc smallConstant(g: var Gen; f: var Fn; n: int32; k: var int): bool {.raises.} =
  ## Is it a constant that fits in operand `c`?
  result = false
  if isConstant(g, n):
    k = constant(g, f, constantOf(g, n))
    result = k <= MaxC

proc registerOrConstant(g: var Gen; f: var Fn; n: int32): int {.raises.} =
  if isConstant(g, n): -1 - constant(g, f, constantOf(g, n)) else: operand(g, f, n)

proc loadConstant(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let e = g.t.nodes[int(n)]
  case e.kind
  of nNil: emit(f, opLoadNil, t, 0, 0, int(e.at))
  of nTrue: emit(f, opLoadTrue, t, 0, 0, int(e.at))
  of nFalse: emit(f, opLoadFalse, t, 0, 0, int(e.at))
  else:
    let v = constantOf(g, n)
    if v.kind == kInt and v.i >= int64(low(int32)) and v.i <= int64(high(int32)):
      emit(f, opLoadI, t, int(v.i), 0, int(e.at))
    else: emit(f, opLoadK, t, constant(g, f, v), 0, int(e.at))

proc smallIndex(g: Gen; n: int32; i: var int): bool =
  result = false
  if kind(g, n) == nNumber:
    let v = g.t.literals[int(g.t.nodes[int(n)].a)]
    if v.kind == kInt and v.i >= 0 and v.i <= int64(MaxC):
      i = int(v.i)
      result = true

type Place = object
  ## A field of a table that is read or written.
  op: Op                  ## opGetTabUp, opGetTable, opGetInt or opGetField
  tab, key: int
  lateTab, lateKey: int32 ## captured variables that go to these registers with `finish`, or 0

proc isAssigned(g: Gen; targets, variable: int32): bool =
  ## Is the variable of the node `variable` one of the targets?
  let v = g.t.nodes[int(withoutParens(g, variable))]
  var n = targets
  result = false
  while n != 0 and not result:
    result = kind(g, n) == v.kind and g.t.nodes[int(n)].a == v.a
    n = g.t.nodes[int(n)].next

proc finish(g: Gen; f: var Fn; p: Place; line: int) =
  if p.lateTab != 0: loadLate(g, f, p.lateTab, p.tab, line)
  if p.lateKey != 0: loadLate(g, f, p.lateKey, p.key, line)

proc place(g: var Gen; f: var Fn; n: int32; targets = 0'i32): Place {.raises.} =
  ## `targets` are variables and fields that are assigned together. The table and the key are in registers of their own
  ## then, because a variable is going to change. `finish` has to follow.
  let e = g.t.nodes[int(n)]
  var k = 0
  let isField = kind(g, e.b) == nString and smallConstant(g, f, e.b, k)
  let copy = targets != 0
  if isField and kind(g, e.a) == nUpval and not isAssigned(g, targets, e.a):
    return Place(op: opGetTabUp, tab: int(g.t.nodes[int(e.a)].a), key: k, lateTab: 0, lateKey: 0)
  let lateTab = if isCell(g, e.a) and not (copy and isAssigned(g, e.next, e.a)): e.a else: 0'i32
  let lateKey = if isCell(g, e.b) and not (copy and isAssigned(g, e.next, e.b)): e.b else: 0'i32
  let tab = if lateTab != 0: lateOperand(g, f, e.a) elif copy: exprNext(g, f, e.a) else: operand(g, f, e.a)
  if isField: return Place(op: opGetField, tab: tab, key: k, lateTab: lateTab, lateKey: 0)
  if smallIndex(g, e.b, k): return Place(op: opGetInt, tab: tab, key: k, lateTab: lateTab, lateKey: 0)
  let key = if lateKey != 0: lateOperand(g, f, e.b) elif copy: exprNext(g, f, e.b) else: operand(g, f, e.b)
  result = Place(op: opGetTable, tab: tab, key: key, lateTab: lateTab, lateKey: lateKey)

proc source(f: Fn; value: int): int =
  ## The operand RK for a value that is written somewhere.
  if value >= f.level: value or Temporary else: value

proc store(f: var Fn; p: Place; value, line: int) =
  let op = case p.op
    of opGetTabUp: opSetTabUp
    of opGetField: opSetField
    of opGetInt: opSetInt
    else: opSetTable
  emit(f, op, p.tab, source(f, value), p.key, line)

proc arithOp(op: Operator): Op = Op(ord(opAdd) + ord(op))

proc arithmetic(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  ## A long sum is a deep tree to the left, so this goes down in a loop.
  let bottom = g.work.len
  var left = n
  while isArith(g, left):
    g.work.add left
    left = g.t.nodes[int(left)].a
  let saved = f.free
  let isLate = isConstant(g, left)        # it follows the right operand, whose calls need less stack then
  var acc = if isLate: 0 else: lateOperand(g, f, left)
  var temp = t
  if t < f.level and g.work.len > bottom + 1:       # a variable that the rest of the expression may still read
    temp = f.free
    reserve(g, f, 1)
  while g.work.len > bottom:
    let e = g.t.nodes[int(g.work.pop())]
    let mark = f.free
    var k = 0
    let dest = if g.work.len == bottom: t else: temp
    if kind(g, e.b) == nNumber and smallConstant(g, f, e.b, k):
      if isLate and e.a == left: acc = exprNext(g, f, left)
      elif e.a == left: loadLate(g, f, left, acc, int(e.line))
      emit(f, Op(ord(arithOp(e.op)) + ord(opAddK) - ord(opAdd)), dest, acc, k, int(e.line))
    else:
      let right = operand(g, f, e.b)
      if isLate and e.a == left: acc = exprNext(g, f, left)
      elif e.a == left: loadLate(g, f, left, acc, int(e.line))
      emit(f, arithOp(e.op), dest, acc, right, int(e.line))
    acc = dest
    f.free = if dest >= f.level: max(mark, dest + 1) else: mark
  f.free = saved

proc concat(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let base = f.free
  var count = 1
  var line = 0
  var rest = n
  while kind(g, rest) == nBinary and g.t.nodes[int(rest)].op == oConcat:
    exprNext(g, f, g.t.nodes[int(rest)].a)
    line = int(g.t.nodes[int(rest)].line)
    rest = g.t.nodes[int(rest)].b
    inc count
  exprNext(g, f, rest)
  emit(f, opConcat, t, base, count, line)
  f.free = base

proc boolean(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  ## The value of a comparison.
  let line = int(g.t.nodes[int(n)].at)
  var yes = NoJump
  condJump(g, f, n, true, yes)
  emit(f, opLoadFalse, t, 0, 0, line)
  emit(f, opJmp, 0, 1, 0, line)
  patchAll(f, yes, here(f))
  emit(f, opLoadTrue, t, 0, 0, line)

proc isLogic(g: Gen; n: int32): bool =
  let e = g.t.nodes[int(n)]
  case e.kind
  of nAnd, nOr: true
  of nBinary: e.op >= oEq and e.op <= oGe
  of nUnary: e.op == oNot
  else: false

proc unary(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let e = g.t.nodes[int(n)]
  if e.op == oNot and isLogic(g, e.a):
    boolean(g, f, n, t)
    return
  let op = case e.op
    of oNeg: opUnm
    of oBnot: opBnot
    of oNot: opNot
    else: opLen
  let r = operand(g, f, e.a)
  emit(f, op, t, r, 0, int(e.line))

type Logic = object
  ## Jumps out of `and` and `or`.
  done: JumpList          ## the value is in the register
  yes, no: JumpList       ## the value is true or false

proc pushOperands(g: var Gen; n: int32): int32 =
  ## The operands of a chain of `and`, or of one of `or`, wait in `work`, the second one on top. The result is the first.
  let k = kind(g, n)
  result = n
  while kind(g, result) == k:
    g.work.add g.t.nodes[int(result)].b
    result = g.t.nodes[int(result)].a

proc decide(g: var Gen; f: var Fn; n: int32; wanted: bool; t: int; jumps: var Logic) {.raises.} =
  ## Jumps with the value of `n` if it is true (or false, as wanted), else goes on behind this code.
  let e = g.t.nodes[int(n)]
  if e.kind == (if wanted: nOr else: nAnd):       # each operand alone can decide
    let bottom = g.work.len
    let first = pushOperands(g, n)
    decide(g, f, first, wanted, t, jumps)
    while g.work.len > bottom: decide(g, f, g.work.pop(), wanted, t, jumps)
  elif e.kind == nAnd or e.kind == nOr:
    var skip = NoJump
    condJump(g, f, e.a, not wanted, skip)
    decide(g, f, e.b, wanted, t, jumps)
    patchAll(f, skip, here(f))
  elif isLogic(g, n):
    if wanted: condJump(g, f, n, true, jumps.yes) else: condJump(g, f, n, false, jumps.no)
  else:
    exprTo(g, f, n, t)
    addJump(f, jumps.done, emit(f, opTest, t, 0, (if wanted: 1 else: 0), int(e.at)))

proc andOr(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  ## The second operand may still read a variable, so its register gets only the final value.
  let e = g.t.nodes[int(n)]
  let line = int(e.at)
  var dest = t
  if t < f.level:
    dest = f.free
    reserve(g, f, 1)
    f.free = dest                         # needed only until the last operand begins
  var jumps = Logic(done: NoJump, yes: NoJump, no: NoJump)
  decide(g, f, e.a, e.kind == nOr, dest, jumps)
  exprTo(g, f, e.b, dest)
  if jumps.yes != NoJump or jumps.no != NoJump:
    let hasBoth = jumps.yes != NoJump and jumps.no != NoJump
    emit(f, opJmp, 0, (if hasBoth: 3 else: 1), 0, line)
    if jumps.no != NoJump:
      patchAll(f, jumps.no, here(f))
      emit(f, opLoadFalse, dest, 0, 0, line)
      if hasBoth: emit(f, opJmp, 0, 1, 0, line)
    if jumps.yes != NoJump:
      patchAll(f, jumps.yes, here(f))
      emit(f, opLoadTrue, dest, 0, 0, line)
  patchAll(f, jumps.done, here(f))
  if dest != t: emit(f, opMove, t, dest, 0, line)

proc exprTo(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let e = g.t.nodes[int(n)]
  let saved = f.free
  if t >= f.p.maxStack: f.p.maxStack = t + 1
  case e.kind
  of nNil, nTrue, nFalse, nNumber, nString: loadConstant(g, f, n, t)
  of nVararg: emit(f, opVararg, t, 0, 2, int(e.line))
  of nFunction: closure(g, f, n, t)
  of nLocal:
    let r = g.t.variables[int(e.a)].reg
    if isCaptured(g, e.a): emit(f, opGetCell, t, r, 0, int(e.at))
    elif r != t: emit(f, opMove, t, r, 0, int(e.at))
  of nUpval: emit(f, opGetUpval, t, int(e.a), 0, int(e.at))
  of nIndex:
    let p = place(g, f, n)
    finish(g, f, p, int(e.at))
    emit(f, p.op, t, p.tab, p.key, int(e.at))
  of nCall, nMethod:
    let r = call(g, f, n, 1)
    if r != t: emit(f, opMove, t, r, 0, int(e.at))
  of nBinary:
    if e.op == oConcat: concat(g, f, n, t)
    elif e.op >= oEq: boolean(g, f, n, t)
    else: arithmetic(g, f, n, t)
  of nUnary: unary(g, f, n, t)
  of nAnd, nOr: andOr(g, f, n, t)
  of nParen: exprTo(g, f, e.a, t)
  of nTable: table(g, f, n, t)
  else: fail(g, int(e.line), "unexpected node in an expression")
  f.free = saved

# ---- conditions ----

proc comparison(op: Operator; wanted: bool): Op =
  case op
  of oEq: (if wanted: opEq else: opNe)
  of oNe: (if wanted: opNe else: opEq)
  of oLt, oGt: (if wanted: opLt else: opNotLt)
  else: (if wanted: opLe else: opNotLe)

proc withConstant(op: Op; mirrored: bool): Op =
  ## `mirrored`: the constant is the left operand of < or <=.
  case op
  of opEq: opEqK
  of opNe: opNeK
  of opLt: (if mirrored: opGtK else: opLtK)
  of opNotLt: (if mirrored: opNotGtK else: opNotLtK)
  of opLe: (if mirrored: opGeK else: opLeK)
  else: (if mirrored: opNotGeK else: opNotLeK)

proc compareJump(g: var Gen; f: var Fn; n: int32; wanted: bool): int {.raises.} =
  let e = g.t.nodes[int(n)]
  let line = int(e.line)
  let saved = f.free
  let op = comparison(e.op, wanted)
  let isEquality = e.op == oEq or e.op == oNe
  let swapped = e.op == oGt or e.op == oGe       # a > b is b < a
  var k = 0
  if (isEquality or kind(g, e.b) == nNumber) and smallConstant(g, f, e.b, k):
    let r = operand(g, f, e.a)
    result = emit(f, withConstant(op, swapped), r, 0, k, line)
  elif (isEquality or kind(g, e.a) == nNumber) and smallConstant(g, f, e.a, k):
    let r = operand(g, f, e.b)
    result = emit(f, withConstant(op, not swapped), r, 0, k, line)
  else:
    let a = lateOperand(g, f, e.a)
    let b = operand(g, f, e.b)
    loadLate(g, f, e.a, a, line)
    result = if swapped: emit(f, op, b, 0, a, line) else: emit(f, op, a, 0, b, line)
  f.free = saved

proc condJump(g: var Gen; f: var Fn; n: int32; wanted: bool; jumps: var JumpList) {.raises.} =
  ## Jumps if the value of `n` is true (or false, as wanted), else goes on behind this code.
  let e = g.t.nodes[int(n)]
  case e.kind
  of nNil, nFalse:
    if not wanted: addJump(f, jumps, emit(f, opJmp, 0, 0, 0, int(e.at)))
  of nTrue, nNumber, nString:
    if wanted: addJump(f, jumps, emit(f, opJmp, 0, 0, 0, int(e.at)))
  of nAnd, nOr:
    if wanted == (e.kind == nOr):         # each operand alone can decide
      let bottom = g.work.len
      let first = pushOperands(g, n)
      condJump(g, f, first, wanted, jumps)
      while g.work.len > bottom: condJump(g, f, g.work.pop(), wanted, jumps)
    else:
      var skip = NoJump
      condJump(g, f, e.a, not wanted, skip)
      condJump(g, f, e.b, wanted, jumps)
      patchAll(f, skip, here(f))
  else:
    if e.kind == nUnary and e.op == oNot: condJump(g, f, e.a, not wanted, jumps)
    elif e.kind == nBinary and e.op >= oEq and e.op <= oGe: addJump(f, jumps, compareJump(g, f, n, wanted))
    else:
      let saved = f.free
      let r = operand(g, f, n)
      addJump(f, jumps, emit(f, opTest, r, 0, (if wanted: 1 else: 0), int(e.at)))
      f.free = saved

# ---- lists, calls and constructors ----

proc exprMulti(g: var Gen; f: var Fn; n: int32; results: int) {.raises.} =
  ## The results of a call or of `...` go to the next free registers, which are not reserved.
  if kind(g, n) == nVararg:
    emit(f, opVararg, f.free, 0, results + 1, int(g.t.nodes[int(n)].line))
    reserve(g, f, 1)                      # there must be one, even if it stays empty
    dec f.free
  else: discard call(g, f, n, results)

proc exprList(g: var Gen; f: var Fn; first: int32; wanted: int; line = 0): int {.raises, discardable.} =
  ## Puts exactly `wanted` values into the next registers. For All the result is their number, or All.
  var n = first
  result = 0
  while n != 0:
    let after = g.t.nodes[int(n)].next
    if after == 0 and isMulti(g, n) and (wanted == All or wanted > result):
      if wanted == All:
        exprMulti(g, f, n, All)
        return All
      exprMulti(g, f, n, wanted - result)
      reserve(g, f, wanted - result)
      return wanted
    if wanted == All or result < wanted:
      exprNext(g, f, n)
      inc result
    elif not isConstant(g, n):            # more values than variables
      let saved = f.free
      exprNext(g, f, n)
      f.free = saved
    n = after
  if wanted > result:
    let missing = wanted - result
    emit(f, opLoadNil, f.free, missing - 1, 0, line)
    reserve(g, f, missing)
    result = wanted

proc call(g: var Gen; f: var Fn; n: int32; results: int): int {.raises.} =
  ## The results begin at the returned register, which is free again.
  let e = g.t.nodes[int(n)]
  result = f.free
  let base = result
  var given = 0
  if e.kind == nMethod:
    let obj = operand(g, f, e.a)
    f.free = base
    reserve(g, f, 2)
    let name = g.t.literals[int(e.c)]
    let k = constant(g, f, name)
    if k <= MaxC: emit(f, opSelf, base, obj, k, int(e.d))
    else:
      emit(f, opMove, base + 1, obj, 0, int(e.line))
      emit(f, opLoadK, base, k, 0, int(e.line))
      emit(f, opGetTable, base, base + 1, base, int(e.line))
    given = 1
  else: exprNext(g, f, e.a)
  let count = exprList(g, f, e.b, All)
  let args = if count == All: All else: count + given
  emit(f, opCall, base, args, results + 1, int(e.line))
  f.free = base
  if results > 0 and base + results > f.p.maxStack:
    reserve(g, f, results)
    f.free = base

proc flush(f: var Fn; t, batch, count, line: int) =
  let wanted = if count == All: AllItems else: count
  emit(f, opSetList, t, wanted or (batch shr 16 shl 8), batch and MaxC, line)
  f.free = t + 1

proc fields(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  ## The items wait behind the table until 50 of them are complete.
  let line = int(g.t.nodes[int(n)].at)
  var i = g.t.nodes[int(n)].a
  var waiting = 0
  var batch = 0
  while i != 0:
    let e = g.t.nodes[int(i)]
    if e.kind == nPair:
      let saved = f.free
      var k = 0
      var p = Place(op: opGetTable, tab: t, key: 0)
      if kind(g, e.a) == nString and smallConstant(g, f, e.a, k): p = Place(op: opGetField, tab: t, key: k)
      elif smallIndex(g, e.a, k): p = Place(op: opGetInt, tab: t, key: k)
      else:
        p.key = lateOperand(g, f, e.a)
        if isCell(g, e.a): p.lateKey = e.a
      let v = registerOrConstant(g, f, e.b)
      finish(g, f, p, int(e.line))
      store(f, p, v, int(e.line))
      f.free = saved
    elif e.next == 0 and isMulti(g, e.a):
      exprMulti(g, f, e.a, All)
      flush(f, t, batch, All, line)
      waiting = 0
    else:
      exprNext(g, f, e.a)
      inc waiting
      if waiting == FieldsPerFlush:
        flush(f, t, batch, waiting, int(g.t.nodes[int(e.a)].at))
        waiting = 0
        inc batch
    i = e.next
  if waiting > 0: flush(f, t, batch, waiting, line)

proc table(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let e = g.t.nodes[int(n)]
  var dest = t
  if t == f.free: reserve(g, f, 1)
  elif t != f.free - 1 or t < f.level:      # the items need the registers behind it
    dest = f.free
    reserve(g, f, 1)
  emit(f, opNewTable, dest, int(e.b), min(int(e.c), MaxC), int(e.line))
  fields(g, f, n, dest)
  if dest != t: emit(f, opMove, t, dest, 0, int(e.at))

# ---- statements ----

proc statements(g: var Gen; f: var Fn; first: int32) {.raises.}

proc block0(g: var Gen; f: var Fn; first, last: int32) {.raises.} =
  ## `last` is the line of the last token in it.
  let active = f.active.len
  statements(g, f, first)
  endScope(g, f, active, int(last))

proc assignTo(g: var Gen; f: var Fn; target: int32; value, line: int) =
  ## Assigns to a variable. A negative `value` is a constant.
  let e = g.t.nodes[int(target)]
  if e.kind == nUpval: emit(f, opSetUpval, int(e.a), source(f, value), 0, line)
  else:
    let r = g.t.variables[int(e.a)].reg
    if isCaptured(g, e.a): emit(f, opSetCell, r, source(f, value), 0, line)
    elif value < 0: emit(f, opLoadK, r, -1 - value, 0, line)
    elif value != r: emit(f, opMove, r, value, 0, line)

proc assignOne(g: var Gen; f: var Fn; target, value: int32; line: int) {.raises.} =
  let e = g.t.nodes[int(target)]
  if e.kind == nIndex:
    let p = place(g, f, target)
    let v = registerOrConstant(g, f, value)
    finish(g, f, p, line)
    store(f, p, v, line)
  elif e.kind == nLocal and not isCaptured(g, e.a):
    let reg = g.t.variables[int(e.a)].reg
    let v = g.t.nodes[int(value)]
    if v.kind == nBinary and v.op == oConcat and v.at != v.line:       # a hook sees where the result is moved
      emit(f, opMove, reg, exprNext(g, f, value), 0, int(v.at))
    else: exprTo(g, f, value, reg)
  else:
    let v = registerOrConstant(g, f, value)
    assignTo(g, f, target, v, line)

proc assignMany(g: var Gen; f: var Fn; first, values: int32; line: int) {.raises.} =
  var targets: seq[int32] = @[]
  var places: seq[Place] = @[]
  var n = first
  while n != 0:
    targets.add n
    if kind(g, n) == nIndex: places.add place(g, f, n, first)
    else: places.add Place(op: opMove, tab: 0, key: 0, lateTab: 0, lateKey: 0)
    n = g.t.nodes[int(n)].next
  let base = f.free
  exprList(g, f, values, targets.len, line)
  for i in 0 ..< places.len: finish(g, f, places[i], line)
  var i = targets.len
  while i > 0:
    dec i
    if places[i].op == opMove: assignTo(g, f, targets[i], base + i, line)
    else: store(f, places[i], base + i, line)

proc assign(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let isSingle = g.t.nodes[int(e.a)].next == 0 and g.t.nodes[int(e.b)].next == 0
  if isSingle: assignOne(g, f, e.a, e.b, int(e.line))
  else: assignMany(g, f, e.a, e.b, int(e.line))

proc localStatement(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let first = int(e.a)
  let count = int(e.c)
  let hasConstant = g.t.variables[first + count - 1].attrib == atConstant
  let base = f.free
  exprList(g, f, e.b, (if hasConstant: count - 1 else: count), int(e.line))
  var toClose = -1
  for i in 0 ..< count:
    activate(g, f, first + i, base + i)
    if g.t.variables[first + i].attrib == atClose: toClose = base + i
  if toClose >= 0: emit(f, opTbc, toClose, 0, 0, int(e.line))

proc localFunction(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let reg = f.free
  reserve(g, f, 1)
  if isCaptured(g, e.a):
    let line = int(g.t.nodes[int(e.b)].line)       # the original has only the closure itself
    emit(f, opLoadNil, reg, 0, 0, line)
    activate(g, f, int(e.a), reg)
    let r = exprNext(g, f, e.b)
    emit(f, opSetCell, reg, r, 0, line)
  else:
    exprTo(g, f, e.b, reg)
    activate(g, f, int(e.a), reg)

proc isBreak(g: Gen; f: Fn; n: int32): bool =
  ## Is it a block with nothing but a `break` that has no variables to close?
  if n == 0: return false
  let e = g.t.nodes[int(n)]
  result = e.kind == nGoto and e.b == 1'i32 and e.next == 0 and not closesFrom(g, f, g.t.labels[int(e.a)].active)

proc ifStatement(g: var Gen; f: var Fn; first: int32) {.raises.} =
  var ends = NoJump
  var n = first
  while n != 0:
    let e = g.t.nodes[int(n)]
    if e.kind == nDo:                     # else
      block0(g, f, e.a, e.last)
      break
    if isBreak(g, f, e.b):
      var leave = NoJump
      condJump(g, f, e.a, true, leave)
      while leave != NoJump:
        f.jumps.add Jump(pc: leave, label: int(g.t.nodes[int(e.b)].a))
        leave = int(f.p.code[leave].b)
      n = e.c
      continue
    var skip = NoJump
    condJump(g, f, e.a, false, skip)
    block0(g, f, e.b, e.last)
    if e.c != 0: addJump(f, ends, emit(f, opJmp, 0, 0, 0, int(e.last)))
    patchAll(f, skip, here(f))
    n = e.c
  patchAll(f, ends, here(f))

proc placeLabel(g: var Gen; f: Fn; label: int32) = g.t.labels[int(label)].pc = here(f)

proc whileLoop(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  ## The condition stands behind the body, which saves one jump in each round.
  let start = here(f)
  let isEndless = kind(g, e.a) in {nTrue, nNumber, nString}
  if not isEndless: emit(f, opJmp, 0, 0, 0, int(e.line))
  let body = here(f)
  block0(g, f, e.b, e.last)
  if isEndless: patch(f, emit(f, opJmp, 0, 0, 0, int(e.last)), body)
  else:
    let condition = here(f)
    patch(f, start, condition)
    var again = NoJump
    condJump(g, f, e.a, true, again)
    if condition < here(f): f.p.lines[start] = f.p.lines[condition]
    patchAll(f, again, body)
  placeLabel(g, f, e.c)

proc repeatLoop(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let start = here(f)
  let active = f.active.len
  statements(g, f, e.a)
  if closesFrom(g, f, active):
    let r = exprNext(g, f, e.b)
    emit(f, opClose, registerOf(g, f, active), 0, 0, int(e.line))
    let at = emit(f, opTest, r, 0, 0, int(e.line))
    patch(f, at, start)
  else:
    var again = NoJump
    condJump(g, f, e.b, false, again)
    patchAll(f, again, start)
  endScope(g, f, active, int(e.line), close = false)
  placeLabel(g, f, e.c)

proc numericFor(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let active = f.active.len
  let base = f.free
  let line = int(e.line)
  var given = 0
  var n = e.b
  while n != 0:
    exprNext(g, f, n)
    inc given
    n = g.t.nodes[int(n)].next
  if given < 3:
    emit(f, opLoadI, f.free, 1, 0, lastLine(f))
    reserve(g, f, 1)
  for i in 0 ..< 3: activate(g, f, int(e.a) + i, base + i)
  let prep = emit(f, opForPrep, base, 0, 0, int(e.at))
  reserve(g, f, 1)
  let inner = f.active.len
  activate(g, f, int(e.a) + 3, base + 3)
  block0(g, f, e.c, e.last)
  endScope(g, f, inner, int(e.last))
  let loop = emit(f, opForLoop, base, 0, 0, line)
  patch(f, loop, prep + 1)
  patch(f, prep, here(f))
  endScope(g, f, active, line)
  placeLabel(g, f, e.d)

proc genericFor(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let active = f.active.len
  let base = f.free
  let line = int(e.line)
  let vars = int(e.e)
  exprList(g, f, e.b, 4, line)
  for i in 0 ..< 4: activate(g, f, int(e.a) + i, base + i)
  let prep = emit(f, opTforPrep, base, 0, 0, int(e.at))
  reserve(g, f, max(vars, 3))             # the call needs 3
  f.free = base + 4 + vars
  let inner = f.active.len
  for i in 0 ..< vars: activate(g, f, int(e.a) + 4 + i, base + 4 + i)
  block0(g, f, e.c, e.last)
  endScope(g, f, inner, int(e.last))
  patch(f, prep, here(f))
  emit(f, opTforCall, base, 0, vars, line)
  let loop = emit(f, opTforLoop, base, 0, 0, line)
  patch(f, loop, prep + 1)
  endScope(g, f, active, line)
  placeLabel(g, f, e.d)

proc returnStatement(g: var Gen; f: var Fn; e: SynNode) {.raises.} =
  let closes = closesFrom(g, f, 0)
  let line = int(e.line)
  let base = f.free
  if e.a == 0:
    emit(f, (if closes: opReturn else: opReturn0), base, 0, 0, line)
    return
  let isSingle = g.t.nodes[int(e.a)].next == 0
  if isSingle and not isMulti(g, e.a) and not closes:
    let r = operand(g, f, e.a)
    emit(f, opReturn1, r, 0, 0, line)
    return
  let count = exprList(g, f, e.a, All)
  if isSingle and not closes and kind(g, e.a) in {nCall, nMethod}:
    f.p.code[f.p.code.len - 1].op = opTailCall
    emit(f, opReturn, base, All, 0, line)      # for a function that is not written in Lua
  else: emit(f, opReturn, base, count, 0, line)

proc goTo(g: var Gen; f: var Fn; e: SynNode) =
  let active = g.t.labels[int(e.a)].active
  if closesFrom(g, f, active): emit(f, opClose, registerOf(g, f, active), 0, 0, int(e.line))
  let at = emit(f, opJmp, 0, 0, 0, int(e.line))
  f.jumps.add Jump(pc: at, label: int(e.a))

proc statement(g: var Gen; f: var Fn; n: int32) {.raises.} =
  let e = g.t.nodes[int(n)]
  g.line = int(e.line)
  case e.kind
  of nLocalStat: localStatement(g, f, e)
  of nLocalFunction: localFunction(g, f, e)
  of nAssign: assign(g, f, e)
  of nCallStat: discard call(g, f, e.a, 0)
  of nDo: block0(g, f, e.a, e.last)
  of nWhile: whileLoop(g, f, e)
  of nRepeat: repeatLoop(g, f, e)
  of nIf: ifStatement(g, f, n)
  of nForNum: numericFor(g, f, e)
  of nForIn: genericFor(g, f, e)
  of nReturn: returnStatement(g, f, e)
  of nGoto: goTo(g, f, e)
  of nLabel:
    placeLabel(g, f, e.a)
    statements(g, f, e.b)
  else: fail(g, int(e.line), "unexpected node in a block")
  f.free = f.level

proc statements(g: var Gen; f: var Fn; first: int32) {.raises.} =
  var n = first
  while n != 0:
    statement(g, f, n)
    n = g.t.nodes[int(n)].next

# ---- functions ----

proc function(g: var Gen; index: int): Proto {.raises.} =
  let d = addr g.t.functions[index]
  result = Proto(code: @[], lines: @[], k: @[], protos: @[], upvals: @[], locVars: @[], numParams: d.numParams,
                 maxStack: 2, isVararg: d.isVararg, source: g.t.source, lineDefined: d.line, lastLine: d.lastLine)
  var f = Fn(p: result, free: 0, level: 0, active: @[], debugIndex: @[], jumps: @[],
             constants: newTable())
  reserve(g, f, d.numParams)
  for i in 0 ..< d.numParams: activate(g, f, d.firstParam + i, i)
  statements(g, f, d.body)
  endScope(g, f, 0, d.lastLine)
  emit(f, opReturn0, 0, 0, 0, d.lastLine)
  for i in countdown(f.p.lines.len - 2, 0):       # cells of the parameters
    if f.p.lines[i] == 0'i32: f.p.lines[i] = f.p.lines[i + 1]
  if index == 0: result.lastLine = 0
  if g.lines.len > 0: g.lines[index] = result.lines
  for i in 0 ..< f.jumps.len:
    let j = f.jumps[i]
    patch(f, j.pc, g.t.labels[j.label].pc)

proc closure(g: var Gen; f: var Fn; n: int32; t: int) {.raises.} =
  let e = g.t.nodes[int(n)]
  let p = function(g, int(e.a))
  for i in 0 ..< g.t.functions[int(e.a)].upvalues.len:
    let u = g.t.functions[int(e.a)].upvalues[i]
    let idx = if u.fromLocal: g.t.variables[int(u.source)].reg else: int(u.source)
    p.upvals.add UpvalDesc(name: u.name, inStack: u.fromLocal, idx: idx)
  f.p.protos.add p
  emit(f, opClosure, t, f.p.protos.len - 1, 0, int(e.line))

proc parsed(src: sink string; source: string; error: var string): Gen {.raises.} =
  result = Gen(t: parse(src, source, error, forFunctions = false), longTexts: newTable(), error: "", work: @[], line: 1, depth: 0, ready: 0,
               lines: @[])

proc generate(g: var Gen; error: var string): Proto {.raises.} =
  try:
    checkMemory(g, g.t.nodes.len * 3 * (sizeof(Ins) + sizeof(int32)))      # the lists of the instructions are copied
    result = function(g, 0)
  except:
    error = g.error
    raise SyntaxError

proc functionLines*(src: sink string; source: string; error: var string): seq[seq[int32]] {.raises.} =
  ## For each function of the chunk, in the order of the parser, the lines of its instructions. A chunk that needs too
  ## many registers is an error here as in `compile`.
  var g = parsed(src, source, error)
  g.lines = newSeq[seq[int32]](g.t.functions.len)
  discard generate(g, error)
  result = move g.lines

proc compile*(src: sink string; source: string; error: var string): Proto {.raises.} =
  ## The prototype of a chunk. `error` gets the message before SyntaxError is raised.
  var g = parsed(src, source, error)
  result = generate(g, error)
  result.upvals.add UpvalDesc(name: "_ENV", inStack: true, idx: 0)
