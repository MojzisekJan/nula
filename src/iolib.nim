# The library `io`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, chars, tables, state, vm, baselib, args, files, texts, bytes

const
  Input = "_IO_input"
  Output = "_IO_output"
  FileMeta = "FILE*"
  LongestNumber = 200

# ---- handles ----

proc newHandle(L: State): Userdata =
  result = Userdata(file: FileHandle(f: nil, kind: hkClosed), link: MetaRef(t: getStr(L.g.registry, FileMeta).t), mark: 0)

proc isFile(L: State; v: Value): bool =
  v.kind == kUserdata and v.ud.meta != nil and v.ud.meta == getStr(L.g.registry, FileMeta).t

proc checkHandle(L: State; base, n: int): Userdata {.raises.} =
  if n < 1 or not isFile(L, L.stack[base]): argTypeError(L, base, n, 1, "FILE*")
  result = L.stack[base].ud

proc checkOpen(L: State; base, n: int): Userdata {.raises.} =
  result = checkHandle(L, base, n)
  if result.file.kind == hkClosed: failNative(L, "attempt to use a closed file")

proc defaultFile(L: State; key: string): Userdata {.raises.} =
  result = getStr(L.g.registry, key).ud
  if result.file.kind == hkClosed:
    failNative(L, "default " & (if key == Input: "input" else: "output") & " file is closed")

proc closeHandle(L: State; h: Userdata): int {.raises.} =
  ## Pushes the results of `close`.
  let kind = h.file.kind
  if kind == hkStandard:
    push(L, vNil())
    push(L, vStr("cannot close standard file"))
    return 2
  clearErrno()
  let status = close(h.file)
  result = if kind == hkProcess: pushExit(L, status) else: pushOutcome(L, status == 0, "")

proc openOrFail(L: State; name, mode: string): Value {.raises.} =
  let h = newHandle(L)
  let f = openFile(name, mode)
  if f == nil: failNative(L, "cannot open file '" & name & "' (" & errorText(errno()) & ")")
  h.file.f = f
  h.file.kind = hkFile
  result = vUserdata(h)

proc modeArgument(L: State; base, n: int): string {.raises.} =
  ## The original reads a C string, which ends at a zero byte.
  result = optionalString(L, base, n, 2, "r")
  let zero = indexOf(readRawData(result), 0, result.len, '\0')
  if zero >= 0: result = substr(result, 0, zero - 1)

proc isMode(mode: string): bool =
  if mode.len == 0 or (mode[0] != 'r' and mode[0] != 'w' and mode[0] != 'a'): return false
  var i = 1
  if i < mode.len and mode[i] == '+': inc i
  while i < mode.len and mode[i] == 'b': inc i
  result = i == mode.len

proc pushOpened(L: State; f: CFile; kind: HandleKind; name: string): int {.raises.} =
  if f == nil: return pushOutcome(L, false, name)
  let h = newHandle(L)
  h.file.f = f
  h.file.kind = kind
  push(L, vUserdata(h))
  result = 1

