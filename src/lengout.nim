# A statically checked subset of Lua 5.4 lowered to Leng. String bytes are escaped.
{.feature: "lenientnils".}
{.feature: "assumeSync".}
import syntax, parser, value
from lexer import chunkId
from codegen import functionLines

type Bounds = object
  known: bool
  lo, hi: int64

const StackGuard = slurp("nativestack.h")

type
  Shape = enum tyUnknown, tyVoid, tyInt, tyFloat, tyString, tyClosure
  Operand = object
    kind: Shape
    layout: int
    code: string
  Instance = object
    source, environment, child: int
    params, captures: seq[Shape]
    returns: Shape
    done, hasTailCall: bool
  TableMode = enum tmNone, tmEmpty, tmFlags, tmVector, tmSparse, tmFixed, tmRecord, tmFilling, tmDense
  Member = object
    name: string
    kind: Shape
    refId: int
  TableInfo = object
    mode: TableMode
    item: Shape
    length: int
    stride: int64
    fields: seq[Member]
    indexed, iterating, top: bool
  Generator = object
    code, defs, globals, reason, chunk: string
    active, callDepth: int
    instances: seq[Instance]
    funcs, layouts: seq[int]
    assigned, shared: seq[bool]
    tables: seq[TableInfo]
    typeCount, popTab: int
    recursive: bool
    vectorOwner: seq[int]
    kinds: seq[Shape]
    bounds: seq[Bounds]
    sizes: seq[int64]

proc scalar(kind: Shape; code: string): Operand = Operand(kind: kind, code: code, layout: -1)

proc nativeType(kind: Shape; layout: int): string =
  case kind
  of tyInt: "(i 64)"
  of tyFloat: "(f 64)"
  of tyString: "(ptr (c 8))"
  of tyClosure: "Env." & $layout
  else: "."

proc reject(g: var Generator; n: SynNode; why: string) {.raises, noreturn.} =
  g.reason = "line " & $n.line & ": " & why
  raise Failure

proc escape(s: string; cLiteral: bool): string =
  ## A string literal for Leng, or for C code in an (emit).
  const digits = "0123456789ABCDEF"
  result = "\""
  for c in s:
    if cLiteral or c < ' ' or c in {'"', '\\', '(', ')'} or ord(c) > 126:
      result.add '\\'
      if cLiteral: result.add 'x'
      result.add digits[ord(c) shr 4]
      result.add digits[ord(c) and 15]
    else: result.add c
  result.add '"'

proc node(t: Tree; id: int32): SynNode = t.nodes[int(id)]
proc local(id: int32): string = "v." & $id
proc fn(id: int): string = "fn." & $id
proc line(g: var Generator; s: string) = g.code.add "  " & s & "\n"
proc stop(g: Generator; n: SynNode; why: string): string =
  ## Code that ends the program with a message.
  "(call failed.0 " & escape(g.chunk & ":" & $n.line & ": " & why, false) & ")"

proc declare(g: var Generator; name, rhs: string) =
  line(g, "(var :" & name & " . (i 64) " & rhs & ")")

# Only facts about immutable locals are safe across branches and back edges.
proc bounds(g: Generator; t: Tree; id: int32; depth = 0): Bounds =
  let n = node(t, id)
  result = Bounds(known: false, lo: 0, hi: 0)
  if depth > 200: return
  if n.kind == nNumber:
    let v = t.literals[int(n.a)]
    if v.kind == kInt: result = Bounds(known: true, lo: v.i, hi: v.i)
  elif n.kind == nLocal:
    result = g.bounds[int(n.a)]
  elif n.kind == nUnary and n.op == oLen:
    let tab = node(t, n.a)
    if tab.kind == nLocal and g.tables[int(tab.a)].mode in {tmFixed, tmDense}:
      let count = int64(g.tables[int(tab.a)].length)
      result = Bounds(known: true, lo: count, hi: count)
  elif n.kind == nBinary and n.op == oMul:
    let a = bounds(g, t, n.a, depth + 1)
    let b = bounds(g, t, n.b, depth + 1)
    if a.known and b.known and a.lo >= 0 and b.lo >= 0 and
        (a.hi == 0 or b.hi <= high(int64) div a.hi):
      result = Bounds(known: true, lo: a.lo * b.lo, hi: a.hi * b.hi)

