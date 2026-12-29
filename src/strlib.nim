# The library `string` and the metatable of strings.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, opcodes, tables, state, vm, arith, args, patterns, format, packing, dump, bytes, texts

proc endPosition(L: State; base, n, arg: int; default: int64; len: int): int64 {.raises.} =
  ## The last position of a range, at most `len`.
  let i = optionalInt(L, base, n, arg, default)
  if i > int64(len): int64(len)
  elif i >= 0: i
  elif i < -int64(len): 0'i64
  else: int64(len) + i + 1

# ---- simple functions ----

proc strLen(L: State; base, n: int): int {.nimcall, raises.} =
  push(L, vInt(checkStr(L, base, n, 1).s.len))
  result = 1

proc strSub(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let first = startPosition(checkInt(L, base, n, 2), s.s.len)
  let last = endPosition(L, base, n, 3, -1, s.s.len)
  if first <= last: checkMemory(L, int(last - first))
  push(L, cutText(at(textOf(s), int(first) - 1), int(last - first) + 1))
  result = 1

proc strReverse(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let len = s.s.len
  checkMemory(L, len)
  let p = textOf(s)
  var r = newText(len)
  let to = beginStore(r, len)
  for i in 0 ..< len: to[i] = p[len - 1 - i]
  endStore(r)
  push(L, vStr(r))
  result = 1

proc strLower(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  checkMemory(L, s.s.len)
  let p = textOf(s)
  var r = newText(s.s.len)
  let to = beginStore(r, s.s.len)
  for i in 0 ..< s.s.len: to[i] = lower(p[i])
  endStore(r)
  push(L, vStr(r))
  result = 1

proc strUpper(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  checkMemory(L, s.s.len)
  let p = textOf(s)
  var r = newText(s.s.len)
  let to = beginStore(r, s.s.len)
  for i in 0 ..< s.s.len: to[i] = upper(p[i])
  endStore(r)
  push(L, vStr(r))
  result = 1

proc strRep(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let count = checkInt(L, base, n, 2)
  let sep = if isAbsent(L, base, n, 3): "" else: checkString(L, base, n, 3)
  result = 1
  let size = s.s.len + sep.len
  if count <= 0 or size == 0:
    push(L, vStr(""))
    return
  if int64(size) > MaxText div count: failNative(L, "resulting string too large")
  if count == 1:
    push(L, L.stack[base])
    return
  let total = size * int(count) - sep.len
  checkMemory(L, total)
  var r = newText(total)
  let to = beginStore(r, total)
  copyMem(to, textOf(s), s.s.len)
  if sep.len > 0: copyMem(at(to, s.s.len), readRawData(sep), sep.len)
  var done = size
  while done < total:           # each time as much as is there already
    let n = min(done, total - done)
    copyMem(at(to, done), to, n)
    done = done + n
  endStore(r)
  push(L, vStr(r))

proc strByte(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let start = optionalInt(L, base, n, 2, 1)
  let first = startPosition(start, s.s.len)
  let last = endPosition(L, base, n, 3, start, s.s.len)
  if first > last: return 0
  if first == last:
    push(L, vInt(ord(textOf(s)[int(first) - 1])))
    return 1
  if not hasRoom(L, int(last - first) + 1): failNative(L, "stack overflow (string slice too long)")
  for i in first .. last: push(L, vInt(ord(s.s[int(i) - 1])))
  result = int(last - first) + 1

proc strChar(L: State; base, n: int): int {.nimcall, raises.} =
  var s = newStringOfCap(n)
  for i in 1 .. n:
    let c = checkInt(L, base, n, i)
    if c < 0 or c > 255: argError(L, i, "value out of range")
    s.add char(int(c))
  push(L, cutText(readRawData(s), n))
  result = 1

proc strDump(L: State; base, n: int): int {.nimcall, raises.} =
  checkFunction(L, base, n, 1)
  if L.stack[base].kind != kClosure: failNative(L, "unable to dump given function")
  push(L, vStr(dump(L.stack[base].cl.p, truthy(optional(L, base, n, 2)))))
  result = 1

# ---- patterns ----

proc find(L: State; base, n: int; wantsPlace: bool): int {.raises.} =
  let s = checkStr(L, base, n, 1)
  let p = checkStr(L, base, n, 2)
  let first = startPosition(optionalInt(L, base, n, 3, 1), s.s.len) - 1
  if first > int64(s.s.len):
    push(L, vNil())
    return 1
  var m {.noinit.}: Matcher
  start(m, s, p)
  var i = int(first)
  if wantsPlace and ((n >= 4 and truthy(L.stack[base + 3])) or isPlain(m)):
    i = findText(m, i)
    if i != NoMatch:
      push(L, vInt(i + 1))
      push(L, vInt(i + m.patLen))
      return 2
  else:
    let isAnchored = m.patLen > 0 and m.pat[0] == '^'
    if not isAnchored: prepare(L, m, 0)
    while i <= m.srcLen:
      i = nextStart(m, i)
      restart m
      let last = match(L, m, i, (if isAnchored: 1 else: 0))
      if last != NoMatch:
        if not wantsPlace: return pushCaptures(L, m, i, last)
        push(L, vInt(i + 1))
        push(L, vInt(last))
        return pushCaptures(L, m, i, last, false) + 2
      if isAnchored: break
      inc i
  push(L, vNil())
  result = 1

proc strFind(L: State; base, n: int): int {.nimcall, raises.} = find(L, base, n, true)
proc strMatch(L: State; base, n: int): int {.nimcall, raises.} = find(L, base, n, false)

proc nextMatch(L: State; base, n: int): int {.nimcall, raises.} =
  ## The iterator of gmatch. It belongs to the text, the pattern, the next place and the end of the last match.
  let me = L.stack[base - 1].nat
  var m {.noinit.}: Matcher
  start(m, me.up[0].s, me.up[1].s)
  let previous = int(me.up[3].i)
  var i = int(me.up[2].i) - 1
  if i < m.srcLen: prepare(L, m, 0)
  while i < m.srcLen:
    i = nextStart(m, i + 1)
    restart m
    let last = match(L, m, i, 0)
    if last != NoMatch and last != previous:
      me.up[2] = vInt(last)
      me.up[3] = vInt(last)
      return pushCaptures(L, m, i, last)
  me.up[2] = vInt(m.srcLen + 1)
  result = 0

proc strGmatch(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let p = checkStr(L, base, n, 2)
  let start = min(startPosition(optionalInt(L, base, n, 3, 1), s.s.len) - 1, int64(s.s.len) + 1)
  push(L, newNative("gmatch iterator", nextMatch, @[vStr(s), vStr(p), vInt(start), vInt(-1)]))
  result = 1

proc addExpanded(L: State; r: var string; m: Matcher; text: StrObj; first, last: int) {.raises.} =
  ## The replacement text with its captures.
  let p = textOf(text)
  let len = text.s.len
  var i = 0
  while i < len:
    let c = p[i]
    inc i
    if c != '%':
      r.add c
      continue
    let d = if i < len: p[i] else: '\0'
    inc i
    if d == '%': r.add '%'
    elif d == '0':
      addBytes(r, at(m.src, first), last - first)
    elif d >= '1' and d <= '9':
      let v = capture(L, m, ord(d) - ord('1'), first, last)
      if v.kind == kStr: r.add v.s.s else: r.add numberToText(v)
    else: failNative(L, "invalid use of '%' in replacement string")

proc replacement(L: State; m: Matcher; by: Value; first, last: int): Value {.raises.} =
  ## What a table or function gives for the match.
  if by.kind == kTable:
    let key = capture(L, m, 0, first, last)
    if by.t.meta != nil: return getIndex(L, by, key)
    let p = find(by.t, key)
    return (if p == nil: vNil() else: p[])
  if m.level == 0:
    return callValue(L, by, part(m, first, last), vNil(), 1)
  let fn = L.top
  push(L, by)
  let count = pushCaptures(L, m, first, last)
  call(L, fn, count, 1)
  result = move(L.stack[fn])
  L.top = fn

proc strGsub(L: State; base, n: int): int {.nimcall, raises.} =
  let s = checkStr(L, base, n, 1)
  let p = checkStr(L, base, n, 2)
  let kind = optional(L, base, n, 3).kind
  let limit = optionalInt(L, base, n, 4, int64(s.s.len) + 1)
  if kind notin {kInt, kFloat, kStr, kTable, kClosure, kNative}:
    argTypeError(L, base, n, 3, "string/function/table")
  if kind in {kInt, kFloat}: discard checkStr(L, base, n, 3)
  let by = L.stack[base + 2]
  var m {.noinit.}: Matcher
  start(m, s, p)
  let isAnchored = m.patLen > 0 and m.pat[0] == '^'
  var r = ""
  var next = 0
  var i = 0
  var copied = 0                # the text before it is in `r`
  var previous = NoMatch
  var count = 0'i64
  if not isAnchored and limit > 0: prepare(L, m, 0)
  let one = singleByte(m)
  while count < limit:
    i = nextStart(m, i)
    var last = i + 1
    if one:
      if i == m.srcLen: break
    else:
      restart m
      last = match(L, m, i, (if isAnchored: 1 else: 0))
    if last != NoMatch and last != previous:
      inc count
      let v = if by.kind == kStr: by else: replacement(L, m, by, i, last)
      if truthy(v):
        if copied == 0 and r.len == 0: r = takeScratch()
        addBytes(r, at(m.src, copied), i - copied)
        if by.kind == kStr: addExpanded(L, r, m, by.s, i, last)
        elif v.kind == kStr: r.add v.s.s
        elif isNumber(v): r.add numberToText(v)
        else: failNative(L, "invalid replacement value (a " & typeName(v) & ")")
        copied = last
        checkGrowth(L, r.len, next)
      i = last
      previous = last
    elif i < m.srcLen: inc i
    else: break
    if isAnchored: break
  if copied > 0 or r.len > 0:
    checkMemory(L, r.len + m.srcLen - copied)
    addBytes(r, at(m.src, copied), m.srcLen - copied)
    push(L, finished(r))
  else: push(L, vStr(s))
  push(L, vInt(count))
  result = 2

# ---- arithmetic of strings ----

proc strArith(L: State; base, n: int): int {.nimcall, raises.} =
  ## The metamethods of strings: calculates with the numbers in them. If one has none, the other operand decides.
  let op = Op(int(bound(L, base, 0).i))
  let a = optional(L, base, n, 1)
  let b = optional(L, base, n, 2)
  var x = vNil()
  var y = vNil()
  var r = vNil()
  if toNumber(a, x) and toNumber(b, y):
    if op == opUnm: discard tryUnary(op, x, r)
    else: discard tryArith(L, op, x, y, r)
  else:
    let e = if op == opUnm: evUnm else: Event(ord(evAdd) + ord(op) - ord(opAdd))
    let f = if b.kind == kStr: vNil() else: metamethod(L, b, e)
    if f.kind == kNil:
      failNative(L, "attempt to " & eventNames[e] & " a '" & typeName(a) & "' with a '" & typeName(b) & "'")
    r = callValue(L, f, a, b)
  push(L, r)
  result = 1

proc openString*(L: State) =
  let t = library(L, "string")
  register(t, "byte", strByte)
  register(t, "char", strChar)
  register(t, "dump", strDump)
  register(t, "find", strFind)
  register(t, "format", strFormat)
  register(t, "gmatch", strGmatch)
  register(t, "gsub", strGsub)
  register(t, "len", strLen)
  register(t, "lower", strLower)
  register(t, "match", strMatch)
  register(t, "rep", strRep)
  register(t, "reverse", strReverse)
  register(t, "sub", strSub)
  register(t, "upper", strUpper)
  register(t, "pack", strPack)
  register(t, "packsize", strPackSize)
  register(t, "unpack", strUnpack)
  let meta = newTable()
  setStr(meta, "__index", vTable(t))
  for op in [opAdd, opSub, opMul, opMod, opPow, opDiv, opIdiv]:
    let name = "__" & eventNames[Event(ord(evAdd) + ord(op) - ord(opAdd))]
    setStr(meta, name, newNative(name, strArith, @[vInt(ord(op))]))
  setStr(meta, "__unm", newNative("__unm", strArith, @[vInt(ord(opUnm))]))
  L.g.metas[ord(kStr)] = meta
