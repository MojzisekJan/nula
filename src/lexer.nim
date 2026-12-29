# The lexical analysis of Lua.
#
# `buf` holds the text of the current token as the original keeps it: escapes are already replaced, the quotes are still
# there. Error messages show it.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, chars, bytes

type
  Tok* = enum
    tkAnd, tkBreak, tkDo, tkElse, tkElseif, tkEnd, tkFalse, tkFor, tkFunction, tkGoto, tkIf, tkIn, tkLocal, tkNil,
    tkNot, tkOr, tkRepeat, tkReturn, tkThen, tkTrue, tkUntil, tkWhile,      # reserved words
    tkIdiv, tkConcat, tkDots, tkEq, tkGe, tkLe, tkNe, tkShl, tkShr, tkDbColon,
    tkEos, tkNumber, tkName, tkString,
    tkChar        ## any other character, see Token.c

  Token* = object
    kind*: Tok
    c*: char
    word*: int32        ## the place of a name or short string in `Lexer.words`, else NoWord
    val*: Value         ## a number or a long string

  Word* = object
    ## A name or a short string. Equal ones have the same place, so they are compared by it.
    text*: StrObj
    literal*: int32     ## for the parser: the place of the constant with this text, or -1
    variable*: int32    ## for the parser: the visible variable with this name, or -1

  Lexer* = object
    src: string
    pos*: int
    cur: int            ## the current character, -1 at the end
    line*: int
    lastLine*: int      ## line of the last token that was used
    buf: string
    tok*: Token
    ahead: Token
    hasAhead: bool
    words*: seq[Word]
    places: seq[int32]  ## a hash table with the numbers of `words` + 1, 0 is free
    chunk*: string      ## the name of the source for messages
    error*: string      ## the message, set before SyntaxError is raised

const
  NoWord* = -1'i32
  ShortText = 40        ## bytes of a string that is compared with the others
  KeptBuffer = 4096     ## capacity of `buf` that the next token uses again

const names: array[tkAnd .. tkString, string] = [
  "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil",
  "not", "or", "repeat", "return", "then", "true", "until", "while", "//", "..", "...", "==", ">=", "<=", "~=", "<<",
  ">>",
  "::", "<eof>", "<number>", "<name>", "<string>"]

const NoToken = Token(kind: tkEos, c: ' ', word: NoWord, val: Value(kind: kNil))

proc advance(x: var Lexer) =
  inc x.pos
  x.cur = if x.pos < x.src.len: ord(x.src[x.pos]) else: -1

proc moveTo(x: var Lexer; pos: int) {.inline.} =
  x.pos = pos
  x.cur = if pos < x.src.len: ord(readRawData(x.src)[pos]) else: -1

proc saveUntil(x: var Lexer; pos: int) {.inline.} =
  ## The text up to `pos` belongs to the token.
  addBytes(x.buf, at(readRawData(x.src), x.pos), pos - x.pos)
  moveTo(x, pos)

proc initLexer*(src: sink string; chunk: string): Lexer =
  result = Lexer(src: src, pos: -1, cur: 0, line: 1, lastLine: 1, buf: "", tok: NoToken, ahead: NoToken,
                 hasAhead: false, words: @[], places: @[], chunk: chunk, error: "")
  advance(result)

proc clearBuffer(x: var Lexer) {.inline.} =
  if x.buf.len > KeptBuffer: x.buf = "" else: shrink(x.buf, 0)

# ---- words ----