proc integerOp(g: var Generator; n: SynNode; id: int32; a, b: string): string {.raises.} =
  case n.op
  of oMod, oIdiv:
    # Leng truncates signed division. Lua rounds down. The processor cannot divide the lowest integer by -1.
    let rem = "rem." & $id
    let why = if n.op == oMod: "attempt to perform 'n%0'" else: "attempt to divide by zero"
    let plain = "(if (elif (neq " & b & " -1) (stmts (asgn "
    line(g, "(if (elif (eq " & b & " 0) (stmts " & stop(g, n, why) & ")))")
    declare(g, rem, "0")
    line(g, plain & rem & " (mod (i 64) " & a & " " & b & ")))))")
    result = "quot." & $id
    let fix = "(and (neq " & rem & " 0) (neq (lt " & rem & " 0) (lt " & b & " 0)))"
    if n.op == oMod:
      declare(g, result, rem)
      line(g, "(if (elif " & fix & " (stmts (asgn " & result & " (add (i 64) " & rem & " " & b & ")))))")
    else:
      declare(g, result, "(sub (i 64) 0 " & a & ")")
      line(g, plain & result & " (div (i 64) " & a & " " & b & ")))))")
      line(g, "(if (elif " & fix & " (stmts (asgn " & result & " (sub (i 64) " & result & " 1)))))")
  of oShl, oShr:
    # Negative counts reverse direction. Never shift a C value by 64.
    let fwd = if n.op == oShl: "shl" else: "shr"
    let rev = if n.op == oShl: "shr" else: "shl"
    result = "shift." & $id
    declare(g, result, "0")
    for j in 0 .. 1:
      let count = if j == 0: b else: "(sub (i 64) 0 " & b & ")"
      let op = if j == 0: fwd else: rev
      let value = "(conv (i 64) (" & op & " (u 64) (conv (u 64) " & a & ") (bitand (i 64) " & count & " 63)))"
      line(g, "(if (elif (lt (conv (u 64) " & count & ") (conv (u 64) 64)) (stmts (asgn " & result & " " & value & "))))")
  of oBnot: result = "(bitnot (i 64) " & b & ")"
  else:
    let op = case n.op
      of oAdd: "add"
      of oSub, oNeg: "sub"
      of oMul: "mul"
      of oBand: "bitand"
      of oBor: "bitor"
      of oBxor: "bitxor"
      else: reject(g, n, "unsupported integer operator " & $n.op)
    result = "(" & op & " (i 64) " & a & " " & b & ")"

proc expression(g: var Generator; t: Tree; id: int32; depth: int): Operand {.raises.}
proc statements(g: var Generator; t: Tree; first: int32; top: bool; pop = -1): bool {.raises.}
proc integer(g: var Generator; t: Tree; id: int32): string {.raises.}
proc flagSlot(g: var Generator; t: Tree; n: SynNode): string {.raises.}
proc endLabel(label: int32): string = "endloop." & $label

include lengcalls
include lengtables

proc operands(g: var Generator; t: Tree; n: SynNode; depth: int; a, b: var Operand) {.raises.} =
  # Like codegen.lateOperand, read a captured local on the left after
  # evaluating the right operand. Upvalues and compound expressions are
  # evaluated before the right side. Arguments still snapshot left to right.
  if n.kind == nUnary:
    a = scalar(tyInt, "0")
    b = expression(g, t, n.a, depth)
    return
  var left = node(t, n.a)
  while left.kind == nParen: left = node(t, left.a)
  let late = left.kind == nLocal and t.variables[int(left.a)].captured
  if not late: a = expression(g, t, n.a, depth)
  b = expression(g, t, n.b, depth)
  if late: a = expression(g, t, n.a, depth)


