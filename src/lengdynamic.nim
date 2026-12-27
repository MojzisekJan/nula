import std/syncio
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
    dispatch: string
    direct, buffers: seq[bool]
    interned: seq[string]
    ids: seq[int]
    fn, serial, used, peak, constants: int
  Arguments = object
    start, count: int
    spread: bool

proc unsupported(d: var Dynamic; n: SynNode; what: string) {.raises, noreturn.} =
  d.reason = "line " & $n.line & ": " & what
  raise Failure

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

proc decl(name: string; arity: int; pointer = -1): string =
  result = " (proc :" & name & ".0 (params"
  for i in 0 ..< arity:
    let ty = if i == pointer: "(ptr (i 64))" else: "(i 64)"
    result.add " (param :arg." & $i & " . " & ty & ")"
  result.add ") (i 64) (pragmas (importc \"" & name & "\") (nodecl)) .)\n"

proc escape(s: string; cLiteral: bool): string =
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

proc constant(d: var Dynamic; init: string): string =
  result = call("literal", $d.constants)
  d.init.add "constants[" & $d.constants & "]=" & init & ";\n"
  inc d.constants

proc strConst(d: var Dynamic; s: string): string =
  for i in 0 ..< d.interned.len:
    if d.interned[i] == s: return call("literal", $d.ids[i])
  d.interned.add s
  d.ids.add d.constants
  result = constant(d, "bytes(" & escape(s, true) & "," & $s.len & ")")

proc envRef(t: Tree; fn, idx: int): bool =
  var f = fn
  var i = idx
  while f > 0:
    let u = t.functions[f].upvalues[i]
    if u.fromLocal: return false
    i = int(u.source)
    f = t.functions[f].parent
  result = i == 0

proc localValue(t: Tree; i: int): string =
  if t.variables[i].captured: call("getcell", slot(i))
  else: slot(i)

proc bindLocal(d: var Dynamic; t: Tree; i: int; x: string) {.raises.} =
  if t.variables[i].attrib == atClose:
    unsupported(d, node(t, 0), "to-be-closed variable")
  assign(d, slot(i), if t.variables[i].captured: call("cell", x) else: x)

proc unpacked(n: SynNode): bool = n.next == 0 and n.kind in {nCall, nMethod, nVararg}
proc testValue(x: string): string = "(neq " & call("truth", x) & " 0)"
proc expr(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.}

proc reserve(d: var Dynamic; n: int): int =
  result = d.used
  d.used += n
  d.peak = max(d.peak, d.used + 1)

proc args(d: var Dynamic; t: Tree; first: int32; depth: int; receiver = ""): Arguments {.raises.} =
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
    let x = expr(d, t, n, depth + 1)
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
  of oMod: "modulo"
  of oIdiv: "idiv"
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
  let a = args(d,t,node(t,id).b,0)
  let label = "resume." & $id
  emitLine(d,call("give",actuals(a)))
  emitLine(d,"(ret " & call("pauseAt",$id & " " & $t.variables.len & " " & addrAt(0)) & ")")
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

proc chain(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.} =
  var cursor = id
  var count = 1
  while count < 16:
    let op = node(t,cursor)
    if op.kind != nBinary or op.op != oConcat: break
    cursor = op.b
    inc count
  let start = reserve(d,count)
  cursor = id
  for j in 0 ..< count:
    let child = if j+1 == count: cursor else: node(t,cursor).a
    let x = expr(d,t,child,depth+j+1)
    assign(d,slot(start+j),x)
    cursor = node(t,cursor).b
  d.used = start
  result = temp(d,call("catList",$count & " " & addrAt(start)))

