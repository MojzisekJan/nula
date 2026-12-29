# string.pack, string.packsize and string.unpack

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, chars, state, args, bytes, texts, patterns

const
  MaxIntSize = 16
  MaxSize = 0x7FFFFFFF'i64

type
  Kind = enum
    pkInt, pkUnsigned, pkFloat, pkDouble, pkChar, pkString, pkZeroString, pkPadding, pkAlign, pkNothing

  Format = object
    text: string
    at: int
    isLittle: bool
    maxAlign: int

  Item = object
    kind: Kind
    size, padding: int

proc newFormat(text: string): Format = Format(text: text, at: 0, isLittle: true, maxAlign: 1)

proc number(f: var Format; default: int): int =
  if f.at >= f.text.len or not isDigit(f.text[f.at]): return default
  result = 0
  while f.at < f.text.len and isDigit(f.text[f.at]) and result <= (0x7FFFFFFF - 9) div 10:
    result = result * 10 + ord(f.text[f.at]) - ord('0')
    inc f.at

proc intSize(L: State; f: var Format; default: int): int {.raises.} =
  result = number(f, default)
  if result > MaxIntSize or result <= 0:
    failNative(L, "integral size (" & $result & ") out of limits [1," & $MaxIntSize & "]")

proc option(L: State; f: var Format; size: var int): Kind {.raises.} =
  let c = f.text[f.at]
  inc f.at
  size = 0
  result = pkNothing
  case c
  of 'b', 'h', 'l', 'j', 'i':
    size = case c
      of 'b': 1
      of 'h': 2
      of 'i': intSize(L, f, 4)
      else: 8
    result = pkInt
  of 'B', 'H', 'L', 'J', 'T', 'I':
    size = case c
      of 'B': 1
      of 'H': 2
      of 'I': intSize(L, f, 4)
      else: 8
    result = pkUnsigned
  of 'f':
    size = 4
    result = pkFloat
  of 'n', 'd':
    size = 8
    result = pkDouble
  of 's':
    size = intSize(L, f, 8)
    result = pkString
  of 'c':
    size = number(f, -1)
    if size == -1: failNative(L, "missing size for format option 'c'")
    result = pkChar
  of 'z': result = pkZeroString
  of 'x':
    size = 1
    result = pkPadding
  of 'X': result = pkAlign
  of ' ': discard
  of '<', '=': f.isLittle = true
  of '>': f.isLittle = false
  of '!': f.maxAlign = intSize(L, f, 8)
  else: failNative(L, "invalid format option '" & $c & "'")

proc nextItem(L: State; f: var Format; total: int64): Item {.raises.} =
  ## The next option with the bytes that align it.
  result = Item(kind: pkNothing, size: 0, padding: 0)
  result.kind = option(L, f, result.size)
  var align = result.size
  if result.kind == pkAlign:
    var ok = f.at < f.text.len and option(L, f, align) != pkChar
    if align == 0: ok = false
    if not ok: argError(L, 1, "invalid next option for option 'X'")
  if align <= 1 or result.kind == pkChar: return
  align = min(align, f.maxAlign)
  if (align and (align - 1)) != 0: argError(L, 1, "format asks for alignment not power of 2")
  result.padding = (align - int(total and int64(align - 1))) and (align - 1)

