# string.format

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, chars, bytes, state, args, baselib, patterns, texts

proc printCharacter(buf: ptr char; n: csize_t; fmt: cstring; v: cint): cint {.
  importc: "snprintf", header: "<stdio.h>", varargs.}
proc printInt(buf: ptr char; n: csize_t; fmt: cstring; v: clonglong): cint {.
  importc: "snprintf", header: "<stdio.h>", varargs.}
proc printFloat(buf: ptr char; n: csize_t; fmt: cstring; v: cdouble): cint {.
  importc: "snprintf", header: "<stdio.h>", varargs.}
proc printText(buf: ptr char; n: csize_t; fmt: cstring; v: cstring): cint {.
  importc: "snprintf", header: "<stdio.h>", varargs.}
proc printPointer(buf: ptr char; n: csize_t; fmt: cstring; v: pointer): cint {.
  importc: "snprintf", header: "<stdio.h>", varargs.}

const
  BufferSize = 512          ## enough for %.99f of the largest float
  MaxSpec = 22

type Buffer = array[BufferSize, char]

proc addBuffer(s: var string; b: Buffer; n: cint) =
  addBytes(s, cast[Text](addr b[0]), int(n))

proc skipDigits(s: string; start: int): int =
  ## At most two.
  result = start
  while result < s.len and result < start + 2 and isDigit(s[result]): inc result

proc checkSpec(L: State; spec: string; flags: set[char]; precision: bool) {.raises.} =
  var i = 1
  while i < spec.len and spec[i] in flags: inc i
  if spec[i] != '0':
    i = skipDigits(spec, i)
    if spec[i] == '.' and precision: i = skipDigits(spec, i + 1)
  if not (isLetter(spec[i]) and spec[i] != '_'): failNative(L, "invalid conversion specification: '" & spec & "'")

proc withLength(spec: string): string =
  ## For 64 bits: %5d becomes %5lld.
  result = spec
  let conversion = spec[spec.len - 1]
  result[spec.len - 1] = 'l'
  result.add 'l'
  result.add conversion

proc addQuoted(s: var string; text: string) =
  s.add '"'
  let p = readRawData(text)
  var copied = 0                # the text before it is in `s`
  for i in 0 ..< text.len:
    let c = p[i]
    if c >= ' ' and c != '"' and c != '\\' and c != '\127': continue
    addBytes(s, at(p, copied), i - copied)
    copied = i + 1
    if c == '"' or c == '\\' or c == '\n':
      s.add '\\'
      s.add c
    else:
      let code = $ord(c)
      s.add '\\'
      if i + 1 < text.len and isDigit(text[i + 1]):
        for j in code.len ..< 3: s.add '0'
      s.add code
  addBytes(s, at(p, copied), text.len - copied)
  s.add '"'

proc addNumber(s: var string; spec: string; v: Value) =
  var b {.noinit.}: Buffer
  var f = if v.kind == kInt: withLength(spec) else: spec
  let n =
    if v.kind == kInt: printInt(addr b[0], csize_t(BufferSize), toCString(f), clonglong(v.i))
    else: printFloat(addr b[0], csize_t(BufferSize), toCString(f), cdouble(v.f))
  addBuffer(s, b, n)

proc addLiteral(L: State; s: var string; v: Value; arg: int) {.raises.} =
  ## Text that Lua reads as the same value.
  case v.kind
  of kStr: addQuoted(s, v.s.s)
  of kInt: addNumber(s, (if v.i == low(int64): "0x%x" else: "%d"), v)
  of kFloat:
    if v.f != v.f: s.add "(0/0)"
    elif v.f == 1.0 / 0.0: s.add "1e9999"
    elif v.f == -1.0 / 0.0: s.add "-1e9999"
    else:
      let start = s.len
      addNumber(s, "%a", v)
      let point = decimalPoint()
      if point != '.':
        for i in start ..< s.len:
          if s[i] == point: s[i] = '.'
  of kNil, kFalse, kTrue: s.add toText(L, v)
  else: argError(L, arg, "value has no literal form")

proc addText(L: State; s: var string; spec: string; v: Value; arg: int) {.raises.} =
  var text = display(L, v)
  if spec.len == 2:
    s.add text
    return
  for c in text:
    if c == '\0': argError(L, arg, "string contains zeros")
  checkSpec(L, spec, {'-'}, true)
  var hasPrecision = false
  for c in spec:
    if c == '.': hasPrecision = true
  if text.len >= 100 and not hasPrecision:
    s.add text
    return
  var b {.noinit.}: Buffer
  var f = spec
  let n = printText(addr b[0], csize_t(BufferSize), toCString(f), toCString(text))
  addBuffer(s, b, n)