proc expr(d: var Dynamic; t: Tree; id: int32; depth: int): string {.raises.} =
  let n = node(t, id)
  if depth > 200: unsupported(d, n, "expression nesting limit")
  case n.kind
  of nTrue: result = "6"
  of nFalse: result = "2"
  of nNil: result = "0"
  of nNumber:
    let v = t.literals[int(n.a)]
    if v.kind == kFloat:
      result = constant(d, "box(FLOAT,(W)" & $cast[uint64](v.f) & "ULL)")
    elif v.i < low(int64) div 2 or v.i > high(int64) div 2:
      result = constant(d, "integer((W)" & $cast[uint64](v.i) & "ULL)")
    else: result = $(v.i * 2 + 1)
  of nString: result = strConst(d, t.literals[int(n.a)].s.s)
  of nLocal: result = temp(d, localValue(t, int(n.a)))
  of nUpval:
    if envRef(t, d.fn, int(n.a)): unsupported(d, n, "direct access to _ENV")
    result = temp(d, call("getcell", call("env", "self.0 " & $n.a)))
  of nParen: result = expr(d, t, n.a, depth+1)
  of nAnd, nOr:
    let x = expr(d, t, n.a, depth+1)
    result = temp(d, x)
    var cond = testValue(result)
    if n.kind == nOr: cond = "(not " & cond & ")"
    emitLine(d, "(if (elif " & cond & " (stmts")
    let y = expr(d, t, n.b, depth+1)
    assign(d, result, y)
    emitLine(d, ")))")
  of nUnary, nBinary:
    if n.op == oConcat:
      let left = node(t,n.a)
      let right = node(t,n.b)
      if left.kind == nLocal and d.buffers[int(left.a)]:
        let x = expr(d,t,n.a,depth+1)
        let y = expr(d,t,n.b,depth+1)
        return temp(d,call("appendPrivate",x & " " & y))
      if right.kind == nBinary and right.op == oConcat:
        return chain(d,t,id,depth)
    let op = binaryName(n.op)
    if op.len == 0: unsupported(d, n, "unsupported dynamic operator " & $n.op)
    var a = expr(d, t, n.a, depth+1)
    if n.kind == nBinary:
      let b = expr(d, t, n.b, depth+1)
      a.add " " & b
    result = temp(d, call(op,a))
  of nFunction:
    let f = t.functions[int(n.a)]
    result = temp(d, call("makeFn", $n.a & " " & $f.upvalues.len))
    for j in 0 ..< f.upvalues.len:
      let u = f.upvalues[j]
      if envRef(t, int(n.a), j): continue
      let x = if u.fromLocal: slot(int(u.source)) else: call("env", "self.0 " & $u.source)
      emitLine(d, call("capture", result & " " & $j & " " & x))
  of nTable:
    result = temp(d, call("table"))
    var field = n.a
    var i = 1
    while field != 0:
      let f = node(t, field)
      if f.kind == nPair:
        let k = expr(d, t, f.a, depth+1)
        let v = expr(d, t, f.b, depth+1)
        emitLine(d, call("putraw", result & " " & k & " " & v))
      else:
        let v = expr(d, t, f.a, depth+1)
        if f.next == 0 and unpacked(node(t, f.a)):
          emitLine(d, call("appendResults", result & " " & $i))
        else:
          emitLine(d, call("putraw", result & " " & $(2*i+1) & " " & v))
        inc i
      field = f.next
  of nIndex:
    let base = node(t, n.a)
    if base.kind == nUpval and envRef(t, d.fn, int(base.a)):
      let k = node(t, n.b)
      if k.kind != nString: unsupported(d, n, "dynamic global lookup")
      let name = t.literals[int(k.a)].s.s
      case name
      of "print","type","assert","error","select","tostring","pcall","xpcall","pairs","ipairs","next",
          "setmetatable","math","table","string","io","os","coroutine","utf8": discard
      else: unsupported(d, n, "unsupported global " & name)
      result = constant(d, "lookup(library," & escape(name,true) & ")")
    else:
      let a = expr(d, t, n.a, depth+1)
      let k = expr(d, t, n.b, depth+1)
      result = temp(d, call("get", a & " " & k))
  of nCall, nMethod:
    let candidate = node(t,n.b)
    if candidate.kind == nFunction and candidate.next == 0 and
        (coroutineOp(t,d.fn,n,"wrap") or coroutineOp(t,d.fn,n,"create")):
      let child = int(candidate.a)
      d.direct[child] = resumable(t,child,t.functions[child].body,false,0)
    var fn = expr(d, t, n.a, depth+1)
    var receiver = ""
    if n.kind == nMethod:
      receiver = fn
      let k = strConst(d, t.literals[int(n.c)].s.s)
      fn = temp(d, call("get", receiver & " " & k))
    let a = args(d, t, n.b, depth+1, receiver)
    result = temp(d, call("invoke", fn & " " & actuals(a)))
  of nVararg:
    result = temp(d, call("rest", $t.functions[d.fn].numParams & " argc.0 argv.0"))
  else: unsupported(d, n, "unsupported expression " & $n.kind)