proc ioOpen(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  let mode = modeArgument(L, base, n)
  if not isMode(mode): argError(L, 2, "invalid mode")
  clearErrno()
  result = pushOpened(L, openFile(name, mode), hkFile, name)

proc ioPopen(L: State; base, n: int): int {.nimcall, raises.} =
  let command = checkString(L, base, n, 1)
  let mode = modeArgument(L, base, n)
  if mode != "r" and mode != "w": argError(L, 2, "invalid mode")
  clearErrno()
  result = pushOpened(L, openProcess(command, mode), hkProcess, command)

proc ioTmpfile(L: State; base, n: int): int {.nimcall, raises.} =
  clearErrno()
  result = pushOpened(L, openTemporary(), hkFile, "")

proc ioType(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  let v = L.stack[base]
  if not isFile(L, v): push(L, vNil())
  else: push(L, shortText(if v.ud.file.kind == hkClosed: "closed file" else: "file"))
  result = 1

proc fileToString(L: State; base, n: int): int {.nimcall, raises.} =
  let h = checkHandle(L, base, n)
  push(L, vStr(if h.file.kind == hkClosed: "file (closed)"
    else: "file (" & hexAddress(vLight(cast[uint](h.file.f))) & ")"))
  result = 1

proc fileClose(L: State; base, n: int): int {.nimcall, raises.} = closeHandle(L, checkOpen(L, base, n))

proc fileFinish(L: State; base, n: int): int {.nimcall, raises.} =
  ## `__gc` and `__close`
  let h = checkHandle(L, base, n)
  if h.file.kind != hkClosed: discard closeHandle(L, h)
  result = 0

proc ioClose(L: State; base, n: int): int {.nimcall, raises.} =
  if n > 0: return fileClose(L, base, n)
  let h = getStr(L.g.registry, Output).ud
  if h.file.kind == hkClosed: failNative(L, "attempt to use a closed file")
  result = closeHandle(L, h)

proc setDefault(L: State; base, n: int; key, mode: string): int {.raises.} =
  let v = optional(L, base, n, 1)
  if v.kind == kStr or isNumber(v): setStr(L.g.registry, key, openOrFail(L, checkString(L, base, n, 1), mode))
  elif v.kind != kNil: setStr(L.g.registry, key, vUserdata(checkOpen(L, base, n)))
  push(L, getStr(L.g.registry, key))
  result = 1

proc ioInput(L: State; base, n: int): int {.nimcall, raises.} = setDefault(L, base, n, Input, "r")
proc ioOutput(L: State; base, n: int): int {.nimcall, raises.} = setDefault(L, base, n, Output, "w")

# ---- reading ----

type NumberReader = object
  f: CFile
  c: int                ## the next character
  text: string
  isTooLong: bool

proc take(r: var NumberReader) =
  if r.text.len >= LongestNumber: r.isTooLong = true
  else:
    r.text.add char(r.c)
    r.c = readByte(r.f)

proc takeOneOf(r: var NumberReader; a, b: char): bool =
  result = not r.isTooLong and (r.c == ord(a) or r.c == ord(b))
  if result: take(r)

proc takeDigits(r: var NumberReader; isHex: bool): int =
  result = 0
  while not r.isTooLong and r.c >= 0 and (if isHex: isHexDigit(char(r.c)) else: isDigit(char(r.c))):
    take(r)
    inc result

proc readNumber(L: State; f: CFile): bool {.raises.} =
  ## Reads as many characters as can begin a number.
  var r = NumberReader(f: f, c: readByte(f), text: "", isTooLong: false)
  while r.c >= 0 and isSpace(char(r.c)): r.c = readByte(f)
  discard takeOneOf(r, '-', '+')
  var count = 0
  var isHex = false
  if takeOneOf(r, '0', '0'):
    if takeOneOf(r, 'x', 'X'): isHex = true else: count = 1
  count = count + takeDigits(r, isHex)
  if takeOneOf(r, '.', '.'): count = count + takeDigits(r, isHex)
  if count > 0 and (if isHex: takeOneOf(r, 'p', 'P') else: takeOneOf(r, 'e', 'E')):
    discard takeOneOf(r, '-', '+')
    discard takeDigits(r, false)
  if r.c >= 0: unreadByte(f, r.c)
  var v = vNil()
  result = not r.isTooLong and toNumber(vStr(r.text), v)
  push(L, v)

proc readLine(L: State; f: CFile; keepEnd: bool): bool {.raises.} =
  var s = ""
  result = readLineOf(f, s, keepEnd) or s.len > 0
  push(L, vStr(s))

proc readFormat(L: State; f: CFile; base, n, arg: int): bool {.raises.} =
  ## Reads what one argument asks for and pushes it. False at the end of the file.
  if isNumber(L.stack[base + arg - 1]):
    let count = checkInt(L, base, n, arg)
    var s = ""
    if count == 0:
      let c = readByte(f)
      if c >= 0: unreadByte(f, c)
      result = c >= 0
    else:
      if count < 0 or count > int64(MaxText): failPlain(L, "not enough memory")
      s = readBytes(f, int(count))
      result = s.len > 0
    push(L, vStr(s))
    return
  let format = checkString(L, base, n, arg)
  let at = if format.len > 0 and format[0] == '*': 1 else: 0
  case (if at < format.len: format[at] else: ' ')
  of 'n': result = readNumber(L, f)
  of 'l': result = readLine(L, f, false)
  of 'L': result = readLine(L, f, true)
  of 'a':
    push(L, vStr(readRemaining(f)))
    result = true
  else: argError(L, arg, "invalid format")

proc readAll(L: State; f: CFile; base, n, first: int): int {.raises.} =
  ## The formats are the arguments from `first` on.
  let start = L.top
  clearFailure(f)
  clearErrno()
  var ok = true
  if n < first: ok = readLine(L, f, false)
  else:
    if not hasRoom(L, n + 20): failNative(L, "stack overflow (too many arguments)")
    var arg = first
    while arg <= n and ok:
      ok = readFormat(L, f, base, n, arg)
      inc arg
  if hasFailed(f): return pushOutcome(L, false, "")
  if not ok: L.stack[L.top - 1] = vNil()
  result = L.top - start

proc ioRead(L: State; base, n: int): int {.nimcall, raises.} =
  let f = defaultFile(L, Input).file.f
  result = readAll(L, f, base, n, 1)

proc fileRead(L: State; base, n: int): int {.nimcall, raises.} =
  result = readAll(L, checkOpen(L, base, n).file.f, base, n, 2)

proc nextLine(L: State; base, n: int): int {.nimcall, raises.} =
  ## The values of the function are the file, whether it is closed at the end, and the formats.
  let h = bound(L, base, 0).ud
  if h.file.kind == hkClosed: failNative(L, "file is already closed")
  let count = L.stack[base - 1].nat.up.len - 2
  let first = L.top
  if not hasRoom(L, count + 1): failNative(L, "stack overflow (too many arguments)")
  push(L, vNil())               # messages count the file as the first argument
  for i in 0 ..< count: push(L, bound(L, base, 2 + i))
  result = readAll(L, h.file.f, first, count + 1, 2)
  if truthy(L.stack[L.top - result]): return
  if result > 1: failNative(L, toText(L, L.stack[L.top - result + 1]))
  if truthy(bound(L, base, 1)): discard closeHandle(L, h)
  result = 0

proc lineIterator(L: State; file: Value; closes: bool; base, n: int): Value {.raises.} =
  ## The arguments from the second on are the formats.
  if n - 1 > 250: argError(L, 252, "too many arguments")
  var up = @[file, vBool(closes)]
  for i in 1 ..< n: up.add L.stack[base + i]
  result = newNative("lines", nextLine, up)

proc fileLines(L: State; base, n: int): int {.nimcall, raises.} =
  discard checkOpen(L, base, n)
  push(L, lineIterator(L, L.stack[base], false, base, n))
  result = 1

proc ioLines(L: State; base, n: int): int {.nimcall, raises.} =
  if isAbsent(L, base, n, 1):
    let input = getStr(L.g.registry, Input)
    if input.ud.file.kind == hkClosed: failNative(L, "attempt to use a closed file")
    push(L, lineIterator(L, input, false, base, n))
    return 1
  let file = openOrFail(L, checkString(L, base, n, 1), "r")
  push(L, lineIterator(L, file, true, base, n))
  push(L, vNil())
  push(L, vNil())
  push(L, file)
  result = 4

# ---- writing ----

proc writeAll(L: State; file: Value; base, n, first: int): int {.raises.} =
  clearErrno()
  let f = file.ud.file.f
  var ok = true
  for arg in first .. n:
    let v {.cursor.} = L.stack[base + arg - 1]
    let written = if v.kind == kStr: writeText(f, v.s.s)
      elif v.kind == kFloat: writeText(f, formatFloat(v.f, cstring"%.14g"))      # 1.0 is written as "1", not as by `tostring`
      else: writeText(f, checkString(L, base, n, arg))
    ok = ok and written
  if not ok: return pushOutcome(L, false, "")
  push(L, file)
  result = 1

proc ioWrite(L: State; base, n: int): int {.nimcall, raises.} =
  let h = defaultFile(L, Output)
  result = writeAll(L, vUserdata(h), base, n, 1)

proc fileWrite(L: State; base, n: int): int {.nimcall, raises.} =
  result = writeAll(L, vUserdata(checkOpen(L, base, n)), base, n, 2)

proc flushHandle(L: State; h: Userdata): int {.raises.} =
  clearErrno()
  let ok = flush(h.file.f)
  result = pushOutcome(L, ok, "")

proc ioFlush(L: State; base, n: int): int {.nimcall, raises.} = flushHandle(L, defaultFile(L, Output))
proc fileFlush(L: State; base, n: int): int {.nimcall, raises.} = flushHandle(L, checkOpen(L, base, n))

proc fileSeek(L: State; base, n: int): int {.nimcall, raises.} =
  let h = checkOpen(L, base, n)
  let whence = checkOption(L, base, n, 2, "cur", ["set", "cur", "end"])
  let offset = optionalInt(L, base, n, 3, 0)
  clearErrno()
  if not seek(h.file.f, offset, whence): return pushOutcome(L, false, "")
  push(L, vInt(position(h.file.f)))
  result = 1

proc fileSetvbuf(L: State; base, n: int): int {.nimcall, raises.} =
  let h = checkOpen(L, base, n)
  let mode = checkOption(L, base, n, 2, "", ["no", "full", "line"])
  let size = optionalInt(L, base, n, 3, 1024)
  clearErrno()
  let ok = setBuffer(h.file.f, mode, size)
  result = pushOutcome(L, ok, "")

# ---- setup ----

proc addStandard(L: State; t: LuaTable; name: string; f: CFile; key: string) =
  let h = newHandle(L)
  h.file.f = f
  h.file.kind = hkStandard
  setStr(t, name, vUserdata(h))
  if key.len > 0: setStr(L.g.registry, key, vUserdata(h))

proc openIo*(L: State) =
  let t = library(L, "io")
  register(t, "close", ioClose)
  register(t, "flush", ioFlush)
  register(t, "input", ioInput)
  register(t, "lines", ioLines)
  register(t, "open", ioOpen)
  register(t, "output", ioOutput)
  register(t, "popen", ioPopen)
  register(t, "read", ioRead)
  register(t, "tmpfile", ioTmpfile)
  register(t, "type", ioType)
  register(t, "write", ioWrite)
  let methods = newTable()
  register(methods, "read", fileRead)
  register(methods, "write", fileWrite)
  register(methods, "lines", fileLines)
  register(methods, "flush", fileFlush)
  register(methods, "seek", fileSeek)
  register(methods, "close", fileClose)
  register(methods, "setvbuf", fileSetvbuf)
  let meta = newTable()
  setStr(meta, "__name", vStr(FileMeta))
  setStr(meta, "__index", vTable(methods))
  register(meta, "__gc", fileFinish)
  register(meta, "__close", fileFinish)
  register(meta, "__tostring", fileToString)
  setStr(L.g.registry, FileMeta, vTable(meta))
  addStandard(L, t, "stdin", cStdin, Input)
  addStandard(L, t, "stdout", cStdout, Output)
  addStandard(L, t, "stderr", cStderr, "")
