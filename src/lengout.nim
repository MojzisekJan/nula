# A statically checked subset of Lua 5.4 lowered to Leng. String bytes are escaped.
{.feature: "lenientnils".}
{.feature: "assumeSync".}
import syntax, parser, value

type Bounds = object
  known: bool
  lo, hi: int64

type Generator = object
  code, defs, reason: string
  inside: int
  funcs: seq[int]
  assigned, flags, floats: seq[bool]
  bounds: seq[Bounds]
  sizes: seq[int64]

proc reject(g: var Generator; n: SynNode; why: string) {.raises, noreturn.} =
  g.reason = "line " & $n.line & ": " & why
  raise Failure

proc node(t: Tree; id: int32): SynNode = t.nodes[int(id)]
proc local(id: int32): string = "v." & $id
proc fn(id: int): string = "fn." & $id
proc line(g: var Generator; s: string) = g.code.add "  " & s & "\n"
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
  elif n.kind == nBinary and n.op == oMul:
    let a = bounds(g, t, n.a, depth + 1)
    let b = bounds(g, t, n.b, depth + 1)
    if a.known and b.known and a.lo >= 0 and b.lo >= 0 and
        (a.hi == 0 or b.hi <= high(int64) div a.hi):
      result = Bounds(known: true, lo: a.lo * b.lo, hi: a.hi * b.hi)

proc integerOp(g: var Generator; n: SynNode; id: int32; a, b: string): string {.raises.} =
  case n.op
  of oMod, oIdiv:
    # Leng truncates signed division. Lua rounds down.
    let rem = "rem." & $id
    line(g, "(if (elif (eq " & b & " 0) (stmts (call stop.0 (conv (i 32) 1)))))")
    declare(g, rem, "(mod (i 64) " & a & " " & b & ")")
    result = "quot." & $id
    let fix = "(and (neq " & rem & " 0) (neq (lt " & rem & " 0) (lt " & b & " 0)))"
    if n.op == oMod:
      declare(g, result, rem)
      line(g, "(if (elif " & fix & " (stmts (asgn " & result & " (add (i 64) " & rem & " " & b & ")))))")
    else:
      declare(g, result, "(div (i 64) " & a & " " & b & ")")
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

proc floating(g: Generator; t: Tree; id: int32; depth = 0): bool =
  if depth > 200: return false
  let n = node(t, id)
  case n.kind
  of nNumber: result = t.literals[int(n.a)].kind == kFloat
  of nLocal: result = g.floats[int(n.a)]
  of nParen, nUnary: result = floating(g, t, n.a, depth + 1)
  of nBinary: result = n.op == oDiv or floating(g, t, n.a, depth + 1) or floating(g, t, n.b, depth + 1)
  else: result = false

proc declareNumber(g: var Generator; name, rhs: string; real: bool) =
  if real: line(g, "(var :" & name & " . (f 64) " & rhs & ")")
  else: declare(g, name, rhs)

