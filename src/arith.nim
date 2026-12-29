# Operations on values that call no function. A result `false` means that a metamethod is needed.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, opcodes, tables, state, bytes

proc isBitwise(op: Op): bool = op >= opBand and op <= opShr

proc arithError*(L: State; op: Op; a, b: Value; ra, rb: int) {.raises, noreturn.} =
  if isBitwise(op):
    var i = 0'i64
    if isNumber(a) and isNumber(b): integerError(L, (if toInt(a, i): rb else: ra))
    if isNumber(a): typeError(L, b, rb, "perform bitwise operation on")
    typeError(L, a, ra, "perform bitwise operation on")
  if isNumber(a): typeError(L, b, rb, "perform arithmetic on")
  typeError(L, a, ra, "perform arithmetic on")

proc bitwise*(op: Op; a, b: int64): int64 =
  case op
  of opBand: a and b
  of opBor: a or b
  of opBxor: a xor b
  of opShl: shiftLeft(a, b)
  else: (if b == low(int64): 0'i64 else: shiftLeft(a, 0'i64 - b))

proc integerArith(L: State; op: Op; a, b: int64): int64 {.raises.} =
  case op
  of opAdd: result = a + b
  of opSub: result = a - b
  of opMul: result = a * b
  of opMod:
    if b == 0: fail(L, "attempt to perform 'n%0'")
    result = floorMod(a, b)
  else:
    if b == 0: fail(L, "attempt to divide by zero")
    result = floorDiv(a, b)

proc floatArith*(op: Op; a, b: float): float {.noinline.} =
  case op
  of opAdd: a + b
  of opSub: a - b
  of opMul: a * b
  of opMod: floorMod(a, b)
  of opPow: power(a, b)
  of opDiv: a / b
  else: floor(a / b)

proc tryArith*(L: State; op: Op; a, b: Value; r: var Value): bool {.raises.} =
  if isBitwise(op):
    var x = 0'i64
    var y = 0'i64
    if not (isNumber(a) and isNumber(b) and toInt(a, x) and toInt(b, y)): return false
    r = vInt(bitwise(op, x, y))
    return true
  if not (isNumber(a) and isNumber(b)): return false
  if a.kind == kInt and b.kind == kInt and op != opDiv and op != opPow:
    r = vInt(integerArith(L, op, a.i, b.i))
  else:
    let x = if a.kind == kInt: float(a.i) else: a.f
    let y = if b.kind == kInt: float(b.i) else: b.f
    r = vFloat(floatArith(op, x, y))
  result = true

proc tryUnary*(op: Op; v: Value; r: var Value): bool =
  ## Minus and bitwise not.
  if op == opUnm:
    result = isNumber(v)
    if result: r = if v.kind == kInt: vInt(0'i64 - v.i) else: vFloat(-v.f)
  else:
    var i = 0'i64
    result = isNumber(v) and toInt(v, i)
    if result: r = vInt(not i)

proc unaryError*(L: State; op: Op; v: Value; reg: int) {.raises, noreturn.} =
  if op == opUnm:
    typeError(L, v, reg, "perform arithmetic on")
  if isNumber(v): integerError(L, reg)
  typeError(L, v, reg, "perform bitwise operation on")

proc orderError*(L: State; a, b: Value) {.raises, noreturn.} =
  let x = typeNameOf(L, a)
  let y = typeNameOf(L, b)
  if x == y: fail(L, "attempt to compare two " & x & " values")
  fail(L, "attempt to compare " & x & " with " & y)

proc tryOrder*(a, b: Value; strict: bool; r: var bool): bool =
  ## a < b or a <= b
  if isNumber(a) and isNumber(b): r = if strict: lessNumber(a, b) else: lessEqNumber(a, b)
  elif a.kind == kStr and b.kind == kStr: r = if strict: a.s.s < b.s.s else: a.s.s <= b.s.s
  else: return false
  result = true

proc canConcat*(v: Value): bool {.inline.} = v.kind == kStr or isNumber(v)

const NumberText = 32           ## room for a number

proc joinedSize*(values: ptr UncheckedArray[Value]; first, count: int): int =
  ## At least the length of the result. All of them are strings or numbers.
  result = 0
  for i in first ..< first + count: result = result + (if values[i].kind == kStr: values[i].s.s.len else: NumberText)

proc intSize*(i: int64): int =
  ## The length of the text.
  var u = cast[uint64](i)
  result = 1
  if i < 0:
    u = 0'u64 - u
    result = 2
  while u >= 1000'u64:
    u = u div 1000'u64
    result = result + 3
  if u >= 100'u64: result = result + 2
  elif u >= 10'u64: result = result + 1

proc writeInt(to: ptr UncheckedArray[char]; i: int64; size: int) =
  ## Writes all `size` characters, the last one first.
  var u = cast[uint64](i)
  if i < 0:
    u = 0'u64 - u
    to[0] = '-'
  var at = size
  while true:
    dec at
    to[at] = char(48 + int(u mod 10'u64))
    u = u div 10'u64
    if u == 0'u64: break

proc textsSize*(values: ptr UncheckedArray[Value]; count: int): int =
  ## The length of the joined text, -1 if not all are strings or integers.
  result = 0
  for i in 0 ..< count:
    if values[i].kind == kStr: result = result + values[i].s.s.len
    elif values[i].kind == kInt: result = result + intSize(values[i].i)
    else: return -1

proc joinedTexts*(values: ptr UncheckedArray[Value]; count, size: int): Value =
  var text = newText(size)
  let to = beginStore(text, size)
  var at = 0
  for i in 0 ..< count:
    if values[i].kind == kStr:
      let n = values[i].s.s.len
      copyMem(addr to[at], readRawData(values[i].s.s), n)
      at = at + n
    else:
      let n = intSize(values[i].i)
      writeInt(cast[ptr UncheckedArray[char]](addr to[at]), values[i].i, n)
      at = at + n
  endStore(text)
  result = vStr(text)

proc joined*(values: ptr UncheckedArray[Value]; first, count, size: int): Value =
  let from0 = cast[ptr UncheckedArray[Value]](addr values[first])
  let exact = textsSize(from0, count)
  if exact >= 0: return joinedTexts(from0, count, exact)
  # The result gets a block of its exact size if the texts fit in the local one.
  const Short = 512
  var local {.noinit.}: array[Short, char]
  var text = ""
  if size > Short: text = newText(size)
  let to = if size > Short: beginStore(text, size) else: cast[ptr UncheckedArray[char]](addr local[0])
  var at = 0
  for i in 0 ..< count:
    let place = cast[ptr UncheckedArray[char]](addr to[at])
    if from0[i].kind == kStr:
      let n = from0[i].s.s.len
      copyMem(place, readRawData(from0[i].s.s), n)
      at = at + n
    elif from0[i].kind == kInt:
      let n = intSize(from0[i].i)
      writeInt(place, from0[i].i, n)
      at = at + n
    else: at = at + writeFloat(place, from0[i].f)
  if size <= Short: return vStr(textFrom(cast[Text](to), at))
  endStore(text)
  text.shrink at
  result = vStr(text)
