# The library `utf8`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, tables, state, args, lexer, bytes

const
  MaxUnicode = 0x10FFFF'i64
  MaxCode = 0x7FFFFFFF'i64
  Invalid = "invalid UTF-8 code"

proc position(i: int64; len: int): int64 =
  ## Negative positions count from the end.
  if i >= 0: i
  elif i < -int64(len): 0'i64
  else: int64(len) + i + 1

type View = object
  ## A string that the stack keeps alive.
  p: Text
  len: int

proc checkView(L: State; base, n, arg: int): View {.raises.} =
  let s = checkStr(L, base, n, arg)
  result = View(p: readRawData(s.s), len: s.s.len)

proc isContinuation(s: View; i: int): bool {.inline.} = i < s.len and (ord(s.p[i]) and 0xC0) == 0x80

proc smallest(continuation: int): int64 =
  ## The smallest code that needs so many bytes after the first one.
  case continuation
  of 0: MaxCode + 1
  of 1: 0x80'i64
  of 2: 0x800'i64
  of 3: 0x10000'i64
  of 4: 0x200000'i64
  else: 0x4000000'i64

proc decode(s: View; at: int; code: var int64; isLax: bool): int =
  ## The place behind the character at `at`, or -1 if it is not valid.
  var c = ord(s.p[at])
  if c < 0x80:
    code = int64(c)
    return at + 1
  if c >= 0xFE: return -1
  var count = 0
  var r = 0'i64
  while (c and 0x40) != 0:
    inc count
    if not isContinuation(s, at + count): return -1
    r = (r shl 6) or int64(ord(s.p[at + count]) and 0x3F)
    c = c shl 1
  r = r or (int64(c and 0x7F) shl (count * 5))
  if r > MaxCode or r < smallest(count): return -1
  if not isLax and (r > MaxUnicode or (r >= 0xD800'i64 and r <= 0xDFFF'i64)): return -1
  code = r
  result = at + count + 1

proc utfLen(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkView(L, base, n, 1)
  let first = position(optionalInt(L, base, n, 2, 1), s.len) - 1
  let last = position(optionalInt(L, base, n, 3, -1), s.len) - 1
  let isLax = truthy(optional(L, base, n, 4))
  if first < 0 or first > int64(s.len): argError(L, 2, "initial position out of bounds")
  if last >= int64(s.len): argError(L, 3, "final position out of bounds")
  var at = int(first)
  var count = 0
  var code = 0'i64
  while int64(at) <= last:
    let next = decode(s, at, code, isLax)
    if next < 0:
      push(L, vNil())
      push(L, vInt(at + 1))
      return 2
    at = next
    inc count
  push(L, vInt(count))
  result = 1

proc utfCodepoint(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkView(L, base, n, 1)
  let first = position(optionalInt(L, base, n, 2, 1), s.len)
  let last = position(optionalInt(L, base, n, 3, first), s.len)
  let isLax = truthy(optional(L, base, n, 4))
  if first < 1: argError(L, 2, "out of bounds")
  if last > int64(s.len): argError(L, 3, "out of bounds")
  result = 0
  if first > last: return
  if not hasRoom(L, int(last - first) + 1): failNative(L, "stack overflow (string slice too long)")
  var at = int(first) - 1
  var code = 0'i64
  while int64(at) < last:
    at = decode(s, at, code, isLax)
    if at < 0: failNative(L, Invalid)
    push(L, vInt(code))
    inc result

proc utfChar(L: State; base, n: int): int {.nimcall, raises.} =
  var s = ""
  for i in 1 .. n:
    let code = checkInt(L, base, n, i)
    if code < 0 or code > MaxCode: argError(L, i, "value out of range")
    addUtf8(s, uint32(code))
  push(L, vStr(s))
  result = 1

proc utfOffset(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkView(L, base, n, 1)
  var count = checkInt(L, base, n, 2)
  let start = position(optionalInt(L, base, n, 3, (if count >= 0: 1'i64 else: int64(s.len) + 1)), s.len) - 1
  if start < 0 or start > int64(s.len): argError(L, 3, "position out of bounds")
  var at = int(start)
  if count == 0:
    while at > 0 and isContinuation(s, at): dec at
  else:
    if isContinuation(s, at): failNative(L, "initial position is a continuation byte")
    if count < 0:
      while count < 0 and at > 0:
        dec at
        while at > 0 and isContinuation(s, at): dec at
        inc count
    else:
      dec count
      while count > 0 and at < s.len:
        inc at
        while isContinuation(s, at): inc at
        dec count
  push(L, (if count == 0: vInt(at + 1) else: vNil()))
  result = 1

proc nextCode(L: State; base, n: int; isLax: bool): int {.raises.} =
  let s = checkView(L, base, n, 1)
  var i = 0'i64
  if n >= 2 and argument(L, base, 2).kind == kInt: i = argument(L, base, 2).i
  elif not toInt(optional(L, base, n, 2), i): return 0
  if i < 0 or i >= int64(s.len): return 0
  var at = int(i)
  while isContinuation(s, at): inc at
  if at >= s.len: return 0
  var code = 0'i64
  let next = decode(s, at, code, isLax)
  if next < 0 or isContinuation(s, next): failNative(L, Invalid)
  push(L, vInt(at + 1))
  push(L, vInt(code))
  result = 2

proc nextStrict(L: State; base, n: int): int {.nimcall, raises.} = nextCode(L, base, n, false)
proc nextLax(L: State; base, n: int): int {.nimcall, raises.} = nextCode(L, base, n, true)

proc utfCodes(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkView(L, base, n, 1)
  if isContinuation(s, 0): argError(L, 1, Invalid)
  let isLax = truthy(optional(L, base, n, 2))
  push(L, getStr(L.g.registry, (if isLax: "utf8 lax step" else: "utf8 step")))
  push(L, L.stack[base])
  push(L, vInt(0))
  result = 3

proc openUtf8*(L: State) =
  let t = library(L, "utf8")
  register(t, "char", utfChar)
  register(t, "codepoint", utfCodepoint)
  register(t, "codes", utfCodes)
  register(t, "len", utfLen)
  register(t, "offset", utfOffset)
  setStr(t, "charpattern", vStr("[\0-\x7F\xC2-\xFD][\x80-\xBF]*"))
  register(L.g.registry, "utf8 step", nextStrict)
  register(L.g.registry, "utf8 lax step", nextLax)