proc expression(g: var Generator; t: Tree; id: int32; depth: int; allowFloat = false): string {.raises.} =
  let n = node(t, id)
  if depth > 200: reject(g, n, "expression nesting limit")
  let real = floating(g, t, id)
  if real and not allowFloat: reject(g, n, "expected an integer here")
  case n.kind
  of nNumber:
    let v = t.literals[int(n.a)]
    if real:
      # Preserve the exact double, including subnormals and negative zero.
      result = "real." & $id
      let bits = "bits." & $id
      let raw = cast[int64](v.f)
      declare(g, bits, (if raw == low(int64): "(sub (i 64) -9223372036854775807 1)" else: $raw))
      line(g, "(var :" & result & " . (f 64) .)")
      line(g, "(call copyBits.0 (addr " & result & ") (addr " & bits & ") 8)")
      return
    if v.i == low(int64): return "(sub (i 64) -9223372036854775807 1)"
    result = $v.i
  of nLocal:
    if g.flags[int(n.a)]: reject(g, n, "a table cannot be used as an integer")
    if g.funcs[int(n.a)] != 0: reject(g, n, "a function is not an integer")
    result = local(n.a)
  of nParen: result = expression(g, t, n.a, depth + 1, real)
  of nBinary, nUnary:
    let a = if n.kind == nUnary: "0" else: expression(g, t, n.a, depth + 1, real)
    let b = expression(g, t, (if n.kind == nUnary: n.a else: n.b), depth + 1, real)
    if real:
      let op = case n.op
        of oAdd: "add"
        of oSub: "sub"
        of oMul, oNeg: "mul"
        of oDiv: "div"
        else: reject(g, n, "unsupported floating-point operator")
      let left = if n.op == oNeg: "-1" else: a
      result = "(" & op & " (f 64) (conv (f 64) " & left & ") (conv (f 64) " & b & "))"
    else: result = integerOp(g, n, id, a, b)
  of nCall:
    let target = node(t, n.a)
    var f = 0
    if target.kind == nLocal: f = g.funcs[int(target.a)]
    elif target.kind == nUpval and g.inside != 0:
      let u = t.functions[g.inside].upvalues[int(target.a)]
      if u.fromLocal: f = g.funcs[int(u.source)]
    if f == 0: reject(g, n, "expected a direct call to a known local function")
    var args = ""
    var arg = n.b
    var count = 0
    while arg != 0:
      args.add " " & expression(g, t, arg, depth + 1)
      arg = node(t, arg).next
      inc count
    if count != t.functions[f].numParams: reject(g, n, "wrong argument count")
    # Keep the first call live across subsequent calls, even in a nested expression.
    result = "tmp." & $id
    declare(g, result, "(call " & fn(f) & args & ")")
  else: reject(g, n, "unsupported expression or captured value")

proc single(g: var Generator; t: Tree; n: SynNode; id: int32): string {.raises.} =
  if id == 0 or node(t, id).next != 0: reject(g, n, "expected exactly one integer expression")
  result = expression(g, t, id, 0)

proc flagSlot(g: var Generator; t: Tree; n: SynNode): string {.raises.} =
  # No aliases, holes and false entries are indistinguishable in truth tests.
  let tab = node(t, n.a)
  if tab.kind != nLocal or not g.flags[int(tab.a)]: reject(g, n, "expected a local flag table")
  let index = bounds(g, t, n.b)
  if not index.known or index.lo < 1 or index.hi > high(int32):
    reject(g, n, "cannot prove a bounded positive table index")
  g.sizes[int(tab.a)] = max(g.sizes[int(tab.a)], index.hi)
  let key = expression(g, t, n.b, 0)
  result = "(pat " & local(tab.a) & " (sub (i 64) " & key & " 1))"

proc condition(g: var Generator; t: Tree; id: int32): string {.raises.} =
  let n = node(t, id)
  if n.kind == nIndex: return "(neq " & flagSlot(g, t, n) & " 0)"
  if n.kind == nUnary and n.op == oNot: return "(not " & condition(g, t, n.a) & ")"
  if n.kind == nParen: return condition(g, t, n.a)
  if n.kind != nBinary or n.op notin {oLt, oLe, oEq, oNe, oGt, oGe}: reject(g, n, "expected integer comparison or flag")
  let a = expression(g, t, n.a, 0)
  let b = expression(g, t, n.b, 0)
  let op = if n.op in {oLt, oGt}: "lt" elif n.op in {oLe, oGe}: "le" elif n.op == oEq: "eq" else: "neq"
  let args = if n.op in {oGt, oGe}: b & " " & a else: a & " " & b
  result = "(" & op & " " & args & ")"

proc endLabel(label: int32): string = "endloop." & $label

