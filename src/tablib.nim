# The library `table`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, arith, tables, state, vm, args, texts

const MaxCount = 0x7FFFFFFF'i64

type Access = enum acRead, acWrite, acLength

proc checkAccess(L: State; base, n, arg: int; what: set[Access]) {.raises.} =
  ## A table, or a value whose metatable has what is needed.
  if arg <= n and L.stack[base + arg - 1].kind == kTable: return
  let v = optional(L, base, n, arg)
  if arg > n or metatable(L, v) == nil or (acRead in what and metamethod(L, v, evIndex).kind == kNil) or
      (acWrite in what and metamethod(L, v, evNewindex).kind == kNil) or
      (acLength in what and metamethod(L, v, evLen).kind == kNil):
    argTypeError(L, base, n, arg, "table")

proc item(L: State; t: Value; i: int64): Value {.raises.} =
  if t.kind == kTable and t.t.meta == nil: getInt(t.t, i) else: getIndex(L, t, vInt(i))

proc setItem(L: State; t: Value; i: int64; v: Value) {.raises.} =
  if t.kind == kTable and t.t.meta == nil: insertInt(L, t.t, i, v) else: setIndex(L, t, vInt(i), v)

proc hasOnlyItems(t: Value; first, last: int64): bool =
  ## Are these all in the array part of a table without a metatable?
  t.kind == kTable and t.t.meta == nil and first >= 1 and last <= int64(itemCount(t.t))

proc below(a, b: int64): bool {.inline.} = cast[uint64](a) < cast[uint64](b)

proc tabInsert(L: State; base, n: int): int {.nimcall, raises.} =
  checkAccess(L, base, n, 1, {acRead, acWrite, acLength})
  if n == 2 and L.stack[base].kind == kTable:
    let t {.cursor.} = L.stack[base].t
    if t.meta == nil or (not hasEvent(L, t.meta, noLen) and not hasEvent(L, t.meta, noNewindex)):
      insertInt(L, t, length(t) + 1, L.stack[base + 1])
      return 0
  let t = L.stack[base]
  let e = lengthOf(L, t) + 1
  var pos = e
  if n == 3:
    pos = checkInt(L, base, n, 2)
    if not below(pos - 1, e): argError(L, 2, "position out of bounds")
    var i = e
    if i > pos:
      setItem(L, t, i, item(L, t, i - 1))
      dec i
      if hasOnlyItems(t, pos, i):
        shiftUp(t.t, int(pos), int(i))
        i = pos
    while i > pos:
      setItem(L, t, i, item(L, t, i - 1))
      dec i
  elif n != 2: failNative(L, "wrong number of arguments to 'insert'")
  setItem(L, t, pos, L.stack[base + n - 1])
  result = 0

proc tabRemove(L: State; base, n: int): int {.nimcall, raises.} =
  checkAccess(L, base, n, 1, {acRead, acWrite, acLength})
  let t = L.stack[base]
  let size = lengthOf(L, t)
  var pos = optionalInt(L, base, n, 2, size)
  if pos != size and below(size, pos - 1): argError(L, 2, "position out of bounds")
  push(L, item(L, t, pos))
  if pos < size and hasOnlyItems(t, pos, size):
    shiftDown(t.t, int(pos), int(size))
    pos = size
  while pos < size:
    setItem(L, t, pos, item(L, t, pos + 1))
    inc pos
  setItem(L, t, pos, vNil())
  result = 1

proc copyItems(a, b: LuaTable; first, to, count: int) =
  ## Both ranges are in the array parts.
  let isUp = a == b and to > first
  for i in 0 ..< count:
    let k = if isUp: count - 1 - i else: i
    let v = itemAt(a, first - 1 + k)
    noteItem(b, v.kind)
    copyValue(itemAt(b, to - 1 + k), v)

