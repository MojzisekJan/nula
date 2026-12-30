# The library `math`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, tables, state, vm, args, texts

const Pi = 3.141592653589793

proc cSin(x: cdouble): cdouble {.importc: "sin", header: "<math.h>".}
proc cCos(x: cdouble): cdouble {.importc: "cos", header: "<math.h>".}
proc cTan(x: cdouble): cdouble {.importc: "tan", header: "<math.h>".}
proc cAsin(x: cdouble): cdouble {.importc: "asin", header: "<math.h>".}
proc cAcos(x: cdouble): cdouble {.importc: "acos", header: "<math.h>".}
proc cAtan2(y, x: cdouble): cdouble {.importc: "atan2", header: "<math.h>".}
proc cSinh(x: cdouble): cdouble {.importc: "sinh", header: "<math.h>".}
proc cCosh(x: cdouble): cdouble {.importc: "cosh", header: "<math.h>".}
proc cTanh(x: cdouble): cdouble {.importc: "tanh", header: "<math.h>".}
proc cSqrt(x: cdouble): cdouble {.importc: "sqrt", header: "<math.h>".}
proc cExp(x: cdouble): cdouble {.importc: "exp", header: "<math.h>".}
proc cLog(x: cdouble): cdouble {.importc: "log", header: "<math.h>".}
proc cLog2(x: cdouble): cdouble {.importc: "log2", header: "<math.h>".}
proc cLog10(x: cdouble): cdouble {.importc: "log10", header: "<math.h>".}
proc cFmod(x, y: cdouble): cdouble {.importc: "fmod", header: "<math.h>".}
proc cTime(t: pointer): clong {.importc: "time", header: "<time.h>".}

proc firstFloat(L: State; base, n: int): cdouble {.raises, inline.} = cdouble(checkFloat(L, base, n, 1))

proc pushFloat(L: State; f: cdouble): int {.raises.} =
  push(L, vFloat(float(f)))
  result = 1

proc mathSin(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cSin(firstFloat(L, base, n)))
proc mathCos(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cCos(firstFloat(L, base, n)))
proc mathTan(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cTan(firstFloat(L, base, n)))
proc mathAsin(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cAsin(firstFloat(L, base, n)))
proc mathAcos(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cAcos(firstFloat(L, base, n)))
proc mathSinh(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cSinh(firstFloat(L, base, n)))
proc mathCosh(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cCosh(firstFloat(L, base, n)))
proc mathTanh(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cTanh(firstFloat(L, base, n)))
proc mathSqrt(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cSqrt(firstFloat(L, base, n)))
proc mathExp(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cExp(firstFloat(L, base, n)))
proc mathLog10(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, cLog10(firstFloat(L, base, n)))
proc mathDeg(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, firstFloat(L, base, n) * (180.0 / Pi))
proc mathRad(L: State; base, n: int): int {.nimcall, raises.} = pushFloat(L, firstFloat(L, base, n) * (Pi / 180.0))

proc isInteger(L: State; base, n, arg: int): bool {.inline.} = arg <= n and argument(L, base, arg).kind == kInt

proc pushRounded(L: State; f: float) {.raises.} =
  ## An integer if it fits.
  var i = 0'i64
  push(L, (if floatToInt(f, i): vInt(i) else: vFloat(f)))

proc ceil(x: float): float {.inline.} = -floor(-x)