proc addPointer(L: State; s: var string; spec: string; v: Value) {.raises.} =
  checkSpec(L, spec, {'-'}, false)
  var b {.noinit.}: Buffer
  var f = spec
  let isShort = v.kind == kStr and v.s.s.len <= 40
  if v.kind < kStr:
    f = substr(spec, 0, spec.len - 2) & "s"
    var none = "(null)"
    let n = printText(addr b[0], csize_t(BufferSize), toCString(f), toCString(none))
    addBuffer(s, b, n)
  else:
    # Equal short strings are one object in the original, so they must show the same number here too.
    let p = if isShort: hashOf(v.s) or 1'u else: address(v)
    let n = printPointer(addr b[0], csize_t(BufferSize), toCString(f), cast[pointer](p))
    addBuffer(s, b, n)

proc addCharacter(s: var string; spec: string; code: int64) =
  var b {.noinit.}: Buffer
  var f = spec
  let n = printCharacter(addr b[0], csize_t(BufferSize), toCString(f), cint(code and 255))
  addBuffer(s, b, n)

proc nextSpec(L: State; format: string; start: int): string {.raises.} =
  ## "%" with flags, width, precision and the letter of the conversion. `start` is behind the percent sign.
  var i = start
  while i < format.len and format[i] in {'-', '+', '#', '0', ' ', '1' .. '9', '.'}: inc i
  if i - start + 1 >= MaxSpec: failNative(L, "invalid format (too long)")
  result = "%" & substr(format, start, min(i, format.len - 1))

proc addItem(L: State; s: var string; spec: string; base, n, arg: int) {.raises.} =
  let v = L.stack[base + arg - 1]
  let conversion = spec[spec.len - 1]
  case conversion
  of 'c':
    checkSpec(L, spec, {'-'}, false)
    addCharacter(s, spec, checkInt(L, base, n, arg))
  of 'd', 'i', 'u', 'o', 'x', 'X':
    let i = checkInt(L, base, n, arg)
    let flags =
      if conversion == 'u': {'-', '0'}
      elif conversion in {'d', 'i'}: {'-', '+', '0', ' '}
      else: {'-', '#', '0'}
    checkSpec(L, spec, flags, true)
    addNumber(s, spec, vInt(i))
  of 'a', 'A':
    checkSpec(L, spec, {'-', '+', '#', '0', ' '}, true)
    addNumber(s, spec, vFloat(checkFloat(L, base, n, arg)))
  of 'f', 'e', 'E', 'g', 'G':
    let f = checkFloat(L, base, n, arg)
    checkSpec(L, spec, {'-', '+', '#', '0', ' '}, true)
    addNumber(s, spec, vFloat(f))
  of 'p': addPointer(L, s, spec, v)
  of 'q':
    if spec.len > 2: failNative(L, "specifier '%q' cannot have modifiers")
    addLiteral(L, s, v, arg)
  of 's': addText(L, s, spec, v, arg)
  else: failNative(L, "invalid conversion '" & spec & "' to 'format'")

proc strFormat*(L: State; base, n: int): int {.nimcall, raises.} =
  let whole = checkStr(L, base, n, 1)
  let format = whole.s
  let p = textOf(whole)
  var s = takeScratch()
  var arg = 1
  var i = 0
  while i < format.len:
    let percent = indexOf(p, i, format.len, '%')
    let stop = if percent < 0: format.len else: percent
    addBytes(s, at(p, i), stop - i)
    if percent < 0: break
    i = stop + 1
    if i < format.len and p[i] == '%':
      s.add '%'
      inc i
    else:
      inc arg
      if arg > n: argError(L, arg, "no value")
      if i < format.len:                # the usual cases without flags
        let v = argument(L, base, arg)
        if p[i] == 's' and v.kind == kStr:
          s.add v.s.s
          inc i
          continue
        if p[i] == 'd' and v.kind == kInt:
          s.add numberToText(v[])
          inc i
          continue
      let spec = nextSpec(L, format, i)
      i = i + spec.len - 1
      if spec.len == 1 or not isLetter(spec[spec.len - 1]):
        failNative(L, "invalid conversion '" & spec & "' to 'format'")
      addItem(L, s, spec, base, n, arg)
  push(L, finished(s))
  result = 1
