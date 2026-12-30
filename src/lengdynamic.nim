import std/syncio
from std/tables import Table, initTable, getOrDefault, `[]=`
include lengmodules
const DebugLib = slurp("nativedebug.h")
const OsLib = slurp("nativeos.h")
const InfoLib = slurp("nativeinfo.h")
const PackedLib = slurp("nativepacked.h")
const DumpLib = slurp("nativedump.h")
const JitLib = slurp("nativejit.h")
const Modules = slurp("nativemodules.h")
const MathLib = slurp("nativemath.h")
const PackLib = slurp("nativepack.h")
const Core = slurp("nativecore.h")
const Memory = slurp("nativememory.h")
const Strings = slurp("nativestrings.h")
const Utf8 = slurp("nativeutf8.h")
const FilesLib = slurp("nativefiles.h")
const Patterns = slurp("nativepatterns.h")
const Coroutines = slurp("nativecoro.h")

# General native lowering. Lua functions have a uniform Leng signature:
# (closure, argument count, argument pointer) -> first result. Only the
# last expression of a list can contribute additional results.
type
  Dynamic = object
    code, init, reason: string
    dispatch, metadata, details: string
    tail: int32
    unit, offset, live, held: int
    locals, closers, offsets: seq[int]
    frameSize: int
    mutableEnv, tracing, saveBodies: bool
    direct, buffers: seq[bool]
    passed: seq[bool]    ## labels that are placed already, a jump there goes back
    interned: Table[string, int]
    fn, serial, used, peak, constants: int
  Arguments = object
    start, count: int
    spread: bool

proc unsupported(d: var Dynamic; n: SynNode; what: string) {.raises, noreturn.} =
  d.reason = "line " & $n.line & ": " & what
  raise Failure

proc isMain(d: Dynamic): bool = d.fn == 0 and d.unit == 0
proc emitLine(d: var Dynamic; s: string) = d.code.add "  " & s & "\n"
proc call(name: string; args = ""): string = "(call " & name & ".0 " & args & ")"
proc temp(d: var Dynamic; code: string): string =
  inc d.serial
  result = "tmp." & $d.serial
  emitLine(d, "(var :" & result & " . (i 64) " & code & ")")

proc slot(i: int): string = "(at slots.0 " & $i & ")"
proc addrAt(i: int): string = "(addr " & slot(i) & ")"
proc assign(d: var Dynamic; lhs, rhs: string) =
  emitLine(d, "(asgn " & lhs & " " & rhs & ")")

# Leng imports and the host/plugin function table share a single list.
type NativeApi = object
  fields, init, wrappers: string

proc decl(api: var NativeApi; name: string; arity: int; pointer = -1): string =
  var types = ""
  var params = ""
  var args = ""
  result = " (proc :" & name & ".0 (params"
  for i in 0 ..< arity:
    if i != 0:
      types.add ","
      params.add ","
      args.add ","
    let ctype = if i == pointer: "W*" else: "W"
    types.add ctype
    params.add ctype & " p" & $i
    args.add "p" & $i
    let ty = if i == pointer: "(ptr (i 64))" else: "(i 64)"
    result.add " (param :arg." & $i & " . " & ty & ")"
  result.add ") (i 64) (pragmas (importc \"" & name & "\") (nodecl)) .)\n"

  if name == "start" or name == "finish" or name == "makeFn" or name == "literal": return
  if arity == 0:
    types = "void"
    params = "void"
  api.fields.add "W (*" & name & ")(" & types & ");\n"
  api.init.add "." & name & "=" & name & ",\n"
  if name notin ["here", "atLine", "step"]:       # these get the number of the loaded unit
    api.wrappers.add "static inline W " & name & "(" & params & "){return api->" & name & "(" & args & ");}\n"

proc constant(d: var Dynamic; init: string): string =
  result = call("literal", $d.constants)
  d.init.add "constants[" & $d.constants & "]=" & init & ";\n"
  inc d.constants

proc strConst(d: var Dynamic; s: string): string =
  let known = d.interned.getOrDefault(s, -1)
  if known >= 0: return call("literal", $known)
  d.interned[s] = d.constants
  result = constant(d, "keyText(" & escape(s, true) & "," & $s.len & ")")

proc envRef(t: Tree; fn, idx: int): bool =
  var f = fn
  var i = idx
  while f > 0:
    let u = t.functions[f].upvalues[i]
    if u.fromLocal: return false
    i = int(u.source)
    f = t.functions[f].parent
  result = i == 0

# Parser variable IDs are unique across the entire source. Assign each
# function a dense set of local slots, followed by its argument scratch
# space. A nested function never contributes to its caller's frame size.
proc layoutLocals(d: var Dynamic; t: Tree; start, count, line, last: int) =
  for i in 0 ..< count:
    if d.tracing:
      let v = t.variables[start+i]
      d.details.add "{" & escape(v.name,true) & "," & $line & "," & $last & ","
      d.details.add (if v.captured: "1}," else: "0},")
    d.offsets[start+i] = d.frameSize
    inc d.frameSize

proc layoutBlock(d: var Dynamic; t: Tree; first: int32; last: int) =
  var id = first
  while id != 0:
    let n = node(t,id)
    let stop = if n.last > 0: int(n.last) else: last
    case n.kind
    of nLocalStat: layoutLocals(d,t,int(n.a),int(n.c),int(n.line),last)
    of nLocalFunction: layoutLocals(d,t,int(n.a),1,int(n.line),last)
    of nForIn, nForNum:
      layoutLocals(d,t,int(n.a),(if n.kind == nForIn: 4+int(n.e) else: 4),int(n.line),stop)
      layoutBlock(d,t,n.c,stop)
    of nIf:
      layoutBlock(d,t,n.b,stop)
      layoutBlock(d,t,n.c,stop)
    of nDo, nRepeat: layoutBlock(d,t,n.a,stop)
    of nLabel, nWhile: layoutBlock(d,t,n.b,stop)
    else: discard
    id = n.next

proc lineList(lines: seq[int32]): string =
  ## The different lines, separated by commas, with the line of the first instruction in front.
  result = ""
  var last = 0'i32
  var known = initTable[int32, bool]()
  for line in lines:
    if line != last and line > 0'i32 and not known.getOrDefault(line, false):
      known[line] = true
      result.add $line & ","
    last = line

proc localSlot(d: Dynamic; i: int): string = slot(d.offsets[i])

proc localValue(d: Dynamic; t: Tree; i: int): string =
  if t.variables[i].captured: call("getcell", localSlot(d,i))
  else: localSlot(d,i)

proc bindLocal(d: var Dynamic; t: Tree; i: int; x: string) {.raises.} =
  assign(d, localSlot(d,i), if t.variables[i].captured: call("cell", x) else: x)

proc unpacked(n: SynNode): bool = n.next == 0 and n.kind in {nCall, nMethod, nVararg}
proc testValue(x: string): string = "(neq " & call("truth", x) & " 0)"
proc expr(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.}
proc markTest(d: var Dynamic; t: Tree; id: int32)

proc condition(d: var Dynamic; t: Tree; id: int32): string {.raises.} =
  ## The test of an expression that decides about a jump. A `not` around it only turns the test.
  var at = id
  var isTurned = false
  while node(t,at).kind == nUnary and node(t,at).op == oNot:
    isTurned = not isTurned
    at = node(t,at).a
  result = testValue(expr(d,t,at,0))
  markTest(d,t,at)
  if isTurned: result = "(not " & result & ")"

proc reserve(d: var Dynamic; n: int): int =
  result = d.used
  d.used += n
  d.peak = max(d.peak, d.used + 1)

# Counts follow the operations represented in the native expression.
# An operand already in a register needs no move unless passed by value.
proc mark(d: var Dynamic; line: int32) =
  ## The next instruction of the original is on this line.
  if d.tracing and line > 0'i32: emitLine(d,call("atLine",$d.unit & " " & $line))