proc expression(g: var Generator; t: Tree; id: int32; depth: int): Operand {.raises.} =
  let n = node(t, id)
  if depth > 200: reject(g, n, "expression nesting limit")
  case n.kind
  of nNumber:
    let v = t.literals[int(n.a)]
    if v.kind == kFloat:
      let name = "real." & $id
      let bits = "bits." & $id
      let raw = cast[int64](v.f)
      declare(g, bits, (if raw == low(int64): "(sub (i 64) -9223372036854775807 1)" else: $raw))
      line(g, "(var :" & name & " . (f 64) .)")
      line(g, "(call copyBits.0 (addr " & name & ") (addr " & bits & ") 8)")
      result = scalar(tyFloat, name)
    else:
      result = scalar(tyInt, (if v.i == low(int64): "(sub (i 64) -9223372036854775807 1)" else: $v.i))
  of nString:
    let text = t.literals[int(n.a)].s.s
    for c in text:
      if c == '\0': reject(g, n, "embedded zero in string argument")
    result = scalar(tyString, escape(text, false))
  of nLocal, nUpval:
    let v = location(g, t, n)
    # A later argument or operand may call a function mutating this capture.
    if n.kind == nUpval or g.shared[int(n.a)]:
      let name = "read." & $id
      typed(g, name, v)
      result = scalar(v.kind, name)
    else: result = v
  of nParen: result = expression(g, t, n.a, depth + 1)
  of nIndex: result = tableSlot(g, t, n)
  of nBinary, nUnary:
    if n.kind == nUnary and n.op == oLen:
      let length = tableLength(g, t, n)
      let name = "size." & $id
      declare(g, name, length)
      return scalar(tyInt, name)
    var a = scalar(tyUnknown, "")
    var b = scalar(tyUnknown, "")
    operands(g, t, n, depth + 1, a, b)
    if a.kind notin {tyInt, tyFloat} or b.kind notin {tyInt, tyFloat}: reject(g, n, "expected numeric operands")
    if n.op == oNeg and b.kind == tyFloat: result = scalar(tyFloat, "(neg (f 64) " & b.code & ")")
    elif n.op == oDiv or a.kind == tyFloat or b.kind == tyFloat:
      let op = case n.op
        of oAdd: "add"
        of oSub: "sub"
        of oMul: "mul"
        of oDiv: "div"
        else: reject(g, n, "unsupported floating-point operator")
      result = scalar(tyFloat, "(" & op & " (f 64) (conv (f 64) " & a.code & ") (conv (f 64) " & b.code & "))")
    else: result = scalar(tyInt, integerOp(g, n, id, a.code, b.code))
  of nCall:
    if g.active < 0 and libraryCall(t, n, "remove"): result = popItem(g, t, id)
    else: result = invoke(g, t, id, depth, false)
  else: reject(g, n, "unsupported expression " & $n.kind)

proc integer(g: var Generator; t: Tree; id: int32): string {.raises.} =
  let v = expression(g, t, id, 0)
  if v.kind != tyInt: reject(g, node(t, id), "expected an integer here")
  result = v.code

proc flagSlot(g: var Generator; t: Tree; n: SynNode): string {.raises.} =
  # No aliases, holes and false entries are indistinguishable in truth tests.
  let tab = node(t, n.a)
  if tab.kind != nLocal or g.tables[int(tab.a)].mode notin {tmEmpty, tmFlags} or
      not g.tables[int(tab.a)].top or g.tables[int(tab.a)].indexed:
    reject(g, n, "expected a top-level flag table")
  g.tables[int(tab.a)].mode = tmFlags
  let index = bounds(g, t, n.b)
  if not index.known or index.lo < 1 or index.hi > high(int32):
    reject(g, n, "cannot prove a bounded positive table index")
  g.sizes[int(tab.a)] = max(g.sizes[int(tab.a)], index.hi)
  let key = integer(g, t, n.b)
  result = "(pat " & local(tab.a) & " (sub (i 64) " & key & " 1))"

proc condition(g: var Generator; t: Tree; id: int32): string {.raises.} =
  let n = node(t, id)
  if n.kind == nIndex: return "(neq " & flagSlot(g, t, n) & " 0)"
  if n.kind == nUnary and n.op == oNot: return "(not " & condition(g, t, n.a) & ")"
  if n.kind == nParen: return condition(g, t, n.a)
  if n.kind != nBinary or n.op notin {oLt, oLe, oEq, oNe, oGt, oGe}: reject(g, n, "expected numeric comparison or flag")
  var a = scalar(tyUnknown, "")
  var b = scalar(tyUnknown, "")
  operands(g, t, n, 0, a, b)
  if a.kind notin {tyInt, tyFloat} or b.kind != a.kind: reject(g, n, "expected matching numeric types")
  let op = if n.op in {oLt, oGt}: "lt" elif n.op in {oLe, oGe}: "le" elif n.op == oEq: "eq" else: "neq"
  let args = if n.op in {oGt, oGe}: b.code & " " & a.code else: a.code & " " & b.code
  result = "(" & op & " " & args & ")"

