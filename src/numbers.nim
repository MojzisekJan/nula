# The rules of Lua for numbers: conversions, arithmetic, comparison and text.
#
# Text and floats are converted by `snprintf` and `strtod`, as in the original, so both programs print the same digits.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, chars

{.passL: "-lm".}

proc cSnprintf(buf: ptr char; n: csize_t; fmt: cstring): cint {.importc: "snprintf", header: "<stdio.h>", varargs.}
proc cStrtod(s: cstring; rest: ptr cstring): cdouble {.importc: "strtod", header: "<stdlib.h>".}
proc cFloor(x: cdouble): cdouble {.importc: "floor", header: "<math.h>".}
proc cPow(x, y: cdouble): cdouble {.importc: "pow", header: "<math.h>".}
proc cFmod(x, y: cdouble): cdouble {.importc: "fmod", header: "<math.h>".}

type Lconv {.importc: "struct lconv", header: "<locale.h>".} = object
  decimal_point: cstring

proc cLocaleconv(): ptr Lconv {.importc: "localeconv", header: "<locale.h>".}

proc decimalPoint*(): char =
  ## The one of the present locale, `snprintf` and `strtod` use it.
  when defined(lengi): result = '.'
  else: result = cLocaleconv().decimal_point[0]

const TwoPow63 = 9223372036854775808.0

proc floor*(x: float): float {.inline.} = float(cFloor(cdouble(x)))

proc floatToInt*(f: float; i: var int64): bool {.inline.} =
  ## Exact conversion, false if `f` has a fraction or is out of range.
  if f >= -TwoPow63 and f < TwoPow63:
    i = int64(f)
    result = float(i) == f
  else:
    result = false

type Rounding* = enum rExact, rFloor, rCeil

proc floatToInt*(f: float; i: var int64; mode: Rounding): bool =
  var g = floor(f)
  if g != f:
    case mode
    of rExact: return false
    of rFloor: discard
    of rCeil: g = g + 1.0
  result = floatToInt(g, i)

# ---- arithmetic ----

proc floorDiv*(a, b: int64): int64 {.inline.} =
  ## `b` is not 0.
  if b == -1: return 0'i64 - a      # the lowest integer wraps around
  result = a div b
  if (a xor b) < 0 and result * b != a: dec result

proc floorMod*(a, b: int64): int64 {.inline.} =
  ## `b` is not 0.
  if b == -1: return 0
  result = a mod b
  if result != 0 and (result xor b) < 0: result = result + b

proc floorMod*(a, b: float): float =
  result = float(cFmod(cdouble(a), cdouble(b)))
  if (if result > 0.0: b < 0.0 else: result < 0.0 and b > 0.0): result = result + b

proc power*(a, b: float): float {.inline.} =
  if b == 2.0: a * a else: float(cPow(cdouble(a), cdouble(b)))

