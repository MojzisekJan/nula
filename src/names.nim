# Names for error messages: which variable or field a register comes from. As in the original this is found out from the
# instructions when an error happens, so a program without errors does not pay for it.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, opcodes

type Name* = object
  kind*: string           ## "local", "global", "field", "upvalue", "constant", "method" or empty
  name*: string

proc localName(p: Proto; reg, pc: int): string =
  for i in 0 ..< p.locVars.len:
    let v {.cursor.} = p.locVars[i]
    if v.reg == reg and v.startPc <= pc and pc < v.endPc: return v.name
  result = ""

proc writesA(op: Op): bool =
  op in {opMove, opLoadI, opLoadK, opLoadFalse, opLoadTrue, opGetUpval, opNewCell, opGetCell, opGetTabUp, opGetTable,
         opGetInt, opGetField, opNewTable, opClosure, opVararg, opForPrep, opForLoop, opConcat} or
    (op >= opAdd and op <= opLen)

proc changes(i: Ins; reg: int): bool =
  let a = int(i.a)
  case i.op
  of opLoadNil: a <= reg and reg <= a + int(i.b)
  of opTforCall: reg >= a + 4
  of opCall, opTailCall: reg >= a
  of opSelf: reg == a or reg == a + 1
  else: writesA(i.op) and reg == a

proc isJump(op: Op): bool = op == opJmp or op == opTest or (op >= opEq and op <= opNotGeK)

proc setter(p: Proto; last, reg: int): int =
  ## The last instruction before `last` that surely wrote the register, or -1.
  result = -1
  var target = 0                  # code before it runs only sometimes
  for pc in 0 ..< last:
    let i = p.code[pc]
    if isJump(i.op):
      let dest = pc + 1 + int(i.b)
      if dest <= last and dest > target: target = dest
    elif changes(i, reg): result = if pc < target: -1 else: pc

proc constantName(p: Proto; k: int): Name =
  let v = p.k[k]
  if v.kind == kStr: Name(kind: "constant", name: v.s.s) else: Name(kind: "", name: "?")

proc basicName(p: Proto; pc: var int; reg: int): Name =
  let local = localName(p, reg, pc)
  if local.len > 0: return Name(kind: "local", name: local)
  pc = setter(p, pc, reg)
  if pc >= 0:
    let i = p.code[pc]
    case i.op
    of opMove:
      if int(i.b) < int(i.a): return basicName(p, pc, int(i.b))
    of opGetCell:
      let cell = localName(p, int(i.b), pc)
      if cell.len > 0: return Name(kind: "local", name: cell)
    of opGetUpval: return Name(kind: "upvalue", name: p.upvals[int(i.b)].name)
    of opLoadK: return constantName(p, int(i.b))
    else: discard
  result = Name(kind: "", name: "")

proc fieldKind(isEnv: bool): string = (if isEnv: "global" else: "field")

proc isEnvRegister(p: Proto; pc, reg: int): bool =
  var at = pc
  let n = basicName(p, at, reg)
  result = n.name == "_ENV" and (n.kind == "local" or n.kind == "upvalue")

proc registerName*(p: Proto; last, reg: int): Name =
  ## The name of the value that instruction `last` finds in the register.
  var pc = last
  result = basicName(p, pc, reg)
  if result.kind.len > 0 or pc < 0: return
  let i = p.code[pc]
  case i.op
  of opGetTabUp:
    result = Name(kind: fieldKind(p.upvals[int(i.sourceB)].name == "_ENV"), name: constantName(p, int(i.c)).name)
  of opGetField:
    result = Name(kind: fieldKind(isEnvRegister(p, pc, int(i.sourceB))), name: constantName(p, int(i.c)).name)
  of opGetTable:
    var at = pc
    let key = basicName(p, at, int(i.c))
    let name = if key.kind == "constant": key.name else: "?"
    result = Name(kind: fieldKind(isEnvRegister(p, pc, int(i.b))), name: name)
  of opGetInt: result = Name(kind: "field", name: (if i.c <= 255'u16: "integer index" else: "?"))
  of opSelf: result = Name(kind: "method", name: constantName(p, int(i.c)).name)
  else: discard

const arithNames: array[12, string] =
  ["add", "sub", "mul", "mod", "pow", "div", "idiv", "band", "bor", "bxor", "shl", "shr"]

proc eventOf(i: Ins): string =
  ## The metamethod that an instruction calls.
  case i.op
  of opGetTabUp, opGetTable, opGetInt, opGetField, opSelf: "index"
  of opSetTabUp, opSetTable, opSetInt, opSetField: "newindex"
  of opUnm: "unm"
  of opBnot: "bnot"
  of opLen: "len"
  of opConcat: "concat"
  of opEq, opNe, opEqK, opNeK: "eq"
  of opLt, opNotLt, opLtK, opNotLtK, opGtK, opNotGtK: "lt"
  of opLe, opNotLe, opLeK, opNotLeK, opGeK, opNotGeK: "le"
  of opClose, opReturn: "close"
  else:
    if i.op >= opAdd and i.op <= opShr: arithNames[ord(i.op) - ord(opAdd)]
    elif i.op >= opAddK and i.op <= opShrK: arithNames[ord(i.op) - ord(opAddK)]
    else: ""

proc calledName*(p: Proto; pc: int): Name =
  ## The name of the function that instruction `pc` calls.
  let i = p.code[pc]
  case i.op
  of opCall, opTailCall: registerName(p, pc, int(i.a))
  of opTforCall: Name(kind: "for iterator", name: "for iterator")
  else:
    let e = eventOf(i)
    Name(kind: (if e.len > 0: "metamethod" else: ""), name: e)

proc describe*(n: Name): string =
  ## A constant only up to its first zero byte, as in the original.
  if n.kind.len == 0: return ""
  var size = 0
  while size < n.name.len and n.name[size] != '\0': inc size
  result = " (" & n.kind & " '" & n.name.substr(0, size - 1) & "')"