proc localStat(g: var Generator; t: Tree; n: SynNode; top: bool) {.raises.} =
  var arg = n.b
  for j in 0 ..< int(n.c):
    let v = n.a + int32(j)
    if arg == 0 or t.variables[int(v)].attrib == atClose: reject(g, n, "expected an initialized ordinary local")
    let rhs = node(t, arg)
    if rhs.kind == nTable:
      constructor(g, t, v, rhs, top, n.next)
    else:
      if not g.assigned[int(v)]: g.bounds[int(v)] = bounds(g, t, arg)
      let value = expression(g, t, arg, 0)
      g.kinds[int(v)] = value.kind
      if value.kind == tyClosure:
        if value.layout < 0 or t.variables[int(v)].captured:
          reject(g, n, "closure must have a single local owner")
        g.layouts[int(v)] = value.layout
      if top and t.variables[int(v)].captured:
        g.shared[int(v)] = true
        g.globals.add " (gvar :" & local(v) & " . " & nativeType(value.kind, -1) & " .)\n"
        line(g, "(asgn " & local(v) & " " & value.code & ")")
      else: typed(g, local(v), value)
    arg = rhs.next
  if arg != 0: reject(g, n, "too many initializers")

proc assignment(g: var Generator; t: Tree; n: SynNode) {.raises.} =
  let firstTarget = node(t, n.a)
  if firstTarget.kind == nIndex:
    writeTable(g, t, firstTarget, n.b)
  else:
    # Evaluate every RHS before modifying any target, including swaps.
    var arg = n.b
    var item = n.a
    var targets: seq[int32] = @[]
    while item != 0:
      let target = node(t, item)
      targets.add item
      if arg == 0: reject(g, n, "too few assignment values")
      let slot = location(g, t, target)
      let value = expression(g, t, arg, 0)
      if slot.kind != value.kind: reject(g, n, "assignment changes type")
      typed(g, "rhs." & $item, value)
      arg = node(t, arg).next
      item = target.next
    if arg != 0: reject(g, n, "too many assignment values")
    # As in the interpreter the last target is stored first.
    while targets.len > 0:
      item = targets.pop()
      line(g, "(asgn " & location(g, t, node(t, item)).code & " rhs." & $item & ")")

proc returnStat(g: var Generator; t: Tree; n: SynNode) {.raises.} =
  if g.active < 0: reject(g, n, "use print at top level")
  if n.a == 0:
    setReturn(g, n, tyVoid)
    line(g, "(ret .)")
  else:
    let returned = node(t, n.a)
    if returned.next != 0: reject(g, n, "multiple return values")
    if returned.kind == nFunction:
      makeClosure(g, t, returned)
    else:
      let value = if returned.kind == nCall: invoke(g, t, n.a, 0, false, true)
                  else: expression(g, t, n.a, 0)
      if value.kind == tyClosure: reject(g, n, "forwarding a closure")
      if value.kind != tyVoid:  # a direct tail call already emitted its jump
        setReturn(g, n, value.kind)
        line(g, "(ret " & value.code & ")")

proc loop(g: var Generator; t: Tree; n: SynNode; id: int32) {.raises.} =
  let again = "again." & $id
  let done = endLabel(n.c)
  line(g, "(lab :" & again & ")")
  if n.kind == nWhile:
    let test = condition(g, t, n.a)
    line(g, "(if (elif (not " & test & ") (stmts (jmp " & done & "))))")
    discard statements(g, t, n.b, false, guardedVector(g, t, n.a))
  else:
    discard statements(g, t, n.a, false)
    let test = condition(g, t, n.b)
    line(g, "(if (elif " & test & " (stmts (jmp " & done & "))))")
  line(g, "(jmp " & again & ")")
  line(g, "(lab :" & done & ")")