proc poll(d: var Dynamic; t: Tree) =
  if d.fn == 0: emitLine(d, call("collect", $t.variables.len & " " & addrAt(0)))

proc blockCode(d: var Dynamic; t: Tree; first: int32) {.raises.} =
  var id = first
  while id != 0:
    let n = node(t,id)
    case n.kind
    of nLocalStat:
      if d.direct[d.fn] and node(t,n.b).kind == nCall:
        suspend(d,t,n.b)
        for j in 0 ..< int(n.c): bindLocal(d,t,int(n.a)+j,call("resultAt",$j))
      else:
        let a = args(d,t,n.b,0)
        for j in 0 ..< int(n.c): bindLocal(d,t,int(n.a)+j,item(a,j))
    of nLocalFunction:
      let i = int(n.a)
      bindLocal(d,t,i,"0")
      let fn = expr(d,t,n.b,0)
      if t.variables[i].captured: emitLine(d,call("setcell",slot(i) & " " & fn))
      else: assign(d,slot(i),fn)
    of nAssign:
      var targets: seq[string] = @[]
      var p = n.a
      while p != 0:
        let dst = node(t,p)
        case dst.kind
        of nLocal:
          let i = int(dst.a)
          if t.variables[i].captured: targets.add "(call setcell.0 " & slot(i)
          else: targets.add "(asgn " & slot(i)
        of nUpval:
          if envRef(t,d.fn,int(dst.a)): unsupported(d,n,"assignment to _ENV")
          targets.add "(call setcell.0 " & call("env","self.0 " & $dst.a)
        of nIndex:
          let x = expr(d,t,dst.a,0)
          let k = expr(d,t,dst.b,0)
          targets.add "(call put.0 " & x & " " & k
        else: unsupported(d,n,"assignment target")
        p = dst.next
      let a = args(d,t,n.b,0)
      # A __newindex method can itself overwrite the multiple-result area.
      var values: seq[string] = @[]
      for j in 0 ..< targets.len: values.add temp(d,item(a,j))
      var j = targets.len
      while j > 0:
        dec j
        emitLine(d,targets[j] & " " & values[j] & ")")
    of nCallStat:
      if d.direct[d.fn]: suspend(d,t,n.a)
      else: discard expr(d,t,n.a,0)
    of nReturn:
      let a = args(d,t,n.a,0)
      emitLine(d,"(ret " & call("give",actuals(a)) & ")")
    of nIf:
      let cond = expr(d,t,n.a,0)
      emitLine(d,"(if (elif " & testValue(cond) & " (stmts")
      blockCode(d,t,n.b)
      emitLine(d,"))")
      if n.c != 0:
        emitLine(d,"(else (stmts")
        blockCode(d,t,n.c)
        emitLine(d,"))")
      emitLine(d,")")
    of nDo: blockCode(d,t,n.a)
    of nGoto:
      if n.b != 1: unsupported(d,n,"only break is supported")
      emitLine(d,"(jmp " & endLabel(n.a) & ")")
    of nWhile, nRepeat:
      let again = "again." & $id
      let done = endLabel(n.c)
      emitLine(d,"(lab :" & again & ")")
      if n.kind == nWhile:
        let cond = expr(d,t,n.a,0)
        emitLine(d,"(if (elif (not " & testValue(cond) & ") (stmts (jmp " & done & "))))")
        blockCode(d,t,n.b)
      else:
        blockCode(d,t,n.a)
        let cond = expr(d,t,n.b,0)
        emitLine(d,"(if (elif " & testValue(cond) & " (stmts (jmp " & done & "))))")
      poll(d,t)
      emitLine(d,"(jmp " & again & ") (lab :" & done & ")")
    of nForIn:
      let start = int(n.a)
      let a = args(d,t,n.b,0)
      for i in 0 ..< 4: assign(d,slot(start+i),item(a,i))
      let again = "again." & $id
      let done = endLabel(n.d)
      emitLine(d,"(lab :" & again & ")")
      let k = temp(d,call("invoke",slot(start) & " 2 " & addrAt(start+1) & " 0"))
      emitLine(d,"(if (elif (eq " & k & " 0) (stmts (jmp " & done & "))))")
      assign(d,slot(start+2),k)
      for j in 0 ..< int(n.e): bindLocal(d,t,start+4+j,call("resultAt",$j))
      blockCode(d,t,n.c)
      poll(d,t)
      emitLine(d,"(jmp " & again & ") (lab :" & done & ")")
    of nForNum:
      let limit = node(t,n.b).next
      let step = node(t,limit).next
      let a = expr(d,t,n.b,0)
      let b = expr(d,t,limit,0)
      let c = if step == 0: "3" else: expr(d,t,step,0)
      var i, hi, delta: string
      if d.direct[d.fn]:
        i = slot(int(n.a))
        hi = slot(int(n.a)+1)
        delta = slot(int(n.a)+2)
        assign(d,i,call("asint",a))
        assign(d,hi,call("asint",b))
        assign(d,delta,call("asint",c))
      else:
        i = temp(d,call("asint",a))
        hi = temp(d,call("asint",b))
        delta = temp(d,call("asint",c))
      let done = endLabel(n.d)
      emitLine(d,"(if (elif (eq " & delta & " 0) (stmts " & call("badStep") & ")))")
      emitLine(d,"(while (or (and (lt 0 " & delta & ") (le " & i & " " & hi &
        ")) (and (lt " & delta & " 0) (le " & hi & " " & i & "))) (stmts")
      bindLocal(d,t,int(n.a)+3,call("integer",i))
      blockCode(d,t,n.c)
      poll(d,t)
      let next = temp(d,"(add (i 64) " & i & " " & delta & ")")
      emitLine(d,"(if (elif (neq (lt " & next & " " & i & ") (lt " & delta & " 0)) (stmts (jmp " & done & "))))")
      assign(d,i,next)
      emitLine(d,")) (lab :" & done & ")")
    else: unsupported(d,n,"unsupported statement " & $n.kind)
    id = n.next