proc steps(d: var Dynamic; line = 0'i32) =
  ## One instruction. Without `line` it is on the same line as the one before.
  if d.tracing: emitLine(d,call("step",$d.unit & " " & $line))

proc copyStep(d: var Dynamic; n: SynNode) =
  if n.kind in {nLocal,nNil,nTrue,nFalse,nNumber,nString}: steps(d,n.at)

proc jumpBack(d: var Dynamic; jumps: bool) =
  ## The next instruction begins a round of a loop, also if it is on the same line. False takes that back.
  if d.tracing: emitLine(d,call("jumpBack",if jumps: "1" else: "0"))

proc markTest(d: var Dynamic; t: Tree; id: int32) =
  ## A comparison is a jump itself, for other values there is a test behind them.
  let n = node(t,id)
  case n.kind
  of nTrue, nNumber, nString: discard
  of nAnd, nOr: markTest(d,t,n.b)
  of nUnary:
    if n.op == oNot: markTest(d,t,n.a) else: mark(d,n.at)
  of nBinary:
    if n.op notin {oEq,oNe,oLt,oLe,oGt,oGe}: mark(d,n.at)
  else: mark(d,n.at)

proc args(d: var Dynamic; t: Tree; first: int32; depth: int; receiver = ""; folded = false): Arguments {.raises.} =
  var n = first
  var count = if receiver.len == 0: 0 else: 1
  while n != 0:
    inc count
    n = node(t, n).next
  let start = reserve(d, count)
  result = Arguments(start: start, count: 0, spread: false)
  if receiver.len > 0:
    assign(d, slot(start), receiver)
    inc result.count
  n = first
  while n != 0:
    d.held += result.count
    let x = expr(d, t, n, depth + 1)
    d.held -= result.count
    if not folded or node(t,n).next != 0: copyStep(d,node(t,n))
    if unpacked(node(t, n)):
      result.spread = true
    else:
      assign(d, slot(start + result.count), x)
      inc result.count
    n = node(t, n).next
  d.used = start

proc actuals(a: Arguments): string =
  $a.count & " " & addrAt(a.start) & (if a.spread: " 1" else: " 0")

proc item(a: Arguments; i: int): string =
  if i < a.count: slot(a.start + i)
  elif a.spread: call("resultAt", $(i-a.count))
  else: "0"

proc binaryName(op: Operator): string =
  case op
  of oAdd: "add"
  of oSub: "sub"
  of oMul: "mul"
  of oDiv: "divide"
  of oMod: "dynMod"
  of oIdiv: "dynIdiv"
  of oPow: "power"
  of oBand: "band"
  of oBor: "bor"
  of oBxor: "bxor"
  of oBnot: "bnot"
  of oShl: "shiftLeft"
  of oShr: "shiftRight"
  of oConcat: "concat"
  of oEq: "eq"
  of oNe: "ne"
  of oLt: "lt"
  of oLe: "le"
  of oGt: "gt"
  of oGe: "ge"
  of oNeg: "neg"
  of oNot: "lnot"
  of oLen: "length"
  else: ""

# A direct yield at a statement boundary needs only the live locals and
# the next label. Calls through aliases or nested functions may suspend
# in a deeper frame. Leave those on the native-context path.
proc coroutineOp(t: Tree; fn: int; n: SynNode; op: string): bool =
  if n.kind != nCall: return false
  let field = node(t,n.a)
  if field.kind != nIndex or not literalKey(t,field.b,op): return false
  let base = node(t,field.a)
  if base.kind != nIndex or not literalKey(t,base.b,"coroutine"): return false
  let owner = node(t,base.a)
  result = owner.kind == nUpval and envRef(t,fn,int(owner.a))

proc resumable(t: Tree; fn: int; first: int32; allowYield: bool; depth: int): bool =
  if depth > 100: return false
  var id = first
  while id != 0:
    let n = node(t,id)
    case n.kind
    of nLocal, nUpval, nNumber, nString, nNil, nTrue, nFalse, nGoto: discard
    of nLocalStat:
      if not resumable(t,fn,n.b,true,depth+1): return false
    of nCallStat:
      if not resumable(t,fn,n.a,true,depth+1): return false
    of nCall:
      if not allowYield or id != first or n.next != 0 or not coroutineOp(t,fn,n,"yield"): return false
      if not resumable(t,fn,n.b,false,depth+1): return false
    of nForNum:
      if not resumable(t,fn,n.b,false,depth+1) or not resumable(t,fn,n.c,false,depth+1): return false
    of nAssign, nWhile, nRepeat, nBinary, nAnd, nOr, nIf:
      if not resumable(t,fn,n.a,false,depth+1) or not resumable(t,fn,n.b,false,depth+1): return false
      if n.kind == nIf and not resumable(t,fn,n.c,false,depth+1): return false
    of nReturn, nUnary, nParen, nDo:
      if not resumable(t,fn,n.a,false,depth+1): return false
    else: return false
    id = n.next
  result = true

proc suspend(d: var Dynamic; t: Tree; id: int32) {.raises.} =
  let n = node(t,id)
  let label = "resume." & $id
  let fn = expr(d,t,n.a,0)
  inc d.held
  let a = args(d,t,n.b,0)
  dec d.held
  # The program can replace coroutine.yield, or call the function without a coroutine of its own.
  emitLine(d,"(if (elif (neq " & call("pauses","self.0 " & fn) & " 0) (stmts")
  emitLine(d,call("give",actuals(a)))
  emitLine(d,"(ret " & call("pauseAt",$id & " " & $d.frameSize & " " & addrAt(0)) & "))))")
  emitLine(d,call("here",$d.unit & " " & $n.line))
  discard temp(d,namedCall(d,t,n,fn & " " & actuals(a),false))
  emitLine(d,"(lab :" & label & ")")
  d.dispatch.add "  (if (elif (eq pc.0 " & $id & ") (stmts (jmp " & label & "))))\n"

# A private append buffer is safe only when every read is a length test
# or the left operand in a single assignment back to the same local.
proc privateBuffers(t: Tree): seq[bool] =
  let count = t.variables.len
  result = newSeq[bool](count)
  var uses = newSeq[int](count)
  for i in 1 ..< t.nodes.len:
    let n = t.nodes[i]
    if n.kind == nLocal:
      inc uses[int(n.a)]
    elif n.kind == nLocalStat and n.c == 1 and node(t,n.b).kind == nString:
      result[int(n.a)] = not t.variables[int(n.a)].captured
    elif n.kind == nUnary and n.op == oLen:
      let arg = node(t,n.a)
      if arg.kind == nLocal: dec uses[int(arg.a)]
    elif n.kind == nAssign:
      let dst = node(t,n.a)
      let rhs = node(t,n.b)
      if dst.kind == nLocal and dst.next == 0 and rhs.next == 0 and
          rhs.kind == nBinary and rhs.op == oConcat:
        let src = node(t,rhs.a)
        if src.kind == nLocal and src.a == dst.a:
          uses[int(src.a)] -= 2
  for i in 0 ..< count:
    if uses[i] != 0: result[i] = false

# Keep the lexical name at a call site for Lua argument and type errors.
proc namedCall(d: var Dynamic; t: Tree; n: SynNode; args: string; tail: bool): string =
  var callee = node(t,n.a)
  while callee.kind == nParen: callee = node(t,callee.a)
  var kind = 0
  var name = ""
  if n.kind == nMethod:
    kind = 1
    name = t.literals[int(n.c)].s.s
  elif callee.kind == nString:
    kind = 8
    name = t.literals[int(callee.a)].s.s
  elif callee.kind == nLocal:
    kind = 2
    name = t.variables[int(callee.a)].name
  elif callee.kind == nUpval:
    kind = 3
    name = t.functions[d.fn].upvalues[int(callee.a)].name
  elif callee.kind == nIndex:
    let base = node(t,callee.a)
    let key = node(t,callee.b)
    if key.kind == nString:
      kind = if base.kind == nUpval and envRef(t,d.fn,int(base.a)): 5 else: 4
      name = t.literals[int(key.a)].s.s
  let label = if kind == 0: "0" else: strConst(d,name)
  let actual = args & " " & $kind & " " & label
  # The virtual register for the callee follows live locals and any
  # operands held across the call. A tail call reuses its caller's base.
  if tail: return call("tailCall",actual)
  result = call("invokeAt",actual & " " & $(d.live+d.held+1))

# Arithmetic and indexed stores can refer to an existing local slot. Lua
# reads such operands when performing the operation, after evaluating the
# other subexpressions. Arguments and concatenation still copy immediately.
proc operand(d: var Dynamic; t: Tree; id: int32; depth: int;
             later = 0'i32; upvalueField = false): string {.raises.} =
  var v = node(t,id)
  while v.kind == nParen: v = node(t,v.a)
  if v.kind == nLocal or (upvalueField and v.kind == nUpval):
    # A later destination is assigned first. Save the original index or
    # table if that destination would replace it.
    var p = later
    while p != 0:
      let dst = node(t,p)
      if dst.kind == v.kind and dst.a == v.a: return expr(d,t,id,depth)
      p = dst.next
    if v.kind == nLocal: return localValue(d,t,int(v.a))
    return call("getcell",call("env","self.0 " & $v.a))
  result = expr(d,t,id,depth)

proc numberBits(v: Value): string =
  let bits = if v.kind == kFloat: cast[uint64](v.f) else: cast[uint64](v.i)
  result = ""
  for i in 0 ..< 8: result.add char((bits shr (i*8)) and 255'u64)

# Diagnostic information travels with the operation, so a call or yield
# in a sibling operand cannot change which variable an error identifies.
proc displayKey(s: string): string =
  for i in 0 ..< s.len:
    if s[i] == '\0': return (if i == 0: "" else: substr(s,0,i-1))
  result = s

proc origin(d: Dynamic; t: Tree; id: int32): string =
  var n = node(t,id)
  while n.kind == nParen: n = node(t,n.a)
  case n.kind
  of nLocal: result = " (local '" & t.variables[int(n.a)].name & "')"
  of nUpval: result = " (upvalue '" & t.functions[d.fn].upvalues[int(n.a)].name & "')"
  of nString: result = " (constant '" & displayKey(t.literals[int(n.a)].s.s) & "')"
  of nIndex:
    let base = node(t,n.a)
    let key = node(t,n.b)
    let global = (base.kind == nUpval and t.functions[d.fn].upvalues[int(base.a)].name == "_ENV") or
                 (base.kind == nLocal and t.variables[int(base.a)].name == "_ENV")
    var name = "?"
    if key.kind == nString: name = displayKey(t.literals[int(key.a)].s.s)
    elif key.kind == nNumber: name = "integer index"
    result = (if global: " (global '" else: " (field '") & name & "')"
  else: result = ""

proc indexOrigin(d: var Dynamic; t: Tree; id: int32): string =
  let label = origin(d,t,id)
  if label.len == 0: return "0"
  result = strConst(d,label)

proc applied(d: var Dynamic; t: Tree; id: int32; op, operands: string): string {.raises.} =
  ## Call the helper of an operator. It gets the names of the operands for its messages.
  let n = node(t,id)
  emitLine(d,call("here",$d.unit & " " & $n.line))
  steps(d)
  if n.op notin {oEq,oNe,oLe,oLt,oGe,oGt,oNot}:
    let left = origin(d,t,n.a)
    let right = if n.kind == nBinary: origin(d,t,n.b) else: ""
    if left.len+right.len>0:
      let names = strConst(d,left & "\0" & right)
      return temp(d,call(op & "Named",operands & " " & names))
  result = temp(d, call(op,operands))

proc chain(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.} =
  var cursor = id
  var line = 0'i32
  var count = 1
  while count < 16:
    let op = node(t,cursor)
    if op.kind != nBinary or op.op != oConcat: break
    cursor = op.b
    line = op.line
    inc count
  let start = reserve(d,count)
  cursor = id
  var labels = ""
  for j in 0 ..< count:
    let child = if j+1 == count: cursor else: node(t,cursor).a
    d.held += j
    let x = expr(d,t,child,depth+j+1)
    d.held -= j
    copyStep(d,node(t,child))
    assign(d,slot(start+j),x)
    if j>0: labels.add '\0'
    labels.add origin(d,t,child)
    cursor = node(t,cursor).b
  d.used = start
  emitLine(d,call("here",$d.unit & " " & $line))
  if labels.len == count-1:
    result = temp(d,call("catList",$count & " " & addrAt(start)))
  else:
    let names = strConst(d,labels)
    result = temp(d,call("catListNamed",$count & " " & addrAt(start) & " " & names))

proc inChain(n: SynNode): bool =
  n.kind in {nAnd, nOr} or (n.kind == nBinary and n.op != oConcat)

proc operation(d: var Dynamic; t: Tree; id: int32; depth: int; first: string): string {.raises.} =
  ## An operator with two operands. `first` is the value of the left one if the code for it is written already.
  let n = node(t, id)
  if n.kind in {nAnd, nOr}:
    let x = if first.len > 0: first else: expr(d, t, n.a, depth+1)
    result = temp(d, x)
    if node(t,n.a).kind notin {nAnd,nOr}: steps(d,node(t,n.a).at)
    var cond = testValue(result)
    if n.kind == nOr: cond = "(not " & cond & ")"
    emitLine(d, "(if (elif " & cond & " (stmts")
    let y = expr(d, t, n.b, depth+1)
    copyStep(d,node(t,n.b))
    assign(d, result, y)
    emitLine(d, ")))")
    return
  var a = if first.len > 0: first else: operand(d,t,n.a,depth+1)
  let keep = node(t,n.a).kind notin {nLocal,nNumber,nString,nTrue,nFalse,nNil}
  if keep: inc d.held
  let b = expr(d, t, n.b, depth+1)
  if keep: dec d.held
  a.add " " & b
  result = applied(d,t,id,binaryName(n.op),a)

proc operator(d: var Dynamic; t: Tree; n: SynNode; id: int32; depth: int): string {.raises.} =
  if inChain(n):
    # The parser reads a + b + c + ... in a loop, so the length of such a chain has no limit.
    var above: seq[int32] = @[]
    var at = id
    while inChain(node(t,node(t,at).a)):
      above.add at
      at = node(t,at).a
    result = operation(d,t,at,depth,"")
    while above.len > 0: result = operation(d,t,above.pop(),depth,result)
    return
  if n.op == oConcat:
    let left = node(t,n.a)
    let right = node(t,n.b)
    if left.kind == nLocal and d.buffers[int(left.a)]:
      let x = expr(d,t,n.a,depth+1)
      copyStep(d,left)
      let y = expr(d,t,n.b,depth+1)
      var last = n
      while node(t,last.b).kind == nBinary and node(t,last.b).op == oConcat: last = node(t,last.b)
      emitLine(d,call("here",$d.unit & " " & $last.line))
      let names = strConst(d,origin(d,t,n.a) & "\0" & origin(d,t,n.b))
      return temp(d,call("appendPrivate",x & " " & y & " " & names))
    if right.kind == nBinary and right.op == oConcat:
      return chain(d,t,id,depth)
  let op = binaryName(n.op)
  if n.op == oConcat:
    copyStep(d,node(t,n.a))
    copyStep(d,node(t,n.b))
  if op.len == 0: unsupported(d, n, "unsupported dynamic operator " & $n.op)
  var a = expr(d,t,n.a,depth+1)
  if n.kind == nBinary:
    inc d.held
    let b = expr(d, t, n.b, depth+1)
    dec d.held
    a.add " " & b
  result = applied(d,t,id,op,a)

proc newFunction(d: var Dynamic; t: Tree; n: SynNode): string {.raises.} =
  steps(d,n.line)
  if not isMain(d): emitLine(d,call("pollHeap"))
  let f = t.functions[int(n.a)]
  result = temp(d, call("makeFn", $(d.offset+int(n.a)) & " " & $f.upvalues.len))
  for j in 0 ..< f.upvalues.len:
    let u = f.upvalues[j]
    let x = if u.fromLocal: localSlot(d,int(u.source)) else: call("env", "self.0 " & $u.source)
    emitLine(d, call("capture", result & " " & $j & " " & x))

proc isConstant(n: SynNode): bool = n.kind in {nNil, nTrue, nFalse, nNumber, nString}

proc packedConstant(t: Tree; n: SynNode): string =
  ## What `loadPacked` reads.
  case n.kind
  of nTrue: result = "t"
  of nFalse: result = "f"
  of nNumber:
    let v = t.literals[int(n.a)]
    result = if v.kind == kFloat: "d" & numberBits(v) else: "i" & $v.i & ";"
  of nString:
    let s = t.literals[int(n.a)].s.s
    result = "s" & $s.len & ";" & s
  else: result = "n"

proc constantItems(t: Tree; field: int32; count: var int): int32 =
  ## The number of constants in a list from this field on, in whole pieces of 50 or up to the end of the constructor, and
  ## the field behind them.
  result = field
  count = 0
  var at = field
  var n = 0
  while at != 0:
    let f = node(t,at)
    if f.kind == nPair or not isConstant(node(t,f.a)): break
    at = f.next
    inc n
    if n mod 50 == 0 or at == 0:
      count = n
      result = at

proc storeConstants(d: var Dynamic; t: Tree; table: string; field: int32; first, count: int) =
  ## A long list of constants is data and one loop, which the C compiler reads much faster than a call for each item.
  let base = d.constants
  d.constants += count
  d.init.add "{static const char data[]=\n"
  var at = field
  var line = ""
  for i in 0 ..< count:
    let f = node(t,at)
    line.add packedConstant(t,node(t,f.a))
    at = f.next
    if line.len > 4000 or i+1 == count:
      d.init.add escape(line,true) & "\n"
      line = ""
  d.init.add ";loadPacked(" & $base & "," & $count & ",data);}\n"
  let i = temp(d,"0")
  emitLine(d,"(while (lt " & i & " " & $count & ") (stmts")
  emitLine(d,call("putraw",table & " (add (i 64) " & $(2*first+1) & " (mul (i 64) " & i & " 2)) " & call("literal","(add (i 64) " & $base & " " & i & ")")))
  assign(d,i,"(add (i 64) " & i & " 1)")
  emitLine(d,"))")

proc newTable(d: var Dynamic; t: Tree; n: SynNode; depth: int): string {.raises.} =
  steps(d,n.line)
  if not isMain(d): emitLine(d,call("pollHeap"))
  if n.b == 0 and n.c == 0: result = temp(d,call("table"))
  else: result = temp(d,call("sizedTable",$n.b & " " & $n.c))
  var field = n.a
  var i = 1
  var pending: seq[string] = @[]
  var expanded = false
  while field != 0:
    if pending.len == 0:
      var count = 0
      let after = constantItems(t,field,count)
      if count >= (if d.tracing: 1000 else: 8):        # one loop has no lines
        storeConstants(d,t,result,field,i,count)
        i += count
        field = after
        continue
    let f = node(t, field)
    var spread = false
    d.held += pending.len+1
    if f.kind == nPair:
      let k = operand(d,t,f.a,depth+1)
      let v = expr(d, t, f.b, depth+1)
      d.held -= pending.len+1
      if d.tracing or node(t,f.a).kind notin {nTrue,nFalse,nNumber,nString}: emitLine(d,call("here",$d.unit & " " & $f.line))   # nil or NaN is an error
      emitLine(d, call("putraw", result & " " & k & " " & v))
    else:
      let v = expr(d, t, f.a, depth+1)
      d.held -= pending.len+1
      spread = f.next == 0 and unpacked(node(t, f.a))
      if not spread:
        pending.add v
        if isConstant(node(t,f.a)) or node(t,f.a).kind == nLocal: mark(d,node(t,f.a).at)
    # Lua flushes list fields in batches, after interleaved record writes.
    if pending.len == 50 or f.next == 0:
      if pending.len == 50: mark(d,node(t,f.a).at)
      elif pending.len > 0 or spread: mark(d,n.at)
      for j in 0 ..< pending.len:
        emitLine(d, call("putraw", result & " " & $(2*i+1) & " " & pending[j]))
        inc i
      pending = @[]
      if spread:
        expanded = true
        emitLine(d, call("appendResults", result & " " & $i))
    field = f.next
  if i > 1 and not expanded: emitLine(d,call("constructed",result & " " & $(i-1)))

proc indexValue(d: var Dynamic; t: Tree; n: SynNode; depth: int; first: string): string {.raises.} =
  let base = node(t,n.a)
  let key = node(t,n.b)
  if not d.mutableEnv and base.kind == nUpval and envRef(t,d.fn,int(base.a)) and key.kind == nString:
    steps(d,n.at)
    let name = t.literals[int(key.a)].s.s
    result = constant(d,"lookup(library," & escape(name,true) & ")")
  else:
    let a = if first.len > 0: first else: operand(d,t,n.a,depth+1)
    let k = expr(d,t,n.b,depth+1)
    emitLine(d,call("here",$d.unit & " " & $n.at))
    steps(d)
    let name = indexOrigin(d,t,n.a)
    result = temp(d,call("getNamed",a & " " & k & " " & name))

proc called(d: var Dynamic; t: Tree; n: SynNode; id: int32; depth: int; first: string): string {.raises.} =
  let candidate = node(t,n.b)
  if candidate.kind == nFunction and candidate.next == 0 and
      (coroutineOp(t,d.fn,n,"wrap") or coroutineOp(t,d.fn,n,"create")):
    let child = int(candidate.a)
    d.direct[child] = not d.tracing and resumable(t,child,t.functions[child].body,false,0)
  var fn = if first.len > 0: first else: expr(d, t, n.a, depth+1)
  if n.kind != nMethod: copyStep(d,node(t,n.a))
  var receiver = ""
  if n.kind == nMethod:
    receiver = fn
    let k = strConst(d, t.literals[int(n.c)].s.s)
    emitLine(d,call("here",$d.unit & " " & $n.d))
    steps(d)
    let name = indexOrigin(d,t,n.a)
    fn = temp(d,call("getNamed",receiver & " " & k & " " & name))
  inc d.held
  let a = args(d, t, n.b, depth+1, receiver)
  dec d.held
  emitLine(d,call("here",$d.unit & " " & $n.line))
  steps(d)
  let invocation = namedCall(d,t,n,fn & " " & actuals(a),d.tail == id)
  result = temp(d,invocation)

proc isSuffixed(n: SynNode): bool = n.kind in {nIndex, nCall, nMethod}

proc suffixed(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.} =
  ## a.b(c):d() ... The length of such a chain has no limit either.
  var links = @[id]
  while isSuffixed(node(t,node(t,links[links.len-1]).a)): links.add node(t,links[links.len-1]).a
  result = ""
  while links.len > 0:
    let link = links.pop()
    let n = node(t,link)
    result = if n.kind == nIndex: indexValue(d,t,n,depth,result) else: called(d,t,n,link,depth,result)

proc expr(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.} =
  let n = node(t, id)
  if depth > 1000: unsupported(d, n, "expression nesting limit")
  case n.kind
  of nTrue: result = "6"
  of nFalse: result = "2"
  of nNil: result = "0"
  of nNumber:
    let v = t.literals[int(n.a)]
    if v.kind == kFloat:
      let init = if d.unit < 0: "loadFloat((W)" else: "box(FLOAT,(W)"
      result = constant(d, init & $cast[uint64](v.f) & "ULL)")
    elif v.i < low(int64) div 2 or v.i > high(int64) div 2:
      result = constant(d, "integer((W)" & $cast[uint64](v.i) & "ULL)")
    else: result = $(v.i * 2 + 1)
  of nString: result = strConst(d, t.literals[int(n.a)].s.s)
  of nLocal: result = temp(d, localValue(d,t, int(n.a)))
  of nUpval:
    if not envRef(t,d.fn,int(n.a)): steps(d,n.at)
    result = temp(d, call("getcell", call("env", "self.0 " & $n.a)))
  of nParen: result = expr(d, t, n.a, depth+1)
  of nAnd, nOr, nUnary, nBinary: result = operator(d,t,n,id,depth)
  of nFunction: result = newFunction(d,t,n)
  of nTable: result = newTable(d,t,n,depth)
  of nIndex, nCall, nMethod: result = suffixed(d,t,id,depth)
  of nVararg:
    steps(d,n.line)
    result = temp(d, call("rest", $t.functions[d.fn].numParams & " argc.0 argv.0"))
  else: unsupported(d, n, "unsupported expression " & $n.kind)

# The places where a collection can start.
proc poll(d: var Dynamic; line: int32; jumps = true) =
  steps(d,line)
  if not d.tracing: emitLine(d,call("loopHook",$line))
  elif jumps: jumpBack(d,true)
  if isMain(d): emitLine(d, call("collect", $d.frameSize & " " & addrAt(0)))
  else: emitLine(d,call("pollHeap"))

proc isIntLiteral(t: Tree; id: int32): bool =
  let n = node(t,id)
  result = n.kind == nNumber and t.literals[int(n.a)].kind == kInt

proc finishBlock(d: var Dynamic; previous, level, firstLocal: int; line: int32) =
  if d.closers.len > previous:
    mark(d,line)
    emitLine(d,call("leaveScope","(add (i 64) base.0 " & $previous & ")"))
    d.closers.setLen(previous)
  if d.tracing or isMain(d):
    for j in firstLocal ..< d.locals.len: assign(d,localSlot(d,d.locals[j]),if d.tracing: "4" else: "0")
    d.locals.setLen(firstLocal)
  d.live = level

# Generated Lua often contains long runs of independent constant stores.
# Keep the keys and values as data and emit a single native Leng loop.
# The receiver is re-read and putNamed dispatched for every element so
# __newindex can yield, replace the local or change its own metatable.
proc numericStore(t: Tree; id: int32): bool =
  let n = node(t,id)
  if n.kind != nAssign: return false
  let dst = node(t,n.a)
  let value = node(t,n.b)
  result = dst.kind == nIndex and dst.next == 0 and value.next == 0 and
    node(t,dst.a).kind == nLocal and node(t,dst.b).kind == nNumber and value.kind == nNumber

proc goTo(d: var Dynamic; t: Tree; n: SynNode) =
  var retained = d.closers.len
  let target = t.labels[int(n.a)].active
  while retained > 0 and d.closers[retained-1] > target: dec retained
  if retained < d.closers.len: emitLine(d,call("leaveScope","(add (i 64) base.0 " & $retained & ")"))
  if d.passed[int(n.a)]: jumpBack(d,true)
  emitLine(d,"(jmp " & endLabel(n.a) & ")")

proc numericRun(d: var Dynamic; t: Tree; first: int32): int32 =
  result = first
  if not numericStore(t,first): return
  let start = node(t,first)
  let dst = node(t,start.a)
  let local = node(t,dst.a).a
  let keyKind = t.literals[int(node(t,dst.b).a)].kind
  let valueKind = t.literals[int(node(t,start.b).a)].kind
  var count = 0
  var cursor = first
  var stride = 0
  while cursor != 0 and numericStore(t,cursor):
    let n = node(t,cursor)
    let target = node(t,n.a)
    if node(t,target.a).a != local or
       t.literals[int(node(t,target.b).a)].kind != keyKind or
       t.literals[int(node(t,n.b).a)].kind != valueKind: break
    if count == 1: stride = int(n.line) - int(start.line)
    if int(n.line) != int(start.line) + count * stride: break
    inc count
    cursor = n.next
  if count < 8: return
  result = cursor
  let label = indexOrigin(d,t,dst.a)
  let base = d.constants
  # Byte literals are much cheaper for the C compiler than millions of
  # scalar initializer nodes. Decode explicitly to avoid host byte order
  # and alignment dependencies, preserving every floating-point bit.
  d.init.add "{static const unsigned char data[]=\n"
  cursor = first
  while cursor != result:
    let n = node(t,cursor)
    let target = node(t,n.a)
    let key = numberBits(t.literals[int(node(t,target.b).a)])
    let value = numberBits(t.literals[int(node(t,n.b).a)])
    d.init.add escape(key & value,true) & "\n"
    cursor = n.next
  d.init.add ";for(W i=0;i<" & $(2*count) & ";i+=2){\n"
  d.init.add "unsigned long long bits[2]={0,0};\n"
  d.init.add "for(int j=0;j<2;j++) for(int k=7;k>=0;k--) bits[j]=(bits[j]<<8)|data[8*(i+j)+k];\n"
  for j in 0 .. 1:
    let kind = if j == 0: keyKind else: valueKind
    let init = if kind == kInt: "integer(" elif d.unit < 0: "loadFloat(" else: "box(FLOAT,"
    d.init.add "constants[" & $(base+j) & "+i]=" & init & "(W)bits[" & $j & "]);\n"
  d.init.add "}}\n"
  d.constants += 2*count
  let i = temp(d,"0")
  let at = "(add (i 64) " & $base & " (mul (i 64) " & i & " 2))"
  let key = call("literal",at)
  let value = call("literal","(add (i 64) " & at & " 1)")
  let line = "(add (i 64) " & $start.line & " (mul (i 64) " & i & " " & $stride & "))"
  emitLine(d,"(while (lt " & i & " " & $count & ") (stmts")
  emitLine(d,call("here",$d.unit & " " & line))
  emitLine(d,call("putNamed",localValue(d,t,int(local)) & " " & key & " " & label & " " & value))
  assign(d,i,"(add (i 64) " & i & " 1)")
  emitLine(d,"))")

proc blockCode(d: var Dynamic; t: Tree; first, last: int32; keep = false) {.raises.}

proc localStat(d: var Dynamic; t: Tree; n: SynNode) {.raises.} =
  if d.direct[d.fn] and node(t,n.b).kind == nCall:
    suspend(d,t,n.b)
    for j in 0 ..< int(n.c): bindLocal(d,t,int(n.a)+j,call("resultAt",$j))
  else:
    let a = args(d,t,n.b,0,folded = t.variables[int(n.a+n.c)-1].attrib == atConstant)
    if not a.spread and a.count < int(n.c): mark(d,n.line)
    for j in 0 ..< int(n.c): bindLocal(d,t,int(n.a)+j,item(a,j))
  for j in 0 ..< int(n.c):
    inc d.live
    let index = int(n.a)+j
    if d.tracing or isMain(d): d.locals.add index
    if t.variables[index].attrib == atClose:
      let name = strConst(d,t.variables[index].name)
      emitLine(d,call("here",$d.unit & " " & $n.line))
      emitLine(d,call("deferClose",localValue(d,t,index) & " " & name))
      d.closers.add d.live

proc markMove(d: var Dynamic; n: SynNode) =
  ## These values are ready in another register and are then moved to the variable.
  if n.kind != nBinary or n.op == oConcat: mark(d,n.at)

proc assignment(d: var Dynamic; t: Tree; n: SynNode) {.raises.} =
  var targets: seq[string] = @[]
  var indirect: seq[bool] = @[]
  var p = n.a
  while p != 0:
    let dst = node(t,p)
    indirect.add dst.kind != nLocal
    case dst.kind
    of nLocal:
      let i = int(dst.a)
      if t.variables[i].captured: targets.add "(call setcell.0 " & localSlot(d,i)
      else: targets.add "(asgn " & localSlot(d,i)
    of nUpval:
      targets.add "(call setcell.0 " & call("env","self.0 " & $dst.a)
    of nIndex:
      let x = operand(d,t,dst.a,0,dst.next,node(t,dst.b).kind == nString)
      let k = operand(d,t,dst.b,0,dst.next)
      let name = indexOrigin(d,t,dst.a)
      targets.add "(call putNamed.0 " & x & " " & k & " " & name
    else: unsupported(d,n,"assignment target")
    p = dst.next
  let isSingle = node(t,n.a).next == 0 and node(t,n.b).next == 0
  let isMove = isSingle and node(t,n.a).kind == nLocal and not t.variables[int(node(t,n.a).a)].captured
  let a = args(d,t,n.b,0,folded = isSingle and not isMove and isConstant(node(t,n.b)))
  # A __newindex method can itself overwrite the multiple-result area.
  var values: seq[string] = @[]
  for j in 0 ..< targets.len: values.add temp(d,item(a,j))
  if isMove and node(t,n.b).kind in {nCall,nMethod,nTable,nAnd,nOr,nBinary}: markMove(d,node(t,n.b))
  if not d.tracing or not isMove: emitLine(d,call("here",$d.unit & " " & $n.line))
  var j = targets.len
  while j > 0:
    dec j
    if indirect[j]: steps(d)
    emitLine(d,targets[j] & " " & values[j] & ")")

proc returnStat(d: var Dynamic; t: Tree; n: SynNode) {.raises.} =
  let value = node(t,n.a)
  # A direct call to a stable built-in cannot recurse through the
  # compiled function. Keep the arguments in their original slots.
  var builtin = false
  if not d.mutableEnv and value.kind == nCall:
    let field = node(t,value.a)
    if field.kind == nIndex and node(t,field.a).kind == nUpval and envRef(t,d.fn,int(node(t,field.a).a)):
      builtin = literalKey(t,field.b,"setmetatable") or literalKey(t,field.b,"select") or
        literalKey(t,field.b,"type") or literalKey(t,field.b,"rawget")
  if not builtin and d.closers.len == 0 and value.next == 0 and value.kind in {nCall,nMethod}:
    d.tail = n.a
    let request = expr(d,t,n.a,0)
    d.tail = 0
    emitLine(d,"(ret " & request & ")")
  else:
    let a = args(d,t,n.a,0)
    steps(d,n.line)
    if d.closers.len > 0:
      emitLine(d,call("give",actuals(a)))
      emitLine(d,"(ret (call returnClosed.0 base.0))")
    else: emitLine(d,"(ret " & call("give",actuals(a)) & ")")

proc loop(d: var Dynamic; t: Tree; n: SynNode; id: int32) {.raises.} =
  let again = "again." & $id
  let done = endLabel(n.c)
  emitLine(d,"(lab :" & again & ")")
  if n.kind == nWhile:
    let cond = condition(d,t,n.a)
    emitLine(d,"(if (elif (not " & cond & ") (stmts (jmp " & done & "))))")
    blockCode(d,t,n.b,n.last)
  else:
    let before = d.closers.len
    let active = d.live
    let savedLocals = d.locals.len
    blockCode(d,t,n.a,n.line,true)
    let leaves = temp(d,"0")
    let cond = condition(d,t,n.b)
    emitLine(d,"(if (elif " & cond & " (stmts (asgn " & leaves & " 1))))")
    finishBlock(d,before,active,savedLocals,n.line)
    emitLine(d,"(if (elif (neq " & leaves & " 0) (stmts (jmp " & done & "))))")
  poll(d,if d.tracing: (if n.kind == nWhile: n.last else: 0'i32) else: n.line)
  emitLine(d,"(jmp " & again & ") (lab :" & done & ")")

proc forIn(d: var Dynamic; t: Tree; n: SynNode; id: int32) {.raises.} =
  let start = d.offsets[int(n.a)]
  let a = args(d,t,n.b,0)
  for i in 0 ..< 4: assign(d,slot(start+i),item(a,i))
  let saved = d.closers.len
  let active = d.live
  d.live += 4+int(n.e)
  let iterName = strConst(d,"(for state)")
  if not a.spread and a.count < 4: mark(d,n.line)
  emitLine(d,call("here",$d.unit & " " & $n.at))
  emitLine(d,call("deferClose",slot(start+3) & " " & iterName))
  d.closers.add active+4
  let again = "again." & $id
  let done = endLabel(n.d)
  emitLine(d,"(lab :" & again & ")")
  emitLine(d,call("here",$d.unit & " " & $n.line))
  let label = strConst(d,"for iterator")
  let k = temp(d,call("invokeNamed",slot(start) & " 2 " & addrAt(start+1) & " 0 6 " & label))
  emitLine(d,"(if (elif (eq " & k & " 0) (stmts (jmp " & done & "))))")
  assign(d,slot(start+2),k)
  jumpBack(d,true)
  for j in 0 ..< int(n.e): bindLocal(d,t,int(n.a)+4+j,call("resultAt",$j))
  blockCode(d,t,n.c,n.last)
  poll(d,n.line,jumps = false)
  emitLine(d,"(jmp " & again & ") (lab :" & done & ")")
  finishBlock(d,saved,active,d.locals.len,n.line)
  if isMain(d):
    for j in 0 ..< 4+int(n.e): assign(d,slot(start+j),"0")

proc forNum(d: var Dynamic; t: Tree; n: SynNode; id: int32) {.raises.} =
  let limit = node(t,n.b).next
  let step = node(t,limit).next
  let a = expr(d,t,n.b,0)
  let b = expr(d,t,limit,0)
  let c = if step == 0: "3" else: expr(d,t,step,0)
  copyStep(d,node(t,n.b))
  copyStep(d,node(t,limit))
  if step == 0: steps(d)
  else: copyStep(d,node(t,step))
  emitLine(d,call("here",$d.unit & " " & $n.at))
  steps(d)
  # Integer initial values and steps keep an integer induction variable
  # even if the limit is a floating-point number or numeric string.
  let simpleLimit = isIntLiteral(t,n.b) and step == 0 and
    t.literals[int(node(t,n.b).a)].i != low(int64)
  if simpleLimit or (isIntLiteral(t,n.b) and isIntLiteral(t,limit) and (step == 0 or isIntLiteral(t,step))):
    let highValue = if simpleLimit: call("positiveLimit",b) else: call("asint",b)
    var i, hi, delta: string
    if d.direct[d.fn]:
      i = localSlot(d,int(n.a))
      hi = localSlot(d,int(n.a)+1)
      delta = localSlot(d,int(n.a)+2)
      assign(d,i,call("asint",a))
      assign(d,hi,highValue)
      assign(d,delta,call("asint",c))
    else:
      i = temp(d,call("asint",a))
      hi = temp(d,highValue)
      delta = temp(d,call("asint",c))
    let done = endLabel(n.d)
    emitLine(d,"(if (elif (eq " & delta & " 0) (stmts " & call("badStep") & ")))")
    emitLine(d,"(while (or (and (lt 0 " & delta & ") (le " & i & " " & hi &
      ")) (and (lt " & delta & " 0) (le " & hi & " " & i & "))) (stmts")
    if d.tracing:
      assign(d,localSlot(d,int(n.a)),call("integer",i))
      assign(d,localSlot(d,int(n.a)+1),call("forRemaining",i & " " & hi & " " & delta))
      assign(d,localSlot(d,int(n.a)+2),call("integer",delta))
    bindLocal(d,t,int(n.a)+3,call("integer",i))
    d.live += 4
    blockCode(d,t,n.c,n.last)
    d.live -= 4
    poll(d,n.line)
    let next = temp(d,"(add (i 64) " & i & " " & delta & ")")
    emitLine(d,"(if (elif (neq (lt " & next & " " & i & ") (lt " & delta & " 0)) (stmts (jmp " & done & "))))")
    assign(d,i,next)
    emitLine(d,")) (lab :" & done & ")")
  else:
    let state = localSlot(d,int(n.a))
    let again = "again." & $id
    let done = endLabel(n.d)
    assign(d,state,call("forStart",a & " " & b & " " & c))
    emitLine(d,"(lab :" & again & ")")
    let current = temp(d,call("forNext",state))
    emitLine(d,"(if (elif (eq " & current & " 0) (stmts (jmp " & done & "))))")
    bindLocal(d,t,int(n.a)+3,current)
    d.live += 4
    blockCode(d,t,n.c,n.last)
    d.live -= 4
    poll(d,n.line)
    emitLine(d,"(jmp " & again & ") (lab :" & done & ")")
  jumpBack(d,false)
  if d.tracing or isMain(d):
    for j in 0 ..< 4: assign(d,localSlot(d,int(n.a)+j),if d.tracing: "4" else: "0")

proc isBreak(t: Tree; id: int32): bool =
  let n = node(t,id)
  result = n.kind == nGoto and n.b == 1'i32 and n.next == 0

proc blockCode(d: var Dynamic; t: Tree; first, last: int32; keep = false) {.raises.} =
  ## `last` is the line of the end of the block.
  let previous = d.closers.len
  let level = d.live
  let firstLocal = d.locals.len
  var id = first
  while id != 0:
    let n = node(t,id)
    case n.kind
    of nLocalStat: localStat(d,t,n)
    of nLocalFunction:
      inc d.live
      let i = int(n.a)
      if d.tracing or isMain(d): d.locals.add i
      bindLocal(d,t,i,"0")
      let fn = expr(d,t,n.b,0)
      if t.variables[i].captured: emitLine(d,call("setcell",localSlot(d,i) & " " & fn))
      else: assign(d,localSlot(d,i),fn)
    of nAssign:
      let after = numericRun(d,t,id)
      if after != id:
        id = after
        continue
      assignment(d,t,n)
    of nCallStat:
      if d.direct[d.fn]: suspend(d,t,n.a)
      else: discard expr(d,t,n.a,0)
      if isMain(d): emitLine(d,call("safeCollect",$d.frameSize & " " & addrAt(0)))
      else: emitLine(d,call("pollHeap"))
    of nReturn: returnStat(d,t,n)
    of nIf:
      let cond = condition(d,t,n.a)
      emitLine(d,"(if (elif " & cond & " (stmts")
      if isBreak(t,n.b): goTo(d,t,node(t,n.b))
      else:
        blockCode(d,t,n.b,n.last)
        if n.c != 0: mark(d,n.last)
      emitLine(d,"))")
      if n.c != 0:
        emitLine(d,"(else (stmts")
        blockCode(d,t,n.c,n.last)
        emitLine(d,"))")
      emitLine(d,")")
    of nDo: blockCode(d,t,n.a,n.last)
    of nGoto:
      mark(d,n.line)
      goTo(d,t,n)
    of nLabel:
      emitLine(d,"(lab :" & endLabel(n.a) & ")")
      d.passed[int(n.a)] = true
      if n.b != 0: blockCode(d,t,n.b,last)
    of nWhile, nRepeat: loop(d,t,n,id)
    of nForIn: forIn(d,t,n,id)
    of nForNum: forNum(d,t,n,id)
    else: unsupported(d,n,"unsupported statement " & $n.kind)
    id = n.next
  if not keep: finishBlock(d,previous,level,firstLocal,last)

proc usesName(t: Tree; name: string): bool =
  for i in 0 ..< t.literals.len:
    if t.literals[i].kind == kStr and t.literals[i].s.s == name: return true
  result = false

proc expose(dest,name,fn: string): string =
  "member(" & dest & ",\"" & name & "\",d_" & fn & ");\n"

proc libraries(): string =
  result = "memoryMessage=text(\"not enough memory\"); library=table(); methods=table(); filemethods=table();\n"
  for name in ["print","type","assert","error","select","tostring","pcall","xpcall","pairs","ipairs","next","setmetatable"]:
    result.add expose("library",name,name)
  result.add "W tablib=table(), mathlib=table(); putraw(library,text(\"table\"),tablib); putraw(library,text(\"math\"),mathlib);\n"
  result.add "installMath(mathlib); installBase(tablib);\n"
  for name in ["pack","unpack","insert","remove","sort"]:
    result.add expose("tablib",name,name)
  result.add "putraw(library,text(\"string\"),methods);\n"
  result.add expose("tablib","concat","join")
  for name in ["byte","char","sub","rep","reverse","upper","format","find","gmatch","gsub","lower","match","dump","packsize"]:
    result.add expose("methods",name,name)
  result.add expose("methods","len","slen")
  result.add expose("methods","pack","spack")
  result.add expose("methods","unpack","sunpack")
  result.add "W co=table(); putraw(library,text(\"coroutine\"),co); installCoroutine(co);\n"
  for name in ["wrap","create","resume","yield"]: result.add expose("co",name,name)
  result.add "W utf=table(); putraw(library,text(\"utf8\"),utf);\n"
  result.add expose("utf","len","ulen")
  result.add expose("utf","char","uchar")
  for name in ["codes","offset","codepoint"]: result.add expose("utf",name,name)
  result.add "putraw(utf,text(\"charpattern\"),bytes(charpattern,sizeof(charpattern)-1));\n"
  result.add "W io=table(), os=table(); putraw(library,text(\"io\"),io); putraw(library,text(\"os\"),os);\n"
  result.add expose("io","open","open") & expose("io","lines","iolines")
  for name in ["read","write","lines","seek","close"]: result.add expose("filemethods",name,name)
  result.add "installFiles(io); installOS(os); W debuglib=table(); putraw(library,text(\"debug\"),debuglib); installModules(); installDebug(debuglib);\n"

proc cbytes(s: string): string = "bytes(" & escape(s,true) & "," & $s.len & ")"

include lengdump

proc lowerUnit(d: var Dynamic; t: Tree; lines: seq[seq[int32]]; source: string; support, functions, direct, bodies: var string) {.raises.} =
  d.offsets = newSeq[int](t.variables.len)
  d.buffers = privateBuffers(t)
  d.direct = newSeq[bool](t.functions.len)
  d.passed = newSeq[bool](t.labels.len)
  let text = "source" & $d.offset
  if d.saveBodies: support.add "static const char " & text & "[]=" & escape(source,true) & ";\n"
  for i in 0 ..< t.functions.len:
    let f = t.functions[i]
    let id = $(i+d.offset)
    let name = "chunk" & id
    support.add "W " & name & "(W,W,W*);\n"
    functions.add name & ","
    d.metadata.add "{" & $d.unit & "," & $f.line & "," & $f.lastLine & "," & $f.numParams & ","
    d.metadata.add (if f.isVararg: "1," else: "0,")
    d.metadata.add $f.upvalues.len & ",(const char*[]){"
    for j in 0 ..< f.upvalues.len: d.metadata.add escape(f.upvalues[j].name,true) & ","
    d.metadata.add "NULL},"
    d.details = ""
    d.fn = i
    d.code = ""
    d.dispatch = ""
    d.frameSize = 0
    layoutLocals(d,t,f.firstParam,f.numParams,0,f.lastLine)
    layoutBlock(d,t,f.body,f.lastLine)
    if d.tracing:
      d.metadata.add $d.frameSize & ",(const LocalInfo[]){" & d.details & "{NULL,0,0,0}},"
      d.metadata.add "(const int[]){" & lineList(lines[i]) & "0}"
    else: d.metadata.add "0,NULL,NULL"
    if d.saveBodies:
      var entry = 0
      let saved = if i == 0: "" else: savedFunction(t,i,entry)
      let first = if i == 0: 0 else: f.firstByte
      let last = if i == 0: source.len else: f.endByte
      d.metadata.add "," & escape(saved,true) & "," & $saved.len & "," & text & "+" & $first & "," & $(last-first) & "," & $entry
    d.metadata.add "},\n"
    d.used = d.frameSize
    d.live = f.numParams
    d.locals = @[]
    d.closers = @[]
    d.peak = d.used+1
    for j in 0 ..< f.numParams:
      bindLocal(d,t,f.firstParam+j,call("arg",$j & " argc.0 argv.0"))
    if d.tracing: emitLine(d,call("debugLocals",$d.frameSize & " " & addrAt(0)))
    # Vararg setup precedes the first instruction visible to a count hook.
    blockCode(d,t,f.body,int32(f.lastLine),true)
    steps(d,int32(f.lastLine))
    if d.closers.len > 0:
      emitLine(d,call("here",$d.unit & " " & $f.lastLine))
      emitLine(d,call("leaveScope","base.0"))
    if d.dispatch.len == 0: d.direct[i] = false
    let frame = "Frame." & id
    bodies.add " (type :" & frame & " . (array (i 64) " & $d.peak & "))\n"
    bodies.add " (proc :body." & id & " (params (param :self.0 . (i 64)) (param :argc.0 . (i 64))" &
      " (param :argv.0 . (ptr (i 64)))) (i 64) (pragmas (exportc \"" & name & "\")) (stmts\n" &
      "  (var :slots.0 . " & frame & " .)\n  (var :base.0 . (i 64) (call scopeDepth.0))\n"
    if d.tracing or isMain(d): bodies.add "  " & call((if isMain(d): "initMain" else: "initLocals"),$d.frameSize & " " & addrAt(0)) & "\n"
    if d.direct[i]:
      bodies.add "  (var :pc.0 . (i 64) " & call("restoreAt",$d.frameSize & " " & addrAt(0)) & ")\n" & d.dispatch
    bodies.add d.code & "  (ret (call none.0))))\n"
    direct.add (if d.direct[i]: "1," else: "0,")
  d.offset += t.functions.len

proc mutableGlobals(t: Tree): bool =
  # The debug library gives access to _ENV as an upvalue.
  if usesName(t,"_G") or usesName(t,"debug") or usesName(t,"require") or usesName(t,"load") or usesName(t,"dofile") or usesName(t,"loadfile"): return true
  for i in 1 ..< t.nodes.len:
    let n = t.nodes[i]
    if n.kind == nAssign:
      var p = n.a
      while p != 0:
        let v = node(t,p)
        if v.kind == nUpval or (v.kind == nIndex and node(t,v.a).kind == nUpval): return true
        p = v.next
  result = false

# Only an error with an explicit caller level needs earlier frames.
# Also retain frames when error escapes through an alias.
proc needsErrorFrames(t: Tree): bool =
  var refs = 0
  for i in 1 ..< t.nodes.len:
    let n = t.nodes[i]
    if n.kind == nIndex and literalKey(t,n.b,"error"): inc refs
    elif n.kind == nCall:
      let callee = node(t,n.a)
      if callee.kind != nIndex or not literalKey(t,callee.b,"error"): continue
      dec refs
      let level = node(t,n.b).next
      if level != 0 and (not isIntLiteral(t,level) or t.literals[int(node(t,level).a)].i > 1): return true
  result = refs != 0

proc mentionsEnv(src: string): bool =
  for i in 3 ..< src.len:
    if src[i] == 'V' and src[i-1] == 'N' and src[i-2] == 'E' and src[i-3] == '_': return true
  result = false

proc imports(api: var NativeApi): string =
  result = ""
  for name in ["start","finish","none","table","badStep","scopeDepth","pollHeap"]: result.add decl(api,name,0)
  for name in ["getcell","cell","integer","asint","loopHook","jumpBack","truth","literal","resultAt","neg","lnot","length","bnot","positiveLimit","forNext","leaveScope","returnClosed"]:
    result.add decl(api,name,1)
  for name in ["add","sub","mul","divide","dynMod","dynIdiv","concat","eq","lt","le","ne","gt","ge",
               "env","pauses","setcell","makeFn","sizedTable","constructed","appendResults","here","atLine","step","power","band","bor","bxor","shiftLeft","shiftRight","deferClose"]: result.add decl(api,name,2)
  for name in ["capture","putraw","forStart","forRemaining"]: result.add decl(api,name,3)
  for name in ["neg","length","bnot"]: result.add decl(api,name & "Named",2)
  for name in ["add","sub","mul","divide","dynMod","dynIdiv","concat","get",
               "power","band","bor","bxor","shiftLeft","shiftRight"]: result.add decl(api,name & "Named",3)
  result.add decl(api,"putNamed",4) & decl(api,"catListNamed",3,1)
  result.add decl(api,"catList",2,1) & decl(api,"appendPrivate",3)
  result.add decl(api,"pauseAt",3,2) & decl(api,"restoreAt",2,1)
  result.add decl(api,"arg",3,2) & decl(api,"invokeNamed",6,2) & decl(api,"tailCall",6,2) & decl(api,"rest",3,2) & decl(api,"give",3,1) &
    decl(api,"invokeAt",7,2) & decl(api,"collect",2,1) & decl(api,"safeCollect",2,1) & decl(api,"initLocals",2,1) & decl(api,"initMain",2,1) & decl(api,"debugLocals",2,1)

proc newDynamic(): Dynamic =
  result = Dynamic(buffers: @[], dispatch: "", metadata: "", details: "", tail: 0, direct: @[], interned: initTable[string, int](), code: "", init: "", reason: "",
    fn: 0, serial: 0, used: 0, peak: 0, constants: 0, live: 0, held: 0, locals: @[], closers: @[], offsets: @[], frameSize: 0, unit: 0, offset: 0, passed: @[], mutableEnv: false, tracing: false, saveBodies: false)

include lengplugin

proc dynamicLeng(source,name: string; error: var string; roots: seq[string]; compiler: string): string =
  var d = newDynamic()
  result = ""
  error = ""
  try:
    var support = Core & "\n" & MathLib & "\n" & Coroutines & "\n" & Strings & "\n" & PackLib & "\n" & Utf8 & "\n" &
      FilesLib & "\n" & OsLib & "\n" & Patterns & "\n" & Memory & "\nstatic Body mainBody(void);\n" & InfoLib & Modules & "\n" & DebugLib & "\n"
    var bodies = ""
    var functions = "static Body bodies[]={"
    var direct = "static int direct[]={"
    var units: seq[SourceUnit] = @[]
    units.add SourceUnit(kind: unitMain,key: "",path: name,source: source)
    var dirs: seq[string] = @[]
    for i in 0 ..< roots.len: dirs.add roots[i]
    dirs.add splitFile(name).dir
    var paths = "static const char *names[]={"
    var modules = ""
    var sourceCases = ""
    var api = NativeApi(fields: "",init: "",wrappers: "")
    let declarations = imports(api)
    let enabled = compiler.len > 0
    d.saveBodies = enabled
    var trace = enabled
    while d.unit < units.len:
      let u = units[d.unit]
      paths.add escape((if u.kind == unitText: chunkId(u.path) else: u.path),true) & ","
      if enabled and u.kind == unitText:
        sourceCases.add "case " & $d.unit & ": return " & cbytes(u.path) & ";\n"
      let fn = "chunk" & $d.offset
      var why = ""
      try:
        let chunk = if u.kind == unitText: u.path else: "@" & u.path
        let lines = functionLines(u.source, chunk, why)
        let t = parse(u.source, chunk, why)
        discover(t,units,dirs)
        let environment = mentionsEnv(u.source) or usesName(t,"_G")
        d.mutableEnv = enabled or d.unit > 0 or environment or mutableGlobals(t)
        if usesName(t,"debug") or usesName(t,"getinfo") or usesName(t,"traceback") or
            usesName(t,"getlocal") or needsErrorFrames(t) or environment or usesName(t,"require") or units.len > 1: trace = true
        d.tracing = trace
        lowerUnit(d,t,lines,u.source,support,functions,direct,bodies)
        if u.kind == unitModule:
          modules.add "bundle(" & cbytes(u.key) & "," & cbytes(u.path) & "," & fn & ");\n"
        elif u.kind != unitMain:
          modules.add "putraw(" & (if u.kind == unitFile: "fileSources," else: "sources,") & cbytes(u.key) & ",chunk(" & fn & ",library));\n"
      except:
        if u.kind == unitMain or why.len == 0:
          error = if d.reason.len == 0: why else: d.reason
          if u.kind != unitMain: error = u.path & ": " & error
          return ""
        if u.kind == unitText:
          let prefix = chunkId(u.path)
          modules.add "putraw(syntaxErrors," & cbytes(u.key) & "," & cbytes(substr(why,prefix.len)) & ");\n"
        elif u.kind == unitFile:
          modules.add "putraw(fileErrors," & cbytes(u.key) & "," & cbytes(why) & ");\n"
        else:
          modules.add "putraw(moduleErrors," & cbytes(u.key) & "," & cbytes(why) & ");\n"
      inc d.unit
    if trace: support = "#define NULA_TRACE_FRAMES 1\n" & support
    else: support = "#define NULA_NO_HOOKS 1\n" & support
    if enabled:
      support = "#define NULA_DYNAMIC_LOAD 1\n" & support
      support.add "static const char compilerPath[]=" & escape(compiler,true) & ";\n"
      support.add "static W originalSource(W i){switch(i){\n" & sourceCases &
        "default: return cat(text(\"@\"),text(chunkName(i)));}}\n"
      support.add apiTypes(api) & JitLib & "\n" & DumpLib & "\n"
    support.add functions & "};\n" & direct & "};\n" & paths & "};\n"
    let pathExpr = if enabled: "i<0?compiledName(i):names[i]" else: "names[i]"
    support.add "static const char *chunkName(W i){return " & pathExpr & ";}\nstatic Body mainBody(void){return bodies[0];}\n"
    support.add "static const FunctionInfo functionInfo[]={" & d.metadata & "};\n"
    let fallback = if enabled: "compiledInfo(fn)" else: "NULL"
    support.add "static const FunctionInfo *bodyInfo(Body fn){for(size_t i=0;i<sizeof bodies/sizeof bodies[0];i++) if(bodies[i]==fn) return functionInfo+i; return " & fallback & ";}\n"
    support.add "static W makeFn(W i,W n){ W f=closure(bodies[i],n); F(f)->direct=direct[i]; return f; }\n"
    support.add PackedLib
    support.add "static W badStep(void){failAt(\"'for' step is zero\");}\n"
    if enabled: support.add apiInit(api)
    support.add "static W start(void){ nconstants=" & $d.constants &
      "; constants=checked(calloc(nconstants+1,sizeof(W)));\n" & libraries() & modules & d.init & "return NIL; }\n"
    result = "(.nif27)\n(stmts\n (emit " & escape(support,false) & ")\n"
    result.add declarations
    result.add bodies & """ (proc :runMain.0 (params (param :count.0 . (i 32)) (param :args.0 . (ptr (ptr (c 8)))))
  (i 64) (pragmas (importc "runMain") (nodecl)) .)
 (proc :main.0 (params (param :count.0 . (i 32)) (param :args.0 . (ptr (ptr (c 8)))))
  (i 32) (pragmas (exportc "main")) (stmts
  (call start.0)
  (call runMain.0 count.0 args.0)
  (call finish.0)
  (ret (conv (i 32) 0)))))
"""
  except:
    error = if d.reason.len > 0: d.reason else: "cannot compile"
    result = ""