proc growPlaces(x: var Lexer) {.noinline.} =
  let mask = max(32, 2 * x.places.len) - 1
  x.places = newSeqOf[int32](mask + 1, 0'i32)
  for i in 0 ..< x.words.len:
    var at = int(hashOf(x.words[i].text) and uint(mask))
    while x.places[at] != 0'i32: at = (at + 1) and mask
    x.places[at] = int32(i + 1)

proc wordOf*(x: var Lexer; s: string): int32 =
  ## The place of the text in `words`, which keeps `s`.
  if x.words.len * 4 >= x.places.len * 3: growPlaces x
  let hash = max(hashStr(s), 1'u)
  let mask = x.places.len - 1
  var at = int(hash and uint(mask))
  while x.places[at] != 0'i32:
    result = x.places[at] - 1'i32
    let old {.cursor.} = x.words[int(result)].text
    if old.h == hash and old.s == s: return
    at = (at + 1) and mask
  result = int32(x.words.len)
  x.places[at] = result + 1'i32
  let text = newStr(s)
  text.h = hash
  x.words.add Word(text: text, literal: -1'i32, variable: -1'i32)

proc textOf*(x: Lexer; word: int32): string = x.words[int(word)].text.s

proc textOf*(x: Lexer; t: Token): string =
  ## Of a name or a string.
  if t.word == NoWord: t.val.s.s else: textOf(x, t.word)

proc setString(x: var Lexer; t: var Token; first, last: int) =
  ## The token is the string in this part of the buffer.
  let len = last - first
  let text = textFrom(at(readRawData(x.buf), first), len)
  if len <= ShortText: t.word = wordOf(x, text) else: t.val = vStr(text)
  t.kind = tkString

# ---- messages ----

proc firstLineOf(s: string): string =
  ## The text up to a zero, as a C function prints it.
  result = ""
  for c in s:
    if c == '\0': break
    result.add c

proc tokenText*(kind: Tok; c: char): string =
  if kind == tkChar:
    if isPrintable(c): "'" & c & "'" else: "'<\\" & $ord(c) & ">'"
  elif kind >= tkEos: names[kind]
  else: "'" & names[kind] & "'"

proc nearText(x: Lexer; kind: Tok; c: char): string =
  if kind in {tkName, tkString, tkNumber}: "'" & firstLineOf(x.buf) & "'"
  else: tokenText(kind, c)

proc fail*(x: var Lexer; msg: string) {.raises, noreturn.} =
  ## An error without the name of a token.
  x.error = x.chunk & ":" & $x.line & ": " & msg
  raise SyntaxError

proc failNear(x: var Lexer; msg: string; kind: Tok) {.raises, noreturn.} =
  let near = nearText(x, kind, ' ')
  fail(x, msg & " near " & near)

proc failHere*(x: var Lexer; msg: string) {.raises, noreturn.} =
  if x.tok.kind == tkChar and x.tok.c == '\0': fail(x, msg)      # the original has no token with the number 0
  let near = nearText(x, x.tok.kind, x.tok.c)
  fail(x, msg & " near " & near)

# ---- characters ----

proc isCur(x: Lexer; c: char): bool {.inline.} = x.cur == ord(c)
proc curIsNewline(x: Lexer): bool {.inline.} = x.cur == 10 or x.cur == 13
proc curIsDigit(x: Lexer): bool {.inline.} = x.cur >= 0 and isDigit(char(x.cur))
proc curIsHex(x: Lexer): bool {.inline.} = x.cur >= 0 and isHexDigit(char(x.cur))
proc curIsLetter(x: Lexer): bool {.inline.} = x.cur >= 0 and isLetter(char(x.cur))

proc save(x: var Lexer) {.inline.} =
  x.buf.add char(x.cur)
  advance x

proc accept(x: var Lexer; c: char): bool =
  result = isCur(x, c)
  if result: advance x

proc newline(x: var Lexer) =
  let old = x.cur
  advance x
  if curIsNewline(x) and x.cur != old: advance x
  inc x.line

# ---- numbers ----

proc saveAny(x: var Lexer; a, b: char): bool =
  result = isCur(x, a) or isCur(x, b)
  if result: save x

proc readShortInteger(x: var Lexer; t: var Token): bool =
  ## The usual number, some decimal digits. False if it is another one.
  result = false
  if x.buf.len > 0: return              # it starts with a point
  let p = readRawData(x.src)
  var last = x.pos
  var n = 0'i64
  while last < x.src.len and isDigit(p[last]):
    if last - x.pos >= 18: return
    n = n * 10 + int64(ord(p[last]) - ord('0'))
    inc last
  if last < x.src.len and (p[last] == '.' or isLetter(p[last])): return
  saveUntil(x, last)
  t.val = vInt(n)
  t.kind = tkNumber
  result = true

proc readNumber(x: var Lexer; t: var Token) {.raises.} =
  if readShortInteger(x, t): return
  let first = x.cur
  save x
  let hex = first == ord('0') and saveAny(x, 'x', 'X')
  while true:
    if (if hex: saveAny(x, 'p', 'P') else: saveAny(x, 'e', 'E')): discard saveAny(x, '-', '+')
    elif curIsHex(x) or isCur(x, '.'): save x
    else: break
  if curIsLetter(x): save x       # a number that touches a letter is wrong
  if not parseNumber(x.buf, t.val): failNear(x, "malformed number", tkNumber)
  t.kind = tkNumber

# ---- strings ----

proc skipSep(x: var Lexer): int =
  ## Reads `[=*[` or `]=*]` without the last bracket: number of `=` + 2, 1 for a single bracket, 0 for `[=`.
  let bracket = x.cur
  var count = 0
  save x
  while isCur(x, '='):
    save x
    inc count
  result = if x.cur == bracket: count + 2 elif count == 0: 1 else: 0

proc readLong(x: var Lexer; t: var Token; sep: int; isComment: bool) {.raises.} =
  let start = x.line
  save x
  if curIsNewline(x): newline x
  while true:
    if x.cur < 0:
      let what = if isComment: "comment" else: "string"
      failNear(x, "unfinished long " & what & " (starting at line " & $start & ")", tkEos)
    elif isCur(x, ']'):
      if skipSep(x) == sep:
        save x
        break
    elif curIsNewline(x):
      x.buf.add '\n'
      newline x
      if isComment: clearBuffer x
    elif isComment: advance x
    else: save x
  if not isComment: setString(x, t, sep, x.buf.len - sep)

proc checkEscape(x: var Lexer; ok: bool; msg: string) {.raises.} =
  if not ok:
    if x.cur >= 0: save x         # shows the current character too
    failNear(x, msg, tkString)

proc dropLast(x: var Lexer; n: int) = shrink(x.buf, x.buf.len - n)

proc readHex(x: var Lexer): int {.raises.} =
  save x
  checkEscape(x, curIsHex(x), "hexadecimal digit expected")
  result = hexValue(char(x.cur))

proc addUtf8*(s: var string; code: uint32) =
  ## Up to 6 bytes, for all values below 2^31.
  if code < 0x80'u32:
    s.add char(code)
    return
  var bytes = default(array[8, char])
  var n = 0
  var rest = code
  var first = 0x3f'u32            # the greatest value that fits in the first byte
  while true:
    bytes[n] = char(0x80'u32 or (rest and 0x3f'u32))
    inc n
    rest = rest shr 6
    first = first shr 1
    if rest <= first: break
  s.add char(((not first shl 1) or rest) and 0xff'u32)
  while n > 0:
    dec n
    s.add bytes[n]

proc readUtf8Escape(x: var Lexer) {.raises.} =
  var count = 4                   # characters of the escape in the buffer: \u{ and the first digit
  save x
  checkEscape(x, isCur(x, '{'), "missing '{'")
  var code = uint32(readHex(x))
  while true:
    save x
    if not curIsHex(x): break
    inc count
    checkEscape(x, code <= (0x7FFFFFFF'u32 shr 4), "UTF-8 value too large")
    code = (code shl 4) + uint32(hexValue(char(x.cur)))
  checkEscape(x, isCur(x, '}'), "missing '}'")
  advance x
  dropLast(x, count)
  addUtf8(x.buf, code)

proc readDecimalEscape(x: var Lexer): char {.raises.} =
  var n = 0
  var code = 0
  while n < 3 and curIsDigit(x):
    code = code * 10 + x.cur - ord('0')
    save x
    inc n
  checkEscape(x, code <= 255, "decimal escape too large")
  dropLast(x, n)
  result = char(code and 255)

proc replaceEscape(x: var Lexer; c: char) =
  ## The buffer ends with the backslash.
  dropLast(x, 1)
  x.buf.add c

proc skipSpaces(x: var Lexer) =
  while x.cur >= 0 and isSpace(char(x.cur)):
    if curIsNewline(x): newline x else: advance x

proc readEscape(x: var Lexer) {.raises.} =
  save x                          # the backslash stays for messages
  if x.cur < 0: return            # the caller reports the unfinished string
  let c = char(x.cur)
  case c
  of 'a', 'b', 'f', 'n', 'r', 't', 'v', '\\', '"', '\'':
    advance x
    replaceEscape(x, case c
      of 'a': '\a'
      of 'b': '\b'
      of 'f': '\f'
      of 'n': '\n'
      of 'r': '\r'
      of 't': '\t'
      of 'v': '\v'
      else: c)
  of 'x':
    var code = readHex(x)
    code = code * 16 + readHex(x)
    dropLast(x, 2)
    advance x
    replaceEscape(x, char(code and 255))
  of 'u': readUtf8Escape(x)
  of '\n', '\r':
    newline x
    replaceEscape(x, '\n')
  of 'z':
    dropLast(x, 1)
    advance x
    skipSpaces x
  else:
    checkEscape(x, isDigit(c), "invalid escape sequence")
    let code = readDecimalEscape(x)
    replaceEscape(x, code)

proc readString(x: var Lexer; t: var Token) {.raises.} =
  let quote = x.cur
  save x
  while x.cur != quote:
    let p = readRawData(x.src)
    var last = x.pos
    while last < x.src.len and ord(p[last]) != quote and p[last] notin {'\\', '\n', '\r'}: inc last
    if last > x.pos: saveUntil(x, last)
    elif x.cur < 0: failNear(x, "unfinished string", tkEos)
    elif curIsNewline(x): failNear(x, "unfinished string", tkString)
    elif isCur(x, '\\'): readEscape x
    else: save x
  save x
  setString(x, t, 1, x.buf.len - 1)

# ---- tokens ----

proc reserved(s: string): Tok =
  result = tkName
  if s.len < 2 or s.len > 8: return
  var first = tkAnd
  var last = tkAnd
  case s[0]
  of 'a': discard
  of 'b': (first, last) = (tkBreak, tkBreak)
  of 'd': (first, last) = (tkDo, tkDo)
  of 'e': (first, last) = (tkElse, tkEnd)
  of 'f': (first, last) = (tkFalse, tkFunction)
  of 'g': (first, last) = (tkGoto, tkGoto)
  of 'i': (first, last) = (tkIf, tkIn)
  of 'l': (first, last) = (tkLocal, tkLocal)
  of 'n': (first, last) = (tkNil, tkNot)
  of 'o': (first, last) = (tkOr, tkOr)
  of 'r': (first, last) = (tkRepeat, tkReturn)
  of 't': (first, last) = (tkThen, tkTrue)
  of 'u': (first, last) = (tkUntil, tkUntil)
  of 'w': (first, last) = (tkWhile, tkWhile)
  else: return
  for k in first .. last:
    if names[k] == s: return k

proc setChar(x: var Lexer; t: var Token; c: char) =
  t.kind = tkChar
  t.c = c

proc oneOrTwo(x: var Lexer; t: var Token; second: char; long: Tok) =
  ## A character, or together with `second` the token `long`.
  let c = char(x.cur)
  advance x
  if accept(x, second): t.kind = long else: setChar(x, t, c)

proc skipComment(x: var Lexer; t: var Token) {.raises.} =
  ## Behind `--`.
  if isCur(x, '['):
    let sep = skipSep(x)
    clearBuffer x
    if sep >= 2:
      readLong(x, t, sep, true)
      clearBuffer x
      return
  let p = readRawData(x.src)
  var last = x.pos
  while last < x.src.len and p[last] != '\n' and p[last] != '\r': inc last
  moveTo(x, last)

proc readDots(x: var Lexer; t: var Token) {.raises.} =
  save x
  if accept(x, '.'):
    t.kind = if accept(x, '.'): tkDots else: tkConcat
  elif curIsDigit(x): readNumber(x, t)
  else: setChar(x, t, '.')

proc readName(x: var Lexer; t: var Token) =
  let p = readRawData(x.src)
  var last = x.pos
  while last < x.src.len and (isLetter(p[last]) or isDigit(p[last])): inc last
  saveUntil(x, last)
  t.kind = reserved(x.buf)
  if t.kind == tkName:
    let name = textFrom(readRawData(x.buf), x.buf.len)
    t.word = wordOf(x, name)

proc scan(x: var Lexer; t: var Token) {.raises.} =
  clearBuffer x
  while true:
    if x.cur < 0:
      t.kind = tkEos
      return
    let c = char(x.cur)
    case c
    of '\n', '\r': newline x
    of ' ', '\f', '\t', '\v':
      let p = readRawData(x.src)
      var last = x.pos + 1
      while last < x.src.len and p[last] == ' ': inc last
      moveTo(x, last)
    of '-':
      advance x
      if not accept(x, '-'):
        setChar(x, t, '-')
        return
      skipComment(x, t)
    of '[':
      let sep = skipSep(x)
      if sep >= 2: readLong(x, t, sep, false)
      elif sep == 0: failNear(x, "invalid long string delimiter", tkString)
      else: setChar(x, t, '[')
      return
    of '=':
      oneOrTwo(x, t, '=', tkEq)
      return
    of '~':
      oneOrTwo(x, t, '=', tkNe)
      return
    of ':':
      oneOrTwo(x, t, ':', tkDbColon)
      return
    of '/':
      oneOrTwo(x, t, '/', tkIdiv)
      return
    of '<':
      oneOrTwo(x, t, '=', tkLe)
      if t.kind == tkChar and accept(x, '<'): t.kind = tkShl
      return
    of '>':
      oneOrTwo(x, t, '=', tkGe)
      if t.kind == tkChar and accept(x, '>'): t.kind = tkShr
      return
    of '"', '\'':
      readString(x, t)
      return
    of '.':
      readDots(x, t)
      return
    of '0' .. '9':
      readNumber(x, t)
      return
    else:
      if isLetter(c): readName(x, t)
      else:
        advance x
        setChar(x, t, c)
      return

proc next*(x: var Lexer) {.raises.} =
  x.lastLine = x.line
  if x.hasAhead:
    x.tok = move x.ahead
    x.hasAhead = false
  else:
    var t = NoToken
    scan(x, t)
    x.tok = move t

proc isNextChar*(x: var Lexer; c: char): bool {.raises.} =
  ## Is `c` the token behind the current one?
  if not x.hasAhead:
    var t = NoToken
    scan(x, t)
    x.ahead = move t
    x.hasAhead = true
  result = x.ahead.kind == tkChar and x.ahead.c == c

proc isChar*(x: Lexer; c: char): bool {.inline.} = x.tok.kind == tkChar and x.tok.c == c

# ---- names of sources ----

proc chunkId*(source: string): string =
  ## The name for messages, at most 59 characters.
  const MaxId = 60
  if source.len > 0 and (source[0] == '=' or source[0] == '@'):
    let name = substr(source, 1)
    if name.len < MaxId: return name
    if source[0] == '=': return substr(name, 0, MaxId - 2)
    return "..." & substr(name, name.len - (MaxId - 4))
  var line = ""
  for c in source:
    if c == '\n' or c == '\0': break
    line.add c
  const room = MaxId - 15         # [string "..."] and the zero of the original
  if source.len < room and line.len == source.len: result = "[string \"" & line & "\"]"
  else: result = "[string \"" & substr(line, 0, min(line.len, room) - 1) & "...\"]"