proc usesName(t: Tree; name: string): bool =
  for i in 0 ..< t.literals.len:
    if t.literals[i].kind == kStr and t.literals[i].s.s == name: return true
  result = false

proc register(t: Tree; dest, name, fn: string): string =
  if usesName(t,name):
    result = "putraw(" & dest & ",text(\"" & name & "\"),closure(d_" & fn & ",0));\n"
  else: result = ""

proc libraries(t: Tree): string =
  result = "library=table(); methods=table(); filemethods=table();\n"
  for name in ["print","type","assert","error","select","tostring","pcall","xpcall","pairs","ipairs","next","setmetatable"]:
    result.add register(t,"library",name,name)
  result.add "W tablib=table(), mathlib=table(); putraw(library,text(\"table\"),tablib); putraw(library,text(\"math\"),mathlib);\n"
  result.add register(t,"mathlib","max","max")
  for name in ["pack","unpack","insert","remove","sort"]:
    result.add register(t,"tablib",name,name)
  result.add "putraw(library,text(\"string\"),methods);\n"
  result.add register(t,"tablib","concat","join")
  for name in ["byte","char","sub","rep","reverse","upper","format","find","gmatch","gsub"]:
    result.add register(t,"methods",name,name)
  if usesName(t,"coroutine"):
    result.add "W co=table(); putraw(library,text(\"coroutine\"),co);\n"
    for name in ["wrap","create","resume","yield"]: result.add register(t,"co",name,name)
  if usesName(t,"utf8"):
    result.add "W utf=table(); putraw(library,text(\"utf8\"),utf);\n"
    result.add register(t,"utf","len","ulen")
    result.add register(t,"utf","char","uchar")
    for name in ["codes","offset","codepoint"]: result.add register(t,"utf",name,name)
    result.add "putraw(utf,text(\"charpattern\"),bytes(charpattern,sizeof(charpattern)-1));\n"
  if usesName(t,"io") or usesName(t,"os"):
    result.add "W io=table(), os=table(); putraw(library,text(\"io\"),io); putraw(library,text(\"os\"),os);\n"
    result.add register(t,"os","tmpname","tmpname")
    result.add register(t,"os","remove","unlink")
    for name in ["open","lines"]: result.add register(t,"io",name,name)
    for name in ["read","write","lines","seek","close"]: result.add register(t,"filemethods",name,name)