proc statements(g: var Generator; t: Tree; first: int32; top: bool): bool {.raises.} =
  ## True if the block ends with an unconditional return.
  result = false
  var id = first
  while id != 0:
    let n = node(t, id)
    case n.kind
    of nLocalStat:
      var arg = n.b
      for j in 0 ..< int(n.c):
        let v = n.a + int32(j)
        if arg == 0 or t.variables[int(v)].attrib == atClose: reject(g, n, "expected an initialized ordinary local")
        let rhs = node(t, arg)
        if rhs.kind == nTable:
          if not top or rhs.a != 0: reject(g, rhs, "only top-level empty flag tables are supported")
          g.flags[int(v)] = true
        else:
          if not g.assigned[int(v)]: g.bounds[int(v)] = bounds(g, t, arg)
          let real = floating(g, t, arg)
          g.floats[int(v)] = real
          let value = expression(g, t, arg, 0, real)
          declareNumber(g, local(v), value, real)
        arg = rhs.next
      if arg != 0: reject(g, n, "too many initializers")
    of nAssign:
      let firstTarget = node(t, n.a)
      if firstTarget.kind == nIndex:
        let rhs = node(t, n.b)
        if firstTarget.next != 0 or rhs.next != 0 or rhs.kind notin {nTrue, nFalse}:
          reject(g, n, "flag tables only accept true or false")
        let slot = flagSlot(g, t, firstTarget)
        line(g, "(asgn " & slot & (if rhs.kind == nTrue: " 1)" else: " 0)"))
      else:
        # Evaluate every RHS before modifying any target, including swaps.
        var arg = n.b
        var item = n.a
        while item != 0:
          let target = node(t, item)
          if target.kind != nLocal or g.funcs[int(target.a)] != 0 or g.flags[int(target.a)] or arg == 0:
            reject(g, n, "expected assignments to local numbers")
          let real = floating(g, t, arg)
          if g.floats[int(target.a)] != real: reject(g, n, "assignment changes numeric type")
          let value = expression(g, t, arg, 0, real)
          declareNumber(g, "rhs." & $item, value, real)
          arg = node(t, arg).next
          item = target.next
        if arg != 0: reject(g, n, "too many assignment values")
        item = n.a
        while item != 0:
          let target = node(t, item)
          line(g, "(asgn " & local(target.a) & " rhs." & $item & ")")
          item = target.next
    of nLocalFunction:
      if not top: reject(g, n, "only top-level local functions are supported")
      let index = int(node(t, n.b).a)
      let f = t.functions[index]
      if f.isVararg: reject(g, n, "variadic functions are not supported")
      g.funcs[int(n.a)] = index
      var params = ""
      for j in 0 ..< f.numParams:
        params.add " (param :" & local(int32(f.firstParam + j)) & " . (i 64))"
      let saved = move g.code
      g.code = ""
      g.inside = index
      if not statements(g, t, f.body, false): reject(g, n, "function must end with an integer return")
      g.defs.add " (proc :" & fn(index) & " (params" & params & ") (i 64) . (stmts\n" & g.code & " ))\n"
      g.inside = 0
      g.code = saved
    of nReturn:
      if g.inside == 0: reject(g, n, "use print at top level")
      let value = single(g, t, n, n.a)
      line(g, "(ret " & value & ")")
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
    of nWhile, nRepeat:
      let again = "again." & $id
      let done = endLabel(n.c)
      line(g, "(lab :" & again & ")")
      if n.kind == nWhile:
        let test = condition(g, t, n.a)
        line(g, "(if (elif (not " & test & ") (stmts (jmp " & done & "))))")
        discard statements(g, t, n.b, false)
      else:
        discard statements(g, t, n.a, false)
        let test = condition(g, t, n.b)
        line(g, "(if (elif " & test & " (stmts (jmp " & done & "))))")
      line(g, "(jmp " & again & ")")
      line(g, "(lab :" & done & ")")
    of nForNum:
      let limit = node(t, n.b).next
      let incId = node(t, limit).next
      let counter = local(n.a)
      let bound = local(n.a + 1)
      let step = local(n.a + 2)
      let start = expression(g, t, n.b, 0)
      declare(g, counter, start)
      let stop = expression(g, t, limit, 0)
      declare(g, bound, stop)
      let delta = if incId == 0: "1" else: expression(g, t, incId, 0)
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
      line(g, "(if (elif (eq " & step & " 0) (stmts (call stop.0 (conv (i 32) 1)))))")
      line(g, "(while (or (and (lt 0 " & step & ") (le " & counter & " " & bound & "))" &
        " (and (lt " & step & " 0) (le " & bound & " " & counter & "))) (stmts")
      declare(g, local(n.a + 3), counter)
      discard statements(g, t, n.c, false)
      # Stop on signed wraparound, even with a non-unit step.
      let next = "advance." & $id
      declare(g, next, "(add (i 64) " & counter & " " & step & ")")
      line(g, "(if (elif (neq (lt " & next & " " & counter & ") (lt " & step & " 0)) (stmts (jmp " & done & "))))")
      line(g, "(asgn " & counter & " " & next & ") ))")
      line(g, "(lab :" & done & ")")
    of nCallStat:
      let call = node(t, n.a)
      let target = node(t, call.a)
      if g.inside != 0 or call.kind != nCall or target.kind != nIndex: reject(g, n, "expected print(...)")
      let env = node(t, target.a)
      let key = node(t, target.b)
      if env.kind != nUpval or env.a != 0 or key.kind != nString or t.literals[int(key.a)].s.s != "print":
        reject(g, n, "only the standard print function is supported")
      var arg = call.b
      var fmt = ""
      var args = ""
      while arg != 0:
        if arg != call.b: fmt.add "\\09"
        let item = node(t, arg)
        if item.kind == nString:
          const hex = "0123456789ABCDEF"
          let text = t.literals[int(item.a)].s.s
          for c in text:
            if c == '\0':
              fmt.add "%c"
              args.add " (conv (i 32) 0)"
            else:
              if c == '%': fmt.add "%"
              fmt.add '\\'
              fmt.add hex[ord(c) shr 4]
              fmt.add hex[ord(c) and 15]
        elif floating(g, t, arg):
          let value = expression(g, t, arg, 0, true)
          let buf = "buf." & $arg
          let text = "(addr (at " & buf & " 0))"
          line(g, "(var :" & buf & " . Buffer.0 .)")
          line(g, "(var :len." & $arg & " . (i 32) (call format.0 " & text & " 64 \"%.14g\" " & value & "))")
          line(g, "(if (elif (eq (conv (u 64) len." & $arg & ") (call span.0 " & text &
            " \"-0123456789\")) (stmts (call suffix.0 " & text & " \".0\"))))")
          fmt.add "%s"
          args.add " " & text
        else:
          fmt.add "%lld"
          args.add " " & expression(g, t, arg, 0)
        arg = node(t, arg).next
      line(g, "(call printInt.0 \"" & fmt & "\\0A\"" & args & ")")
    else: reject(g, n, "unsupported statement " & $n.kind)
    id = n.next