proc addInt(s: var string; v: int64; f: Format; size: int; isSigned: bool) =
  ## Bytes beyond the eighth repeat the sign.
  let old = s.len
  let p = beginStore(s, old + size, old)
  var rest = cast[uint64](v)
  let used = min(size, 8)
  if f.isLittle:
    for i in 0 ..< used:
      p[i] = char(int(rest and 255'u64))
      rest = rest shr 8
  else:
    for i in 1 .. used:
      p[size - i] = char(int(rest and 255'u64))
      rest = rest shr 8
  let sign = if v < 0 and isSigned: '\xFF' else: '\0'
  for i in 8 ..< size: p[if f.isLittle: i else: size - 1 - i] = sign
  endStore(s)

proc floatBits(x: float; size: int): int64 =
  if size == 4:
    var single = float32(x)
    var bits = 0'u32
    copyMem(addr bits, addr single, 4)
    result = int64(bits)
  else:
    var double = x
    result = 0
    copyMem(addr result, addr double, 8)

proc bitsToFloat(bits: int64; size: int): float =
  if size == 4:
    var b = uint32(bits and 0xFFFFFFFF'i64)
    var single = 0.0'f32
    copyMem(addr single, addr b, 4)
    result = float(single)
  else:
    var b = bits
    result = 0.0
    copyMem(addr result, addr b, 8)

proc addZeros(s: var string; n: int) =
  if n <= 0: return
  let old = s.len
  zeroMem(beginStore(s, old + n, old), n)
  endStore(s)

proc makeRoom(L: State; s: var string; more: int) {.raises.} =
  ## Memory for a large item, once and not more than it needs.
  checkMemory(L, s.len + more)
  var larger = newText(s.len + more)
  larger.add s
  s = larger

proc packItem(L: State; s: var string; f: Format; item: Item; base, n, arg: int): int {.raises.} =
  ## The number of bytes in addition to the size of the item.
  result = 0
  let size = item.size
  case item.kind
  of pkInt, pkUnsigned:
    let v = checkInt(L, base, n, arg)
    if size < 8 and item.kind == pkInt:
      let limit = 1'i64 shl (size * 8 - 1)
      if v < -limit or v >= limit: argError(L, arg, "integer overflow")
    elif size < 8 and cast[uint64](v) >= 1'u64 shl (size * 8): argError(L, arg, "unsigned overflow")
    addInt(s, v, f, size, item.kind == pkInt)
  of pkFloat, pkDouble: addInt(s, floatBits(checkFloat(L, base, n, arg), size), f, size, false)
  of pkChar:
    let text = checkString(L, base, n, arg)
    if text.len > size: argError(L, arg, "string longer than given size")
    s.add text
    addZeros(s, size - text.len)
  of pkString:
    let text = checkString(L, base, n, arg)
    if size < 8 and uint64(text.len) >= 1'u64 shl (size * 8):
      argError(L, arg, "string length does not fit in given size")
    addInt(s, int64(text.len), f, size, false)
    s.add text
    result = text.len
  of pkZeroString:
    let text = checkString(L, base, n, arg)
    for c in text:
      if c == '\0': argError(L, arg, "string contains zeros")
    s.add text
    s.add '\0'
    result = text.len + 1
  of pkPadding: s.add '\0'
  of pkAlign, pkNothing: discard

proc strPack*(L: State; base, n: int): int {.nimcall, raises.} =
  var f = newFormat(checkString(L, base, n, 1))
  var s = takeScratch()
  var total = 0'i64
  push(L, vNil())           # the original has one too, a missing argument is called nil
  var arg = 1
  while f.at < f.text.len:
    let item = nextItem(L, f, total)
    if item.size >= 1 shl 20: makeRoom(L, s, item.padding + item.size)
    addZeros(s, item.padding)
    if item.kind < pkPadding: inc arg
    total = total + int64(item.padding + item.size + packItem(L, s, f, item, base, n + 1, arg))
  push(L, finished(s))
  result = 1

proc strPackSize*(L: State; base, n: int): int {.nimcall, raises.} =
  var f = newFormat(checkString(L, base, n, 1))
  var total = 0'i64
  while f.at < f.text.len:
    let item = nextItem(L, f, total)
    if item.kind == pkString or item.kind == pkZeroString: argError(L, 1, "variable-length format")
    let size = int64(item.size + item.padding)
    if total > MaxSize - size: argError(L, 1, "format result too large")
    total = total + size
  push(L, vInt(total))
  result = 1

type Data = object
  ## A string that the stack keeps alive.
  p: Text
  len: int

proc byteOf(data: Data; f: Format; at, size, i: int): uint64 {.inline.} =
  uint64(ord(data.p[if f.isLittle: at + i else: at + size - 1 - i]))

proc readInt(L: State; data: Data; f: Format; at, size: int; isSigned: bool): int64 {.raises.} =
  var r = 0'u64
  for i in 0 ..< min(size, 8): r = r or (byteOf(data, f, at, size, i) shl (8 * i))
  if size < 8 and isSigned:
    let sign = 1'u64 shl (size * 8 - 1)
    r = (r xor sign) - sign
  result = cast[int64](r)
  let rest = if isSigned and result < 0: 255'u64 else: 0'u64
  for i in 8 ..< size:
    if byteOf(data, f, at, size, i) != rest:
      failNative(L, $size & "-byte integer does not fit into Lua Integer")

proc piece(data: Data; at, count: int): Value = cutText(at(data.p, at), count)

proc unpackItem(L: State; data: Data; f: Format; item: Item; at: int): int {.raises.} =
  ## Pushes the value. The number of bytes in addition to the size of the item.
  result = 0
  let size = item.size
  case item.kind
  of pkInt, pkUnsigned: push(L, vInt(readInt(L, data, f, at, size, item.kind == pkInt)))
  of pkFloat, pkDouble: push(L, vFloat(bitsToFloat(readInt(L, data, f, at, size, false), size)))
  of pkChar: push(L, piece(data, at, size))
  of pkString:
    let len = readInt(L, data, f, at, size, false)
    if cast[uint64](len) > uint64(data.len - at - size): argError(L, 2, "data string too short")
    push(L, piece(data, at + size, int(len)))
    result = int(len)
  of pkZeroString:
    let last = indexOf(data.p, at, data.len, '\0')
    if last < 0: argError(L, 2, "unfinished string for format 'z'")
    push(L, piece(data, at, last - at))
    result = last - at + 1
  of pkPadding, pkAlign, pkNothing: discard

proc strUnpack*(L: State; base, n: int): int {.nimcall, raises.} =
  var f = newFormat(checkString(L, base, n, 1))
  let text = checkStr(L, base, n, 2)
  let data = Data(p: textOf(text), len: text.s.len)
  let start = startPosition(optionalInt(L, base, n, 3, 1), data.len) - 1
  if start > int64(data.len): argError(L, 3, "initial position out of string")
  var at = int(start)
  result = 0
  while f.at < f.text.len:
    let item = nextItem(L, f, int64(at))
    if item.padding + item.size > data.len - at: argError(L, 2, "data string too short")
    at = at + item.padding
    if not hasRoom(L, 2): failNative(L, "too many results")
    if item.kind < pkPadding: inc result
    at = at + unpackItem(L, data, f, item, at) + item.size
  push(L, vInt(at + 1))
  inc result