proc forNum(g: var Generator; t: Tree; n: SynNode; id: int32) {.raises.} =
  let limit = node(t, n.b).next
  let incId = node(t, limit).next
  let counter = local(n.a)
  let bound = local(n.a + 1)
  let step = local(n.a + 2)
  let start = integer(g, t, n.b)
  declare(g, counter, start)
  let stop = integer(g, t, limit)
  declare(g, bound, stop)
  let delta = if incId == 0: "1" else: integer(g, t, incId)
  declare(g, step, delta)
  let lowBound = bounds(g, t, n.b)
  let highBound = bounds(g, t, limit)
  if lowBound.known and highBound.known and not g.assigned[int(n.a) + 3]:
    let stride = bounds(g, t, incId)
    if incId == 0 or (stride.known and stride.lo > 0):
      # If the start exceeds the limit, the body cannot execute.
      if lowBound.lo <= highBound.hi:
        g.bounds[int(n.a) + 3] = Bounds(known: true, lo: lowBound.lo, hi: highBound.hi)
    else:
      g.bounds[int(n.a) + 3] = Bounds(known: true, lo: min(lowBound.lo, highBound.lo), hi: max(lowBound.hi, highBound.hi))
  let done = endLabel(n.d)
  line(g, "(if (elif (eq " & step & " 0) (stmts " & stop(g, n, "'for' step is zero") & ")))")
  line(g, "(while (or (and (lt 0 " & step & ") (le " & counter & " " & bound & "))" &
    " (and (lt " & step & " 0) (le " & bound & " " & counter & "))) (stmts")
  g.kinds[int(n.a) + 3] = tyInt
  declare(g, local(n.a + 3), counter)
  # A direct 1..#v traversal proves reads of v[i] safe while v is stable.
  let vector = traversal(g, t, n, limit, incId)
  let wasIterating = vector >= 0 and g.tables[vector].iterating
  if vector >= 0:
    g.vectorOwner[int(n.a) + 3] = vector + 1
    g.tables[vector].iterating = true
  discard statements(g, t, n.c, false)
  if vector >= 0:
    g.tables[vector].iterating = wasIterating
    g.vectorOwner[int(n.a) + 3] = 0
  # Stop on signed wraparound, even with a non-unit step.
  let next = "advance." & $id
  declare(g, next, "(add (i 64) " & counter & " " & step & ")")
  line(g, "(if (elif (neq (lt " & next & " " & counter & ") (lt " & step & " 0)) (stmts (jmp " & done & "))))")
  line(g, "(asgn " & counter & " " & next & ") ))")
  line(g, "(lab :" & done & ")")

proc printCall(g: var Generator; t: Tree; n, call: SynNode) {.raises.} =
  var arg = call.b
  var fmt = ""
  var args = ""
  while arg != 0:
    if arg != call.b: fmt.add '\t'
    let item = node(t, arg)
    if item.kind == nString:
      let text = t.literals[int(item.a)].s.s
      for c in text:
        if c == '\0':
          fmt.add "%c"
          args.add " (conv (i 32) 0)"
        else:
          if c == '%': fmt.add '%'
          fmt.add c
    else:
      let itemValue = expression(g, t, arg, 0)
      case itemValue.kind
      of tyFloat:
        let value = itemValue.code
        let buf = "buf." & $arg
        let text = "(addr (at " & buf & " 0))"
        line(g, "(var :" & buf & " . Buffer.0 .)")
        line(g, "(var :len." & $arg & " . (i 32) (call format.0 " & text & " 64 \"%.14g\" " & value & "))")
        line(g, "(if (elif (eq (conv (u 64) len." & $arg & ") (call span.0 " & text &
          " \"-0123456789\")) (stmts (call suffix.0 " & text & " \".0\"))))")
        fmt.add "%s"
        args.add " " & text
      of tyInt:
        fmt.add "%lld"
        args.add " " & itemValue.code
      of tyString:
        fmt.add "%s"
        args.add " " & itemValue.code
      else: reject(g, n, "cannot print a closure")
    arg = node(t, arg).next
  line(g, "(call printInt.0 " & escape(fmt & "\n", false) & args & ")")

