# Functions as strings: `string.dump` and loading them again.
#
# The header is the one of Lua 5.4, the rest is a format of its own, because the instructions are different. As in the
# original a damaged string can crash the interpreter.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, opcodes

const
  Header = "\27Lua\x54\0\x19\x93\r\n\x1a\n\x04\x08\x08" &
    "\x78\x56\0\0\0\0\0\0" &                    # the integer 0x5678
    "\0\0\0\0\0\x28\x77\x40"                    # the float 370.5
  Marker = "nula " & $InstructionSet & " "
  MaxNesting = 200        ## of functions, the parser does not allow more

type
  Reader = object
    data: string
    at: int
    isBad: bool         ## the string ended too early
    depth: int          ## of nested functions

# ---- writing ----

proc addNumber(s: var string; n: int64) =
  ## Seven bits in a byte, the last one has the bit 128.
  var x = cast[uint64](n)
  while x >= 128'u64:
    s.add char(x and 127'u64)
    x = x shr 7
  s.add char(x or 128'u64)

proc addText(s: var string; text: string) =
  addNumber(s, text.len)
  s.add text

proc addConstant(s: var string; v: Value) =
  s.add char(ord(v.kind))
  case v.kind
  of kInt: addNumber(s, v.i)
  of kFloat: addNumber(s, cast[int64](v.f))
  of kStr: addText(s, v.s.s)
  else: discard

proc addProto(s: var string; p: Proto; strip: bool; parent: string) =
  ## The source is empty if it is the one of the enclosing function.
  addText(s, (if strip or p.source == parent: "" else: p.source))
  for n in [p.lineDefined, p.lastLine, p.numParams, p.maxStack, ord(p.isVararg), p.code.len]: addNumber(s, n)
  for i in 0 ..< p.code.len:
    let c = p.code[i]
    for n in [ord(c.op), int(c.a), int(c.sourceB), int(c.c)]: addNumber(s, n)
  addNumber(s, p.k.len)
  for i in 0 ..< p.k.len: addConstant(s, p.k[i])
  addNumber(s, p.upvals.len)
  for i in 0 ..< p.upvals.len:
    addNumber(s, ord(p.upvals[i].inStack))
    addNumber(s, p.upvals[i].idx)
    addText(s, (if strip: "" else: p.upvals[i].name))
  addNumber(s, p.protos.len)
  for i in 0 ..< p.protos.len: addProto(s, p.protos[i], strip, p.source)
  addNumber(s, (if strip: 0 else: p.lines.len))
  addNumber(s, (if strip: 0 else: p.locVars.len))
  if strip: return
  for i in 0 ..< p.lines.len: addNumber(s, int64(p.lines[i]))
  for i in 0 ..< p.locVars.len:
    addText(s, p.locVars[i].name)
    for n in [p.locVars[i].startPc, p.locVars[i].endPc, p.locVars[i].reg]: addNumber(s, n)

proc dump*(p: Proto; strip: bool): string =
  result = Header
  result.add char(p.upvals.len and 255)
  result.add Marker
  addProto(result, p, strip, "")

# ---- reading ----

proc readByte(r: var Reader): int =
  if r.at >= r.data.len:
    r.isBad = true
    return 128
  result = ord(r.data[r.at])
  inc r.at

proc readNumber(r: var Reader): int64 =
  var x = 0'u64
  var shift = 0
  while true:
    let b = readByte(r)
    if shift < 64: x = x or (uint64(b and 127) shl shift)
    shift = shift + 7
    if b >= 128: break
  result = cast[int64](x)

proc readCount(r: var Reader): int =
  ## A number of things that need at least one byte each.
  result = int(readNumber(r))
  if result < 0 or result > r.data.len - r.at:
    r.isBad = true
    result = 0

proc readText(r: var Reader): string =
  let n = readCount(r)
  result = substr(r.data, r.at, r.at + n - 1)
  r.at = r.at + n

proc readConstant(r: var Reader): Value =
  let kind = readByte(r)
  if kind == ord(kFalse): vBool(false)
  elif kind == ord(kTrue): vBool(true)
  elif kind == ord(kInt): vInt(readNumber(r))
  elif kind == ord(kFloat): vFloat(cast[float](readNumber(r)))
  elif kind == ord(kStr): vStr(readText(r))
  else: vNil()

proc orUnknown(name: string): string = (if name.len > 0: name else: "?")

proc readProto(r: var Reader; parent: string): Proto =
  result = Proto(code: @[], lines: @[], k: @[], protos: @[], upvals: @[], locVars: @[], numParams: 0, maxStack: 0,
    isVararg: false, source: "", lineDefined: 0, lastLine: 0)
  result.source = readText(r)
  if result.source.len == 0: result.source = parent
  result.lineDefined = int(readNumber(r))
  result.lastLine = int(readNumber(r))
  result.numParams = int(readNumber(r))
  result.maxStack = int(readNumber(r))
  result.isVararg = readNumber(r) != 0
  for i in 0 ..< readCount(r):
    let op = min(int(readNumber(r)) and 127, ord(opClose))
    let a = int(readNumber(r)) and 255
    let b = int(readNumber(r)) and 0xFFFFFFFF
    let c = int(readNumber(r)) and 0xFFFF
    result.code.add Ins(op: Op(op), a: uint8(a), c: uint16(c), b: cast[int32](b))
  for i in 0 ..< readCount(r): result.k.add readConstant(r)
  for i in 0 ..< readCount(r):
    let inStack = readNumber(r) != 0
    let idx = int(readNumber(r))
    result.upvals.add UpvalDesc(name: orUnknown(readText(r)), inStack: inStack, idx: idx)
  inc r.depth
  if r.depth > MaxNesting: r.isBad = true
  for i in 0 ..< readCount(r):
    if r.isBad: break
    result.protos.add readProto(r, result.source)
  dec r.depth
  let lines = readCount(r)
  let variables = readCount(r)
  for i in 0 ..< lines: result.lines.add int32(readNumber(r))
  for i in 0 ..< variables:
    let name = readText(r)
    let first = int(readNumber(r))
    let last = int(readNumber(r))
    result.locVars.add LocVar(name: name, startPc: first, endPc: last, reg: int(readNumber(r)))

proc undump*(data: string; name: string; error: var string): Proto =
  ## Nil and a message if the string is not complete or comes from elsewhere.
  var r = Reader(data: data, at: 0, isBad: false, depth: 0)
  let expected = Header
  var i = 0
  while i < expected.len and i < data.len and data[i] == expected[i]: inc i
  if i < expected.len and i < data.len:
    let what = case i
      of 0 .. 3: "not a binary chunk"
      of 4: "version mismatch"
      of 5: "format mismatch"
      of 6 .. 11: "corrupted chunk"
      of 12: "Instruction size mismatch"
      of 13: "lua_Integer size mismatch"
      of 14: "lua_Number size mismatch"
      of 15 .. 22: "integer format mismatch"
      else: "float format mismatch"
    error = name & ": bad binary format (" & what & ")"
    return nil
  r.at = expected.len + 1
  if data.len >= r.at + Marker.len and substr(data, r.at, r.at + Marker.len - 1) != Marker:
    error = name & ": bad binary format (made by another interpreter)"
    return nil
  r.at = r.at + Marker.len
  result = readProto(r, "=?")
  if r.isBad:
    error = name & ": bad binary format (truncated chunk)"
    result = nil
