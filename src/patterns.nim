# Patterns of Lua: the matcher under find, match, gmatch and gsub. It works like the one of the original, so that wrong
# and too complex patterns are refused in the same cases.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, chars, state, bytes, texts
export Text

const
  MaxCaptures = 32
  MaxMatchDepth = 200       ## nested calls of `match`
  Unfinished = -1
  Position = -2
  NoMatch* = -1

type
  Capture = object
    first, len: int         ## `len` can also be Unfinished or Position

  Matcher* = object
    src*, pat*: Text        ## the values that hold the texts must live longer
    srcLen*, patLen*: int
    level*: int
    depth: int
    first, firstEnd: int    ## a single character or class with which every match begins. `firstEnd` is 0 if there is none
    captures: array[MaxCaptures, Capture]

proc textOf*(s: StrObj): Text {.inline.} = readRawData(s.s)

proc start*(m: var Matcher; src, pat: StrObj) =
  ## `m` needs no value before: the captures are written before they are read.
  m.src = textOf(src)
  m.pat = textOf(pat)
  m.srcLen = src.s.len
  m.patLen = pat.s.len
  m.level = 0
  m.depth = 0
  m.first = 0
  m.firstEnd = 0

proc isLower(c: char): bool {.inline.} = c >= 'a' and c <= 'z'
proc isUpper(c: char): bool {.inline.} = c >= 'A' and c <= 'Z'
proc isAlpha(c: char): bool {.inline.} = isLower(c) or isUpper(c)
proc isControl(c: char): bool {.inline.} = c < ' ' or c == '\127'
proc isGraphic(c: char): bool {.inline.} = c > ' ' and c < '\127'

proc lower*(c: char): char {.inline.} = (if isUpper(c): char(ord(c) + 32) else: c)
proc upper*(c: char): char {.inline.} = (if isLower(c): char(ord(c) - 32) else: c)

proc patAt(m: Matcher; p: int): char {.inline.} = (if p < m.patLen: m.pat[p] else: '\0')

proc isOfClass(c, class: char): bool =
  var yes = false
  case lower(class)
  of 'a': yes = isAlpha(c)
  of 'c': yes = isControl(c)
  of 'd': yes = isDigit(c)
  of 'g': yes = isGraphic(c)
  of 'l': yes = isLower(c)
  of 'p': yes = isGraphic(c) and not isAlpha(c) and not isDigit(c)
  of 's': yes = isSpace(c)
  of 'u': yes = isUpper(c)
  of 'w': yes = isAlpha(c) or isDigit(c)
  of 'x': yes = isHexDigit(c)
  of 'z': yes = c == '\0'
  else: return class == c
  result = yes == isLower(class)

const ClassLetters = "acdglpsuwxz"