proc shiftLeft*(a, n: int64): int64 {.inline.} =
  ## Logical shift, to the right for negative `n`.
  if n <= -64 or n >= 64: 0'i64
  elif n >= 0: cast[int64](cast[uint64](a) shl uint64(n))
  else: cast[int64](cast[uint64](a) shr uint64(0'i64 - n))

proc shiftRight*(a, n: int64): int64 {.inline.} =
  if n <= -64 or n >= 64: 0'i64
  elif n >= 0: cast[int64](cast[uint64](a) shr uint64(n))
  else: cast[int64](cast[uint64](a) shl uint64(0'i64 - n))

# ---- comparison of integers with floats, exact for all values ----

const MaxExact = 9007199254740992'i64   # 2^53

proc isExact(i: int64): bool {.inline.} = i >= -MaxExact and i <= MaxExact

proc lessIF*(i: int64; f: float): bool =
  if isExact(i): return float(i) < f
  var n = 0'i64
  if floatToInt(f, n, rCeil): i < n
  else: f > 0.0

proc lessEqIF*(i: int64; f: float): bool =
  if isExact(i): return float(i) <= f
  var n = 0'i64
  if floatToInt(f, n, rFloor): i <= n
  else: f > 0.0

proc lessFI*(f: float; i: int64): bool =
  if isExact(i): return f < float(i)
  var n = 0'i64
  if floatToInt(f, n, rFloor): n < i
  else: f < 0.0

proc lessEqFI*(f: float; i: int64): bool =
  if isExact(i): return f <= float(i)
  var n = 0'i64
  if floatToInt(f, n, rCeil): n <= i
  else: f < 0.0

proc lessNumber*(a, b: Value): bool =
  ## Both values are numbers.
  if a.kind == kInt:
    if b.kind == kInt: a.i < b.i else: lessIF(a.i, b.f)
  elif b.kind == kInt: lessFI(a.f, b.i)
  else: a.f < b.f

proc lessEqNumber*(a, b: Value): bool =
  if a.kind == kInt:
    if b.kind == kInt: a.i <= b.i else: lessEqIF(a.i, b.f)
  elif b.kind == kInt: lessEqFI(a.f, b.i)
  else: a.f <= b.f

# ---- text to number ----

proc skipSpace(s: string; i: var int) =
  while i < s.len and isSpace(s[i]): inc i

proc parseSign(s: string; i: var int): bool =
  result = false
  if i < s.len and (s[i] == '-' or s[i] == '+'):
    result = s[i] == '-'
    inc i

proc isHexPrefix(s: string; i: int): bool =
  i + 1 < s.len and s[i] == '0' and (s[i + 1] == 'x' or s[i + 1] == 'X')

proc parseInteger(s: string; r: var int64): bool =
  var i = 0
  var a = 0'u64
  var digits = 0
  skipSpace s, i
  let neg = parseSign(s, i)
  if isHexPrefix(s, i):
    i = i + 2
    while i < s.len and isHexDigit(s[i]):
      a = a * 16'u64 + uint64(hexValue(s[i]))   # wraps around
      inc i
      inc digits
  else:
    const limit = 922337203685477580'u64
    while i < s.len and isDigit(s[i]):
      let d = uint64(ord(s[i]) - ord('0'))
      if a >= limit and (a > limit or d > (if neg: 8'u64 else: 7'u64)): return false
      a = a * 10'u64 + d
      inc i
      inc digits
  skipSpace s, i
  result = digits > 0 and i == s.len
  if result: r = cast[int64](if neg: 0'u64 - a else: a)

proc ldexp*(x: float; e: int): float =
  ## `x` is 0 or at least 1, so the first step is exact and only the last one rounds.
  result = x
  var n = min(max(e, -3000), 3000)
  if n < -1000:
    result = result * power(2.0, -1000.0)
    n = n + 1000
  elif n > 1000:
    result = result * power(2.0, 1000.0)
    n = n - 1000
  if result != 0.0: result = result * power(2.0, float(n))

proc parseHexFloat(s: string; r: var float): bool =
  var i = 0
  var x = 0.0
  var sig = 0
  var zeros = 0
  var e = 0
  var dot = false
  skipSpace s, i
  let neg = parseSign(s, i)
  if not isHexPrefix(s, i): return false
  i = i + 2
  while i < s.len:
    let c = s[i]
    if c == '.':
      if dot: break
      dot = true
    elif isHexDigit(c):
      if sig == 0 and c == '0': inc zeros
      else:
        inc sig
        if sig <= 30: x = x * 16.0 + float(hexValue(c))
        else: inc e
      if dot: dec e
    else: break
    inc i
  if zeros + sig == 0: return false
  e = e * 4
  if i < s.len and (s[i] == 'p' or s[i] == 'P'):
    inc i
    let negExp = parseSign(s, i)
    if i >= s.len or not isDigit(s[i]): return false
    var n = 0
    while i < s.len and isDigit(s[i]):
      if n < 100_000_000: n = n * 10 + ord(s[i]) - ord('0')
      inc i
    e = e + (if negExp: -n else: n)
  skipSpace s, i
  if i != s.len: return false
  x = ldexp(x, e)
  r = if neg: -x else: x
  result = true

proc makePowersOfTen(): array[23, float] =
  ## Exact as floats.
  result = default(array[23, float])
  result[0] = 1.0
  for i in 1 .. 22: result[i] = result[i - 1] * 10.0

let powersOfTen = makePowersOfTen()

proc parseDecimal(s: string; r: var float): bool =
  ## Accepts what `strtod` does in the C locale, apart from infinities, NaN and hexadecimal numbers.
  var i = 0
  var digits = 0
  skipSpace s, i
  let start = i
  var mantissa = 0'u64                  # of numbers with up to 15 digits
  var decimals = 0
  let isNegative = parseSign(s, i)
  while i < s.len and isDigit(s[i]):
    if digits < 15: mantissa = mantissa * 10'u64 + uint64(ord(s[i]) - ord('0'))
    inc i
    inc digits
  if i < s.len and s[i] == '.':
    inc i
    while i < s.len and isDigit(s[i]):
      if digits < 15: mantissa = mantissa * 10'u64 + uint64(ord(s[i]) - ord('0'))
      inc i
      inc digits
      inc decimals
  if digits == 0: return false
  var hasExponent = false
  if i < s.len and (s[i] == 'e' or s[i] == 'E'):
    hasExponent = true
    inc i
    discard parseSign(s, i)
    if i >= s.len or not isDigit(s[i]): return false
    while i < s.len and isDigit(s[i]): inc i
  let stop = i
  skipSpace s, i
  if i != s.len: return false
  if digits <= 15 and not hasExponent:
    # Both are exact, so the division rounds as `strtod` does.
    let x = float(int64(mantissa)) / powersOfTen[decimals]
    r = if isNegative: -x else: x
    return true
  var text = substr(s, start, stop - 1)
  let point = decimalPoint()
  if point != '.':
    for k in 0 ..< text.len:
      if text[k] == '.': text[k] = point
  r = float(cStrtod(toCString(text), nil))
  result = true

proc parseNumber*(s: string; r: var Value): bool =
  ## Converts a numeral with optional spaces around it.
  var i = 0'i64
  var f = 0.0
  if parseInteger(s, i): r = vInt(i)
  elif parseDecimal(s, f) or parseHexFloat(s, f): r = vFloat(f)
  else:
    # With another locale both its decimal point and the dot are right.
    let point = decimalPoint()
    if point == '.': return false
    var text = s
    var found = false
    for k in 0 ..< text.len:
      if text[k] == '.': return false
      if text[k] == point and not found:
        found = true
        text[k] = '.'
    if not found or not (parseDecimal(text, f) or parseHexFloat(text, f)): return false
    r = vFloat(f)
  result = true

# ---- number to text ----

proc writeFloat*(to: ptr UncheckedArray[char]; f: float): int =
  ## The text of `f`, at most 31 characters. Its length is returned.
  result = int(cSnprintf(addr to[0], csize_t(32), cstring"%.14g", cdouble(f)))
  for i in 0 ..< result:
    if to[i] != '-' and not isDigit(to[i]): return
  to[result] = decimalPoint()
  to[result + 1] = '0'
  result = result + 2

proc formatFloat*(f: float; format: cstring): string =
  var buf {.noinit.}: array[128, char]
  let n = cSnprintf(addr buf[0], csize_t(128), format, cdouble(f))
  result = newStringOfCap(int(n))
  for i in 0 ..< min(int(n), 127): result.add buf[i]

proc floatToText*(f: float): string =
  var buf {.noinit.}: array[32, char]
  let n = writeFloat(cast[ptr UncheckedArray[char]](addr buf[0]), f)
  result = newStringOfCap(n)
  for i in 0 ..< n: result.add buf[i]

proc numberToText*(v: Value): string =
  if v.kind == kInt: $v.i else: floatToText(v.f)

# ---- conversions of values ----

proc toNumber*(v: Value; r: var Value): bool =
  ## Also converts strings.
  case v.kind
  of kInt, kFloat:
    r = v
    result = true
  of kStr: result = parseNumber(v.s.s, r)
  else: result = false

proc toFloat*(v: Value; f: var float): bool =
  if v.kind == kFloat: f = v.f
  elif v.kind == kInt: f = float(v.i)
  elif v.kind == kStr:
    var n = vNil()
    if not parseNumber(v.s.s, n): return false
    f = if n.kind == kInt: float(n.i) else: n.f
  else: return false
  result = true

proc toInt*(v: Value; i: var int64; mode = rExact): bool =
  if v.kind == kInt:
    i = v.i
    result = true
  elif v.kind == kFloat: result = floatToInt(v.f, i, mode)
  elif v.kind == kStr:
    var n = vNil()
    result = parseNumber(v.s.s, n) and toInt(n, i, mode)
  else: result = false

proc exponentOf*(x: float; mantissa: var float): int =
  ## x = mantissa * 2^result, 0.5 <= |mantissa| < 1. The exponent is in bits 52 to 62.
  mantissa = x
  if x == 0.0 or x != x or x == 1.0 / 0.0 or x == -1.0 / 0.0: return 0
  var bits = 0'i64
  copyMem(addr bits, addr mantissa, 8)
  result = 0
  if (bits shr 52 and 2047'i64) == 0:              # a very small number without the leading bit
    mantissa = x * 18446744073709551616.0
    copyMem(addr bits, addr mantissa, 8)
    result = -64
  result = result + int(bits shr 52 and 2047'i64) - 1022
  bits = (bits and not (2047'i64 shl 52)) or (1022'i64 shl 52)
  copyMem(addr mantissa, addr bits, 8)