proc toLeng*(source, name: string; error: var string): string =
  ## Return no partial output if any statement requires the Lua runtime.
  var g = Generator(code: "", defs: "", reason: "", inside: 0, funcs: @[],
    assigned: @[], flags: @[], floats: @[], bounds: @[], sizes: @[])
  result = ""
  try:
    let t = parse(source, "@" & name, error)
    let count = t.variables.len
    g.funcs = newSeq[int](count)
    g.assigned = newSeq[bool](count)
    g.flags = newSeq[bool](count)
    g.floats = newSeq[bool](count)
    g.bounds = newSeq[Bounds](count)
    g.sizes = newSeq[int64](count)
    for i in 1 ..< t.nodes.len:
      let n = t.nodes[i]
      if n.kind == nAssign:
        var target = n.a
        while target != 0:
          let v = node(t, target)
          if v.kind == nLocal: g.assigned[int(v.a)] = true
          target = v.next
    discard statements(g, t, t.functions[0].body, true)
    var init = ""
    var cleanup = ""
    for i in 0 ..< count:
      if g.sizes[i] > 0:
        let name = local(int32(i))
        init.add "  (var :" & name & " . (aptr (u 8)) (cast (aptr (u 8)) (call alloc.0 " & $g.sizes[i] & " 1)))\n"
        init.add "  (if (elif (eq " & name & " (nil)) (stmts (call stop.0 (conv (i 32) 1)))))\n"
        cleanup.add "  (call release.0 " & name & ")\n"
    result = """(.nif27)
(stmts
 (type :Buffer.0 . (array (c 8) 64))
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
 (proc :alloc.0 (params (param :len.0 . (u 64)) (param :size.0 . (u 64))) (aptr (u 8))
  (pragmas (importc "calloc") (header "<stdlib.h>")) .)
 (proc :release.0 (params (param :data.0 . (aptr (u 8)))) . (pragmas (importc "free") (header "<stdlib.h>")) .)
""" & g.defs & " (proc :main.0 (params) (i 32) (pragmas (exportc \"main\")) (stmts\n" &
      init & g.code & cleanup & "  (ret (conv (i 32) 0)))))\n"
  except:
    if g.reason.len > 0: error = g.reason