proc callStat(g: var Generator; t: Tree; n: SynNode) {.raises.} =
  let call = node(t, n.a)
  let target = node(t, call.a)
  if call.kind != nCall: reject(g, n, "unsupported method call")
  if g.active < 0 and libraryCall(t, call, "insert"):
    let tab = tableId(g, t, call.b)
    let arg = node(t, call.b).next
    if arg == 0 or node(t, arg).next != 0: reject(g, n, "expected table.insert(array, value)")
    pushItem(g, t, call, tab, arg)
    return
  if target.kind in {nLocal, nUpval}:
    discard invoke(g, t, n.a, 0, true)
    return
  if g.active >= 0 or target.kind != nIndex: reject(g, n, "expected print(...)")
  let env = node(t, target.a)
  let key = node(t, target.b)
  if env.kind != nUpval or env.a != 0 or key.kind != nString or t.literals[int(key.a)].s.s != "print":
    reject(g, n, "only the standard print function is supported")
  printCall(g, t, n, call)

proc statements(g: var Generator; t: Tree; first: int32; top: bool; pop = -1): bool {.raises.} =
  ## True if the block ends with an unconditional return.
  let outerPop = g.popTab
  g.popTab = pop
  result = false
  var id = first
  while id != 0:
    let n = node(t, id)
    if id != first or n.kind notin {nLocalStat, nAssign, nCallStat}: g.popTab = -1
    case n.kind
    of nLocalStat: localStat(g, t, n, top)
    of nAssign: assignment(g, t, n)
    of nLocalFunction:
      if not top: reject(g, n, "only top-level named functions are supported")
      let index = int(node(t, n.b).a)
      if t.functions[index].isVararg: reject(g, n, "variadic functions are not supported")
      g.funcs[int(n.a)] = index
    of nReturn:
      returnStat(g, t, n)
      result = true
    of nIf:
      let test = condition(g, t, n.a)
      line(g, "(if (elif " & test & " (stmts")
      let yes = statements(g, t, n.b, false)
      line(g, "))")
      if n.c != 0:
        line(g, "(else (stmts")
        let no = statements(g, t, n.c, false)
        line(g, "))")
        result = yes and no
      line(g, ")")
    of nDo:
      result = statements(g, t, n.a, false)
    of nGoto:
      if n.b != 1: reject(g, n, "only break is supported")
      line(g, "(jmp " & endLabel(n.a) & ")")
    of nWhile, nRepeat: loop(g, t, n, id)
    of nForIn: iterate(g, t, n, id)
    of nForNum: forNum(g, t, n, id)
    of nCallStat: callStat(g, t, n)
    else: reject(g, n, "unsupported statement " & $n.kind)
    id = n.next
  g.popTab = outerPop