proc makeClasses(): array[256, uint16] =
  ## One bit for each class that a character belongs to.
  result = default(array[256, uint16])
  for i in 0 .. 255:
    for k in 0 ..< ClassLetters.len:
      if isOfClass(char(i), ClassLetters[k]): result[i] = result[i] or (1'u16 shl k)

proc makeClassBits(): array[256, uint16] =
  ## The bit of a letter, 0 if it names no class.
  result = default(array[256, uint16])
  for k in 0 ..< ClassLetters.len:
    result[ord(ClassLetters[k])] = 1'u16 shl k
    result[ord(upper(ClassLetters[k]))] = 1'u16 shl k

let classes = makeClasses()
let classBits = makeClassBits()

proc inClass(c, class: char): bool {.inline.} =
  let bit = classBits[ord(class)]
  if bit == 0'u16: class == c
  else: ((classes[ord(c)] and bit) != 0'u16) == isLower(class)

proc classEnd(L: State; m: Matcher; start: int): int {.raises.} =
  ## The place behind the class that begins at `start`.
  var p = start + 1
  let c = m.pat[start]
  if c == '%':
    if p >= m.patLen: failNative(L, "malformed pattern (ends with '%')")
    return p + 1
  if c == '[':
    if patAt(m, p) == '^': inc p
    while true:                         # the first character may be ]
      if p >= m.patLen: failNative(L, "malformed pattern (missing ']')")
      let isEscape = m.pat[p] == '%'
      inc p
      if isEscape and p < m.patLen: inc p
      if patAt(m, p) == ']' and p < m.patLen: break
    return p + 1
  result = p

proc inSet(m: Matcher; c: char; first, last: int): bool =
  ## A set from its [ at `first` to its ] at `last`.
  var p = first + 1
  let wanted = m.pat[p] != '^'
  if not wanted: inc p
  while p < last:
    if m.pat[p] == '%':
      inc p
      if inClass(c, m.pat[p]): return wanted
    elif p + 2 < last and m.pat[p + 1] == '-':
      if m.pat[p] <= c and c <= m.pat[p + 2]: return wanted
      p = p + 2
    elif m.pat[p] == c: return wanted
    inc p
  result = not wanted

proc matchesOne(m: Matcher; s, p, ep: int): bool {.inline.} =
  if s >= m.srcLen: return false
  let c = m.src[s]
  case m.pat[p]
  of '.': true
  of '%': inClass(c, m.pat[p + 1])
  of '[': inSet(m, c, p, ep - 1)
  else: m.pat[p] == c

proc match*(L: State; m: var Matcher; start, startPattern: int): int {.raises.}

proc matchBalance(L: State; m: Matcher; start, p: int): int {.raises.} =
  if p >= m.patLen - 1: failNative(L, "malformed pattern (missing arguments to '%b')")
  if start >= m.srcLen or m.src[start] != m.pat[p]: return NoMatch
  let open = m.pat[p]
  let close = m.pat[p + 1]
  var count = 1
  for s in start + 1 ..< m.srcLen:
    if m.src[s] == close:
      dec count
      if count == 0: return s + 1
    elif m.src[s] == open: inc count
  result = NoMatch

proc matchMost(L: State; m: var Matcher; s, p, ep: int): int {.raises.} =
  var i = 0
  while matchesOne(m, s + i, p, ep): inc i
  while i >= 0:
    result = match(L, m, s + i, ep + 1)
    if result != NoMatch: return
    dec i
  result = NoMatch

proc matchLeast(L: State; m: var Matcher; start, p, ep: int): int {.raises.} =
  var s = start
  while true:
    result = match(L, m, s, ep + 1)
    if result != NoMatch: return
    if not matchesOne(m, s, p, ep): return NoMatch
    inc s

proc openCapture(L: State; m: var Matcher; s, p, what: int): int {.raises.} =
  if m.level >= MaxCaptures: failNative(L, "too many captures")
  m.captures[m.level] = Capture(first: s, len: what)
  inc m.level
  result = match(L, m, s, p)
  if result == NoMatch: dec m.level

proc closeCapture(L: State; m: var Matcher; s, p: int): int {.raises.} =
  var i = m.level - 1
  while i >= 0 and m.captures[i].len != Unfinished: dec i
  if i < 0: failNative(L, "invalid pattern capture")
  m.captures[i].len = s - m.captures[i].first
  result = match(L, m, s, p)
  if result == NoMatch: m.captures[i].len = Unfinished

proc matchCapture(L: State; m: Matcher; s: int; digit: char): int {.raises.} =
  let i = ord(digit) - ord('1')
  if i < 0 or i >= m.level or m.captures[i].len == Unfinished:
    failNative(L, "invalid capture index %" & $(i + 1))
  let first = m.captures[i].first
  let len = m.captures[i].len
  if len < 0 or m.srcLen - s < len: return NoMatch
  result = if sameBytes(at(m.src, first), at(m.src, s), len): s + len else: NoMatch

proc atFrontier(L: State; m: Matcher; s, p, ep: int): bool =
  let before = if s == 0: '\0' else: m.src[s - 1]
  let after = if s < m.srcLen: m.src[s] else: '\0'
  result = not inSet(m, before, p, ep - 1) and inSet(m, after, p, ep - 1)

proc match*(L: State; m: var Matcher; start, startPattern: int): int {.raises.} =
  ## Where the match ends that begins at `start`, or NoMatch.
  var s = start
  var p = startPattern
  inc m.depth
  if m.depth > MaxMatchDepth: failNative(L, "pattern too complex")
  while p < m.patLen:
    let c = m.pat[p]
    let next = patAt(m, p + 1)
    if c == '(':
      s = if next == ')': openCapture(L, m, s, p + 2, Position) else: openCapture(L, m, s, p + 1, Unfinished)
      break
    if c == ')':
      s = closeCapture(L, m, s, p + 1)
      break
    if c == '$' and p + 1 == m.patLen:
      if s != m.srcLen: s = NoMatch
      break
    if c == '%' and next == 'b':
      s = matchBalance(L, m, s, p + 2)
      if s == NoMatch: break
      p = p + 4
    elif c == '%' and next == 'f':
      p = p + 2
      if patAt(m, p) != '[': failNative(L, "missing '[' after '%f' in pattern")
      let ep = classEnd(L, m, p)
      if not atFrontier(L, m, s, p, ep):
        s = NoMatch
        break
      p = ep
    elif c == '%' and isDigit(next):
      s = matchCapture(L, m, s, next)
      if s == NoMatch: break
      p = p + 2
    else:
      let ep = if c == '[' or c == '%': classEnd(L, m, p) else: p + 1
      let suffix = patAt(m, ep)
      if suffix == '*':
        s = matchMost(L, m, s, p, ep)
        break
      if suffix == '-':
        s = matchLeast(L, m, s, p, ep)
        break
      let one = matchesOne(m, s, p, ep)
      if suffix == '?':
        if one:
          let r = match(L, m, s + 1, ep + 1)
          if r != NoMatch:
            s = r
            break
        p = ep + 1
      elif not one:
        s = NoMatch
        break
      elif suffix == '+':
        s = matchMost(L, m, s + 1, p, ep)
        break
      else:
        inc s
        p = ep
  dec m.depth
  result = s

proc prepare*(L: State; m: var Matcher; start: int) {.raises.} =
  ## For a search with many starting places: finds out with what a match has to begin.
  var p = start
  while p + 1 < m.patLen and m.pat[p] == '(' and m.pat[p + 1] != ')': inc p
  if p >= m.patLen: return
  let c = m.pat[p]
  if c == '(' or c == ')' or (c == '$' and p + 1 == m.patLen): return
  if c == '%' and patAt(m, p + 1) == 'b':
    if p + 3 < m.patLen and m.pat[p + 2] notin {'.', '%', '['}:
      m.first = p + 2
      m.firstEnd = p + 3
    return
  if c == '%' and (patAt(m, p + 1) == 'f' or isDigit(patAt(m, p + 1))): return
  let ep = classEnd(L, m, p)
  if patAt(m, ep) in {'*', '?', '-'}: return
  m.first = p
  m.firstEnd = ep

proc prepared*(m: Matcher): int64 =
  ## What `prepare` has found, for a later search with the same pattern.
  (int64(m.first) shl 32) or int64(m.firstEnd)

proc usePrepared*(m: var Matcher; p: int64) =
  m.first = int(p shr 32)
  m.firstEnd = int(p and 0xFFFFFFFF'i64)

proc singleByte*(m: Matcher): bool =
  ## The first character test in nextStart matches the whole pattern. A single capture of the
  ## entire match has the same replacement arguments as a pattern without captures.
  m.firstEnd > 0 and ((m.first == 0 and m.firstEnd == m.patLen) or
    (m.first == 1 and m.firstEnd + 1 == m.patLen and m.pat[0] == '(' and m.pat[m.firstEnd] == ')'))

proc nextStart*(m: Matcher; start: int): int =
  ## The first place from `start` on where a match can begin, or the end of the text.
  result = start
  if m.firstEnd == 0: return
  let c = m.pat[m.first]
  if c == '.': return
  if c != '%' and c != '[':
    let i = indexOf(m.src, start, m.srcLen, c)
    return (if i < 0: m.srcLen else: i)
  while result < m.srcLen and not matchesOne(m, result, m.first, m.firstEnd): inc result

proc restart*(m: var Matcher) =
  m.level = 0
  m.depth = 0

proc part*(m: Matcher; first, last: int): Value =
  ## The text from `first` up to but not including `last`.
  result = cutText(at(m.src, first), last - first)

proc capture*(L: State; m: Matcher; i, first, last: int): Value {.raises.} =
  ## Capture `i`, or the whole match if there are none.
  if i >= m.level:
    if i != 0: failNative(L, "invalid capture index %" & $(i + 1))
    return part(m, first, last)
  let c = m.captures[i]
  if c.len == Unfinished: failNative(L, "unfinished capture")
  result = if c.len == Position: vInt(c.first + 1) else: part(m, c.first, c.first + c.len)

proc pushCaptures*(L: State; m: Matcher; first, last: int; whole = true): int {.raises.} =
  result = if m.level == 0 and whole: 1 else: m.level
  for i in 0 ..< result: push(L, capture(L, m, i, first, last))

proc findText*(m: Matcher; start: int): int =
  ## The pattern as plain text.
  if m.patLen == 0: return start
  let stop = m.srcLen - m.patLen + 1    # behind the last place where it can begin
  result = indexOf(m.src, start, stop, m.pat[0])
  while result >= 0 and not sameBytes(at(m.src, result + 1), at(m.pat, 1), m.patLen - 1):
    result = indexOf(m.src, result + 1, stop, m.pat[0])

proc isPlain*(m: Matcher): bool =
  for i in 0 ..< m.patLen:
    if m.pat[i] in {'^', '$', '*', '+', '?', '.', '(', '[', '%', '-'}: return false
  result = true