proc mathAbs(L: State; base, n: int): int {.nimcall, raises.} =
  if isInteger(L, base, n, 1):
    let i = L.stack[base].i
    push(L, vInt(if i < 0: 0'i64 - i else: i))
  else: push(L, vFloat(abs(checkFloat(L, base, n, 1))))
  result = 1

proc mathAtan(L: State; base, n: int): int {.nimcall, raises.} =
  let y = checkFloat(L, base, n, 1)
  let x = if isAbsent(L, base, n, 2): 1.0 else: checkFloat(L, base, n, 2)
  push(L, vFloat(float(cAtan2(cdouble(y), cdouble(x)))))
  result = 1

proc mathToInteger(L: State; base, n: int): int {.nimcall, raises.} =
  var i = 0'i64
  checkAny(L, base, n, 1)
  push(L, (if toInt(L.stack[base], i): vInt(i) else: vNil()))
  result = 1

proc mathFloor(L: State; base, n: int): int {.nimcall, raises.} =
  if isInteger(L, base, n, 1): push(L, L.stack[base])
  else: pushRounded(L, floor(checkFloat(L, base, n, 1)))
  result = 1

proc mathCeil(L: State; base, n: int): int {.nimcall, raises.} =
  if isInteger(L, base, n, 1): push(L, L.stack[base])
  else: pushRounded(L, ceil(checkFloat(L, base, n, 1)))
  result = 1

proc mathFmod(L: State; base, n: int): int {.nimcall, raises.} =
  if isInteger(L, base, n, 1) and isInteger(L, base, n, 2):
    let d = L.stack[base + 1].i
    if d == 0: argError(L, 2, "zero")
    push(L, vInt(if d == -1: 0'i64 else: L.stack[base].i mod d))
  else:
    let y = checkFloat(L, base, n, 2)
    push(L, vFloat(float(cFmod(cdouble(checkFloat(L, base, n, 1)), cdouble(y)))))
  result = 1

proc mathModf(L: State; base, n: int): int {.nimcall, raises.} =
  if isInteger(L, base, n, 1):
    push(L, L.stack[base])
    push(L, vFloat(0.0))
  else:
    let x = checkFloat(L, base, n, 1)
    let whole = if x < 0.0: ceil(x) else: floor(x)
    pushRounded(L, whole)
    push(L, vFloat(if x == whole: 0.0 else: x - whole))
  result = 2

proc mathUlt(L: State; base, n: int): int {.nimcall, raises.} =
  let a = checkInt(L, base, n, 1)
  push(L, vBool(cast[uint64](a) < cast[uint64](checkInt(L, base, n, 2))))
  result = 1

proc logarithm(x, base: float): float =
  if base == 2.0: float(cLog2(cdouble(x)))
  elif base == 10.0: float(cLog10(cdouble(x)))
  else: float(cLog(cdouble(x)) / cLog(cdouble(base)))

proc mathLog(L: State; base, n: int): int {.nimcall, raises.} =
  let x = checkFloat(L, base, n, 1)
  if isAbsent(L, base, n, 2): push(L, vFloat(float(cLog(cdouble(x)))))
  else: push(L, vFloat(logarithm(x, checkFloat(L, base, n, 2))))
  result = 1

proc mathMin(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  var best = base
  for i in 1 ..< n:
    if isLess(L, L.stack[base + i], L.stack[best]): best = base + i
  push(L, L.stack[best])
  result = 1

proc mathMax(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  var best = base
  for i in 1 ..< n:
    if isLess(L, L.stack[best], L.stack[base + i]): best = base + i
  push(L, L.stack[best])
  result = 1

proc mathType(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  let kind = L.stack[base].kind
  push(L, (if kind == kInt: shortText("integer") elif kind == kFloat: shortText("float") else: vNil()))
  result = 1

proc mathPow(L: State; base, n: int): int {.nimcall, raises.} =
  let x = checkFloat(L, base, n, 1)
  push(L, vFloat(power(x, checkFloat(L, base, n, 2))))
  result = 1

proc mathFrexp(L: State; base, n: int): int {.nimcall, raises.} =
  var m = 0.0
  let e = exponentOf(checkFloat(L, base, n, 1), m)
  push(L, vFloat(m))
  push(L, vInt(e))
  result = 2

proc mathLdexp(L: State; base, n: int): int {.nimcall, raises.} =
  let x = checkFloat(L, base, n, 1)
  let e = max(-10000'i64, min(checkInt(L, base, n, 2), 10000'i64))
  var m = 0.0
  let own = exponentOf(x, m)
  push(L, vFloat(ldexp(m * 2.0, own + int(e) - 1)))
  result = 1

# ---- random numbers: xoshiro256** ----

proc rotate(x: uint64; n: int): uint64 {.inline.} = (x shl n) or (x shr (64 - n))

proc nextRandom(g: Global): uint64 =
  let s0 = g.random[0]
  let s1 = g.random[1]
  let s2 = g.random[2] xor s0
  let s3 = g.random[3] xor s1
  result = rotate(s1 * 5'u64, 7) * 9'u64
  g.random[0] = s0 xor s3
  g.random[1] = s1 xor s2
  g.random[2] = s2 xor (s1 shl 17)
  g.random[3] = rotate(s3, 45)

proc seed(g: Global; a, b: int64) =
  g.random[0] = cast[uint64](a)
  g.random[1] = 0xFF'u64
  g.random[2] = cast[uint64](b)
  g.random[3] = 0'u64
  for i in 1 .. 16: discard nextRandom(g)

proc project(g: Global; random, limit: uint64): uint64 =
  ## Into 0 .. limit: masked with the next power of two, again while it is too large.
  if (limit and (limit + 1'u64)) == 0'u64: return random and limit
  var mask = limit
  for shift in [1, 2, 4, 8, 16, 32]: mask = mask or (mask shr shift)
  result = random and mask
  while result > limit: result = nextRandom(g) and mask

proc mathRandom(L: State; base, n: int): int {.nimcall, raises.} =
  let random = nextRandom(L.g)
  result = 1
  if n == 0:
    push(L, vFloat(float(cast[int64](random shr 11)) * (0.5 / 4503599627370496.0)))
    return
  if n > 2: failNative(L, "wrong number of arguments")
  let low = if n == 1: 1'i64 else: checkInt(L, base, n, 1)
  let high = checkInt(L, base, n, n)
  if n == 1 and high == 0:
    push(L, vInt(cast[int64](random)))
    return
  if low > high: argError(L, 1, "interval is empty")
  let p = project(L.g, random, cast[uint64](high) - cast[uint64](low))
  push(L, vInt(cast[int64](p + cast[uint64](low))))

proc mathRandomSeed(L: State; base, n: int): int {.nimcall, raises.} =
  let a = if n == 0: int64(cTime(nil)) else: checkInt(L, base, n, 1)
  let b = if n == 0: cast[int64](address(vThread(L))) else: optionalInt(L, base, n, 2, 0)
  seed(L.g, a, b)
  push(L, vInt(a))
  push(L, vInt(b))
  result = 2

proc openMath*(L: State) =
  let t = library(L, "math")
  register(t, "abs", mathAbs)
  register(t, "acos", mathAcos)
  register(t, "asin", mathAsin)
  register(t, "atan", mathAtan)
  register(t, "ceil", mathCeil)
  register(t, "cos", mathCos)
  register(t, "deg", mathDeg)
  register(t, "exp", mathExp)
  register(t, "tointeger", mathToInteger)
  register(t, "floor", mathFloor)
  register(t, "fmod", mathFmod)
  register(t, "ult", mathUlt)
  register(t, "log", mathLog)
  register(t, "max", mathMax)
  register(t, "min", mathMin)
  register(t, "modf", mathModf)
  register(t, "rad", mathRad)
  register(t, "sin", mathSin)
  register(t, "sqrt", mathSqrt)
  register(t, "tan", mathTan)
  register(t, "type", mathType)
  register(t, "random", mathRandom)
  register(t, "randomseed", mathRandomSeed)
  # The original has these when it is compiled for compatibility with 5.3, which is its default.
  register(t, "atan2", mathAtan)
  register(t, "cosh", mathCosh)
  register(t, "sinh", mathSinh)
  register(t, "tanh", mathTanh)
  register(t, "pow", mathPow)
  register(t, "frexp", mathFrexp)
  register(t, "ldexp", mathLdexp)
  register(t, "log10", mathLog10)
  setStr(t, "pi", vFloat(Pi))
  setStr(t, "huge", vFloat(1.0 / 0.0))
  setStr(t, "maxinteger", vInt(high(int64)))
  setStr(t, "mininteger", vInt(low(int64)))
  seed(L.g, int64(cTime(nil)), cast[int64](address(vThread(L))))