include lengdynamic
proc staticLeng(source, name: string; error: var string): string =
  ## Return no partial output if any statement requires the Lua runtime.
  var g = Generator(code: "", defs: "", globals: "", reason: "", chunk: chunkId("@" & name), active: -1, callDepth: 0,
    instances: @[], funcs: @[], layouts: @[], assigned: @[], tables: @[], shared: @[], typeCount: 0, popTab: -1, vectorOwner: @[],
    kinds: @[], bounds: @[], sizes: @[])
  result = ""
  try:
    let t = parse(source, "@" & name, error)
    discard functionLines(source, "@" & name, error)       # refuses what needs too many registers
    let count = t.variables.len
    g.funcs = newSeq[int](count)
    g.assigned = newSeq[bool](count)
    g.tables = newSeq[TableInfo](count)
    g.vectorOwner = newSeq[int](count)
    g.shared = newSeq[bool](count)
    g.layouts = newSeq[int](count)
    g.kinds = newSeq[Shape](count)
    g.bounds = newSeq[Bounds](count)
    g.sizes = newSeq[int64](count)
    for i in 1 ..< t.nodes.len:
      let n = t.nodes[i]
      if n.kind == nAssign:
        var target = n.a
        while target != 0:
          let v = node(t, target)
          if v.kind == nLocal: g.assigned[int(v.a)] = true
          elif v.kind == nIndex and not appends(t, v) and node(t, n.b).kind notin {nTrue, nFalse}:
            let tab = node(t, v.a)
            if tab.kind == nLocal:
              let slot = int(tab.a)
              let stride = keyStride(t, v.b)
              if not g.tables[slot].indexed: g.tables[slot].stride = stride
              elif g.tables[slot].stride != stride: g.tables[slot].stride = 1
              g.tables[slot].indexed = true
          target = v.next
    # A nested function can write a captured local through its upvalue.
    # Do not use that local as a bound for an unchecked array access.
    for i in 0 ..< count:
      if t.variables[i].captured: g.assigned[i] = true
    discard statements(g, t, t.functions[0].body, true)
    var init = ""
    var cleanup = ""
    for i in 0 ..< count: storage(g, i, init, cleanup)
    var guard = ""
    if g.recursive:
      init = "  (call guardStack.0 program.0 " & escape(g.chunk, false) & ")\n" & init
      guard = " (emit " & escape(StackGuard, false) & ")\n" &
        " (proc :guardStack.0 (params (param :name.0 . (ptr (c 8))) (param :chunk.0 . (ptr (c 8)))) (i 32) (pragmas (importc \"guardStack\") (nodecl)) .)\n"
    result = "(.nif27)\n(stmts\n" & guard & """ (type :Buffer.0 . (array (c 8) 64))
 (proc :printInt.0 (params (param :fmt.0 . (ptr (c 8))) (param :va.0 . (varargs))) (i 32)
  (pragmas (importc "printf") (header "<stdio.h>")) .)
 (proc :copyBits.0 (params (param :dst.0 . (ptr (f 64))) (param :src.0 . (ptr (i 64))) (param :len.0 . (u 64)))
  (ptr (f 64)) (pragmas (importc "memcpy") (header "<string.h>")) .)
 (proc :format.0 (params (param :buf.0 . (ptr (c 8))) (param :size.0 . (u 64)) (param :fmt.0 . (ptr (c 8)))
  (param :va.0 . (varargs))) (i 32) (pragmas (importc "snprintf") (header "<stdio.h>")) .)
 (proc :span.0 (params (param :buf.0 . (ptr (c 8))) (param :chars.0 . (ptr (c 8))))
  (u 64) (pragmas (importc "strspn") (header "<string.h>")) .)
 (proc :suffix.0 (params (param :buf.0 . (ptr (c 8))) (param :dot.0 . (ptr (c 8))))
  (ptr (c 8)) (pragmas (importc "strcat") (header "<string.h>")) .)
 (proc :stop.0 (params (param :status.0 . (i 32))) . (pragmas (importc "exit") (header "<stdlib.h>")) .)
 (proc :flush.0 (params (param :file.0 . (ptr (c 8)))) (i 32) (pragmas (importc "fflush") (header "<stdio.h>")) .)
 (proc :message.0 (params (param :fd.0 . (i 32)) (param :fmt.0 . (ptr (c 8))) (param :va.0 . (varargs))) (i 32)
  (pragmas (importc "dprintf") (header "<stdio.h>")) .)
 (gvar :program.0 . (ptr (c 8)) .)
 (proc :failed.0 (params (param :why.0 . (ptr (c 8)))) . . (stmts
  (call flush.0 (nil))
  (call message.0 (conv (i 32) 2) "%s: %s\0A" program.0 why.0)
  (call stop.0 (conv (i 32) 1))))
 (proc :alloc.0 (params (param :len.0 . (u 64)) (param :size.0 . (u 64))) (aptr (u 8))
  (pragmas (importc "calloc") (header "<stdlib.h>")) .)
 (proc :grow.0 (params (param :p.0 . (aptr (u 8))) (param :size.0 . (u 64))) (aptr (u 8))
  (pragmas (importc "realloc") (header "<stdlib.h>")) .)
 (proc :clear.0 (params (param :p.0 . (aptr (u 8))) (param :v.0 . (i 32)) (param :len.0 . (u 64))) (aptr (u 8))
  (pragmas (importc "memset") (header "<string.h>")) .)
 (proc :release.0 (params (param :data.0 . (aptr (u 8)))) . (pragmas (importc "free") (header "<stdlib.h>")) .)
""" & g.globals & g.defs & " (proc :main.0 (params (param :count.0 . (i 32)) (param :args.0 . (aptr (ptr (c 8)))))" &
      " (i 32) (pragmas (exportc \"main\")) (stmts\n  (asgn program.0 (pat args.0 0))\n" & init & g.code & cleanup & "  (ret (conv (i 32) 0)))))\n"
  except:
    if g.reason.len > 0: error = g.reason

proc toLeng*(source, name: string; error: var string; staticOnly: bool; dirs: seq[string]; compiler = ""): string =
  result = staticLeng(source,name,error)
  if result.len == 0 and not staticOnly:
    result = dynamicLeng(source,name,error,dirs,compiler)