proc dynamicLeng(t: Tree; error: var string): string =
  var d = Dynamic(buffers: privateBuffers(t), dispatch: "", direct: newSeq[bool](t.functions.len), interned: @[], ids: @[], code: "", init: "", reason: "", fn: 0, serial: 0, used: 0, peak: 0, constants: 0)
  result = ""
  try:
    var support = Core & "\n" & Coroutines & "\n" & Strings & "\n" & Utf8 & "\n" &
      FilesLib & "\n" & Patterns & "\n" & Memory & "\n"
    var bodies = ""
    var functions = "static Body bodies[]={"
    for i in 0 ..< t.functions.len:
      let f = t.functions[i]
      let name = "chunk" & $i
      support.add "W " & name & "(W,W,W*);\n"
      functions.add name & ","
      d.fn = i
      d.code = ""
      d.dispatch = ""
      d.used = t.variables.len
      d.peak = d.used+1
      for j in 0 ..< f.numParams:
        bindLocal(d,t,f.firstParam+j,call("arg",$j & " argc.0 argv.0"))
      blockCode(d,t,f.body)
      let frame = "Frame." & $i
      bodies.add " (type :" & frame & " . (array (i 64) " & $d.peak & "))\n"
      bodies.add " (proc :body." & $i & " (params (param :self.0 . (i 64)) (param :argc.0 . (i 64))" &
        " (param :argv.0 . (ptr (i 64)))) (i 64) (pragmas (exportc \"" & name & "\")) (stmts\n" &
        "  (var :slots.0 . " & frame & " .)\n"
      if i == 0: bodies.add "  " & call("initLocals",$t.variables.len & " " & addrAt(0)) & "\n"
      if d.direct[i]:
        bodies.add "  (var :pc.0 . (i 64) " & call("restoreAt",$t.variables.len & " " & addrAt(0)) & ")\n" & d.dispatch
      bodies.add d.code & "  (ret (call none.0))))\n"
    support.add functions & "};\nstatic int direct[]={"
    for i in 0 ..< d.direct.len:
      support.add (if d.direct[i]: "1," else: "0,")
    support.add "};\nstatic W makeFn(W i,W n){ W f=closure(bodies[i],n); F(f)->direct=direct[i]; return f; }\n"
    support.add "static W badStep(void){fail(\"zero loop step\");}\n"
    support.add "static W start(void){ nconstants=" & $d.constants &
      "; constants=checked(calloc(nconstants+1,sizeof(W)));\n" & libraries(t) & d.init & "return NIL; }\n"
    result = "(.nif27)\n(stmts\n (emit " & escape(support,false) & ")\n"
    for name in ["start","finish","none","table","badStep"]: result.add decl(name,0)
    for name in ["getcell","cell","integer","asint","truth","literal","resultAt","neg","lnot","length"]:
      result.add decl(name,1)
    for name in ["add","sub","mul","divide","modulo","idiv","concat","eq","lt","le","ne","gt","ge",
                 "env","setcell","makeFn","get","appendResults"]: result.add decl(name,2)
    for name in ["capture","put","putraw"]: result.add decl(name,3)
    result.add decl("catList",2,1) & decl("appendPrivate",2)
    result.add decl("pauseAt",3,2) & decl("restoreAt",2,1)
    result.add decl("arg",3,2) & decl("invoke",4,2) & decl("rest",3,2) & decl("give",3,1) &
      decl("collect",2,1) & decl("initLocals",2,1)
    result.add bodies & """ (proc :main.0 (params) (i 32) (pragmas (exportc "main")) (stmts
  (call start.0)
  (call body.0 0 0 (nil))
  (call finish.0)
  (ret (conv (i 32) 0)))))
"""
  except:
    error = d.reason
    result = ""