proc tabMove(L: State; base, n: int): int {.nimcall, raises.} =
  let first = checkInt(L, base, n, 2)
  let last = checkInt(L, base, n, 3)
  let to = checkInt(L, base, n, 4)
  let target = if isAbsent(L, base, n, 5): 1 else: 5
  checkAccess(L, base, n, 1, {acRead})
  checkAccess(L, base, n, target, {acWrite})
  let a = L.stack[base]
  let b = L.stack[base + target - 1]
  if last >= first:
    if first <= 0 and last >= high(int64) + first: argError(L, 3, "too many elements to move")
    let count = last - first + 1
    if to > high(int64) - count + 1: argError(L, 4, "destination wrap around")
    if hasOnlyItems(a, first, last) and hasOnlyItems(b, to, to + count - 1): copyItems(a.t, b.t, int(first), int(to), int(count))
    elif to > last or to <= first or (target != 1 and not isEqual(L, a, b)):
      for i in 0'i64 ..< count: setItem(L, b, to + i, item(L, a, first + i))
    else:
      for i in countdown(count - 1, 0'i64): setItem(L, b, to + i, item(L, a, first + i))
  push(L, b)
  result = 1

proc addItem(L: State; s: var string; t: Value; i: int64) {.raises.} =
  let v = item(L, t, i)
  if v.kind == kStr: s.add v.s.s
  elif isNumber(v): s.add numberToText(v)
  else: failNative(L, "invalid value (" & typeName(v) & ") at index " & $i & " in table for 'concat'")

proc joinedLength(t: Value; first, last: int64; sep: int): int =
  ## The length of the text, 0 if it is not easy to say.
  result = 0
  if t.kind != kTable or t.t.meta != nil or first > last: return
  var i = first
  while true:
    let p = findInt(t.t, i)
    if p == nil: return 0
    if p.kind == kStr: result = result + p.s.s.len
    elif p.kind == kInt: result = result + intSize(p.i)
    else: return 0
    if i == last: return
    result = result + sep
    inc i

proc tabConcat(L: State; base, n: int): int {.nimcall, raises.} =
  checkAccess(L, base, n, 1, {acRead, acLength})
  let t = L.stack[base]
  let size = lengthOf(L, t)
  let sep = if isAbsent(L, base, n, 2): "" else: checkString(L, base, n, 2)
  var i = optionalInt(L, base, n, 3, 1)
  let last = optionalInt(L, base, n, 4, size)
  let length = joinedLength(t, i, last, sep.len)
  checkMemory(L, length)
  var s = if length > 0: newStringOfCap(length) else: takeScratch()
  var next = length
  while i < last:
    addItem(L, s, t, i)
    s.add sep
    checkGrowth(L, s.len, next)
    inc i
  if i == last: addItem(L, s, t, i)
  push(L, (if length > 0: vStr(s) else: finished(s)))
  result = 1

proc tabPack(L: State; base, n: int): int {.nimcall, raises.} =
  let t = newTable(n, 1)
  for i in 0 ..< n:
    noteItem(t, L.stack[base + i].kind)
    itemAt(t, i)[] = L.stack[base + i]
  setStr(t, "n", vInt(n))
  push(L, vTable(t))
  result = 1

proc tabUnpack(L: State; base, n: int): int {.nimcall, raises.} =
  let t = optional(L, base, n, 1)
  let first = optionalInt(L, base, n, 2, 1)
  let last = if isAbsent(L, base, n, 3): lengthOf(L, t) else: checkInt(L, base, n, 3)
  if first > last: return 0
  let count = cast[uint64](last) - cast[uint64](first)
  if count >= uint64(MaxCount) or not hasRoom(L, int(count) + 1): failNative(L, "too many results to unpack")
  result = int(count) + 1
  if t.kind == kTable and t.t.meta == nil:
    ensureStack(L, L.top + result)
    for i in 0 ..< result:
      let p = findInt(t.t, first + int64(i))
      if p != nil: L.stack[L.top] = p[] else: L.stack[L.top] = vNil()
      inc L.top
  else:
    for i in 0 ..< result: push(L, item(L, t, first + int64(i)))

# ---- sorting ----

type Sorter = object
  ## Quicksort as in the original, so that a wrong order function is noticed in the same places.
  t, less: Value

proc isBefore(L: State; q: Sorter; a, b: Value): bool {.raises.} =
  if q.less.kind == kNil: isLess(L, a, b) else: callTest(L, q.less, a, b)

proc swapIfLess(L: State; q: Sorter; low, high: int64) {.raises.} =
  let a = item(L, q.t, low)
  let b = item(L, q.t, high)
  if isBefore(L, q, b, a):
    setItem(L, q.t, low, b)
    setItem(L, q.t, high, a)

proc partition(L: State; q: Sorter; low, high: int64; pivot: Value): int64 {.raises.} =
  ## The pivot is at high - 1, a[low] <= pivot <= a[high].
  var i = low
  var j = high - 1
  while true:
    inc i
    var a = item(L, q.t, i)
    while isBefore(L, q, a, pivot):
      if i == high - 1: failNative(L, "invalid order function for sorting")
      inc i
      a = item(L, q.t, i)
    dec j
    var b = item(L, q.t, j)
    while isBefore(L, q, pivot, b):
      if j < i: failNative(L, "invalid order function for sorting")
      dec j
      b = item(L, q.t, j)
    if j < i:
      setItem(L, q.t, high - 1, a)
      setItem(L, q.t, i, pivot)
      return i
    setItem(L, q.t, i, b)
    setItem(L, q.t, j, a)

proc choosePivot(low, high, seed: int64): int64 =
  let quarter = (high - low) div 4
  result = seed mod (quarter * 2) + low + quarter

proc sortRange(L: State; q: Sorter; first, last, startSeed: int64) {.raises.} =
  var low = first
  var high = last
  var seed = startSeed
  while low < high:
    swapIfLess(L, q, low, high)
    if high - low == 1: return
    let p = if high - low < 100 or seed == 0: (low + high) div 2 else: choosePivot(low, high, seed)
    let v = item(L, q.t, p)
    let a = item(L, q.t, low)
    if isBefore(L, q, v, a):
      setItem(L, q.t, p, a)
      setItem(L, q.t, low, v)
    else:
      let b = item(L, q.t, high)
      if isBefore(L, q, b, v):
        setItem(L, q.t, p, b)
        setItem(L, q.t, high, v)
    if high - low == 2: return
    let pivot = item(L, q.t, p)
    setItem(L, q.t, p, item(L, q.t, high - 1))
    setItem(L, q.t, high - 1, pivot)
    let middle = partition(L, q, low, high, pivot)
    var smaller = 0'i64
    if middle - low < high - middle:
      sortRange(L, q, low, middle - 1, seed)
      smaller = middle - low
      low = middle + 1
    else:
      sortRange(L, q, middle + 1, high, seed)
      smaller = high - middle
      high = middle - 1
    if (high - low) div 128 > smaller: seed = (seed * 25214903917'i64 + 11) and 0xFFFFFFF

type Items = ptr UncheckedArray[Value]          # `items[0]` is t[1]

proc isBelow(items: Items; a, b: int64): bool {.inline.} =
  ## Both are numbers or both are strings.
  let x = addr items[int(a) - 1]
  let y = addr items[int(b) - 1]
  if x.kind == kInt and y.kind == kInt: return x.i < y.i
  result = false
  discard tryOrder(x[], y[], true, result)

proc exchange(items: Items; a, b: int64) {.inline.} = swapValues(addr items[int(a) - 1], addr items[int(b) - 1])

proc partitionItems(L: State; items: Items; low, high: int64): int64 {.raises.} =
  ## Like `partition`.
  let pivot = high - 1
  var i = low
  var j = pivot
  while true:
    inc i
    while isBelow(items, i, pivot):
      if i == pivot: failNative(L, "invalid order function for sorting")
      inc i
    dec j
    while isBelow(items, pivot, j):
      if j < i: failNative(L, "invalid order function for sorting")
      dec j
    if j < i:
      exchange(items, pivot, i)
      return i
    exchange(items, i, j)

proc sortItems(L: State; items: Items; first, last, startSeed: int64) {.raises.} =
  ## Like `sortRange` for numbers or strings without an order function: no other code runs, so nothing can change the
  ## table in between, and the values are exchanged in their places.
  var low = first
  var high = last
  var seed = startSeed
  while low < high:
    if isBelow(items, high, low): exchange(items, low, high)
    if high - low == 1: return
    let p = if high - low < 100 or seed == 0: (low + high) div 2 else: choosePivot(low, high, seed)
    if isBelow(items, p, low): exchange(items, p, low)
    elif isBelow(items, high, p): exchange(items, p, high)
    if high - low == 2: return
    exchange(items, p, high - 1)
    let middle = partitionItems(L, items, low, high)
    var smaller = 0'i64
    if middle - low < high - middle:
      sortItems(L, items, low, middle - 1, seed)
      smaller = middle - low
      low = middle + 1
    else:
      sortItems(L, items, middle + 1, high, seed)
      smaller = high - middle
      high = middle - 1
    if (high - low) div 128 > smaller: seed = (seed * 25214903917'i64 + 11) and 0xFFFFFFF

proc isSimple(t: LuaTable; count: int64): bool =
  ## Are the first `count` entries in the array part, and all of them numbers or all of them strings?
  if t.meta != nil or int64(itemCount(t)) < count: return false
  let wantsText = itemAt(t, 0).kind == kStr
  for i in 0 ..< int(count):
    if itemAt(t, i).kind == kStr:
      if not wantsText: return false
    elif wantsText or not isNumber(itemAt(t, i)[]): return false
  result = true

proc tabSort(L: State; base, n: int): int {.nimcall, raises.} =
  checkAccess(L, base, n, 1, {acRead, acWrite, acLength})
  let count = lengthOf(L, L.stack[base])
  if count > 1:
    if count >= MaxCount: argError(L, 1, "array too big")
    if not isAbsent(L, base, n, 2): checkFunction(L, base, n, 2)
    elif L.stack[base].kind == kTable and isSimple(L.stack[base].t, count):
      sortItems(L, L.stack[base].t.e.items, 1, count, 0)
      return 0
    sortRange(L, Sorter(t: L.stack[base], less: optional(L, base, n, 2)), 1, count, 0)
  result = 0

proc openTable*(L: State) =
  let t = library(L, "table")
  register(t, "insert", tabInsert)
  register(t, "remove", tabRemove)
  register(t, "move", tabMove)
  register(t, "concat", tabConcat)
  register(t, "pack", tabPack)
  register(t, "unpack", tabUnpack)
  register(t, "sort", tabSort)
