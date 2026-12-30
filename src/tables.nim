# The table of Lua: an array part for the keys 1 .. arr.len and a hash part.
#
# The manual allows every border as the length of a table with nil inside, but programs rely on the one that they get.
# So the sizes of both parts, the moment when they change, and the search for the length are the ones of the original:
#
#   - A new key goes to the hash part. When that has no free node, both parts get new sizes. The array part becomes the
#     largest power of 2 so that more than half of its places are in use, the hash part takes the rest.
#   - A constructor makes the array part as large as the number of its items.
#   - `limit` is where the last search for the length has ended. It is at most `arr.len`.
#
# The hash part is a chained table without separate lists (Brent's variation): a colliding key goes to the last free
# node, and a node that is not in its main place gives way. `next` is the distance to the next node of the chain.
# A removed entry keeps its key with a nil value until the next change of the size, which lets a loop assign nil.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std/syncio
import value, numbers, files, bytes
from texts import shortText

const MaxBits = 31              ## log2 of the largest array part

proc noMemory*() {.noinline, noreturn.} =
  complain("not enough memory\n")
  quit 1

proc allocNodes(t: LuaTable; n: int) =
  ## Room for `n` keys, all free. What was there before belongs to the caller.
  if n == 0:
    t.e.nodes = nil
    t.e.numNodes = 0'u32
    t.e.lastFree = 0'u32
    return
  var size = 1
  while size < n: size = size * 2
  t.e.nodes = cast[ptr UncheckedArray[Node]](alloc(size * sizeof(Node)))
  if t.e.nodes == nil: noMemory()
  zeroMem(t.e.nodes, size * sizeof(Node))
  t.e.numNodes = uint32(size)
  t.e.lastFree = uint32(size)

proc allocItems(t: LuaTable; n: int) =
  ## `n` places in the array part. The new ones are nil, which is all zero bits.
  let before = itemCount(t)
  if n == 0:
    freeItems(t.e.items, before)
    t.e.items = nil
  else:
    t.e.items = resizedItems(t.e.items, before, n)
    if t.e.items == nil: noMemory()
    if n > before: zeroMem(itemAt(t, before), (n - before) * sizeof(Value))
  t.e.numItems = uint32(n)
  t.e.limit = uint32(n)

proc newTable*(items = 0; fields = 0): LuaTable =
  result = LuaTable(e: Entries(items: nil, nodes: nil, numItems: 0'u32, numNodes: 0'u32, limit: 0'u32, lastFree: 0'u32,
    mark: 0'i32, missing: {}, isFinal: false, hasRefs: false, hasCycles: false), link: MetaRef(t: nil))
  if items > 0: allocItems(result, items)
  if fields > 0: allocNodes(result, fields)

# ---- search ----

proc after(n: ptr Node): ptr Node {.inline.} =
  ## The next node of the chain.
  cast[ptr Node](cast[int](n) + int(n.next) * sizeof(Node))

proc modulo(t: LuaTable; h: uint): int {.inline.} = int(h mod (uint(nodeCount(t) - 1) or 1'u))

proc hashFloat(f: float): uint =
  let bits = cast[uint64](f)
  let exponent = int(bits shr 52 and 2047'u64)
  if exponent > 0 and exponent < 2047:          # the usual case, with the result of the calculation below
    let m = int64(((bits and 0xFFFFFFFFFFFFF'u64) or 0x10000000000000'u64) shr 22)
    let v = cast[uint](exponent - 1022 + (if f < 0.0: -m else: m)) and 0xFFFFFFFF'u
    return if v <= 0x7FFFFFFF'u: v else: 0xFFFFFFFF'u - v
  var m = 0.0
  let e = exponentOf(f, m)
  if f != f or f == 1.0 / 0.0 or f == -1.0 / 0.0: return 0'u
  let u = (cast[uint](e) + cast[uint](int64(m * 2147483648.0))) and 0xFFFFFFFF'u
  result = if u <= 0x7FFFFFFF'u: u else: 0xFFFFFFFF'u - u

proc objectPlace(t: LuaTable; p: uint): int {.inline.} =
  ## Object addresses are aligned. Mix the high bits down before masking off the index.
  let mixed = (uint64(p) * 0x9E3779B97F4A7C15'u64) shr 32
  result = int(mixed and uint64(nodeCount(t) - 1))

proc mainPlace(t: LuaTable; k: Value): int =
  case k.kind
  of kStr: int(hashOf(k.s) and uint(nodeCount(t) - 1))
  of kInt: modulo(t, cast[uint](k.i))
  of kFloat: modulo(t, hashFloat(k.f))
  of kFalse: 0
  of kTrue: 1 and (nodeCount(t) - 1)
  else: objectPlace(t, address(k))

proc mainPlace(t: LuaTable; n: ptr Node): int {.nodestroy.} =
  var k {.noinit.}: Value
  readKey(addr k, n)
  result = mainPlace(t, k)

proc tagOf(h: uint): uint16 {.alwaysInline.} = uint16((h shr 20) and 0xFFFF'u)

proc hasText(n: ptr Node; k: StrObj): bool {.noinline.} =
  ## Has another object with the text of `k`? The tags of the two are equal.
  n.kind == kkStr and n.s.h == k.h and n.s.s == k.s

proc findInChain(first: ptr Node; k: StrObj; h: uint): ptr Value {.noinline.} =
  let tag = tagOf(h)
  var n = first
  while true:
    if cast[uint](n.s) == cast[uint](k):
      if n.kind == kkStr: return addr n.val
    elif n.tag == tag and hasText(n, k): return addr n.val
    if n.next == 0'i32: return nil
    n = after(n)

proc findStr*(t: LuaTable; k: StrObj): ptr Value {.inline.} =
  ## The place of the value, nil if the key was never there.
  if unlikely(nodeCount(t) == 0): return nil
  let h = hashOf(k)
  let n = nodeAt(t, int(h and uint(nodeCount(t) - 1)))
  if likely(cast[uint](n.s) == cast[uint](k) and n.kind == kkStr): addr n.val
  else: findInChain(n, k, h)

proc findIntNode(t: LuaTable; k: int64): ptr Value =
  if nodeCount(t) == 0: return nil
  var n = nodeAt(t, modulo(t, cast[uint](k)))
  while true:
    if n.kind == kkInt and n.i == k: return addr n.val
    if n.next == 0'i32: return nil
    n = after(n)

proc findFarInt(t: LuaTable; k: int64): ptr Value {.noinline.} =
  if uint64(k - 1) < uint64(itemCount(t)):
    t.e.limit = uint32(k)       # probably the length is here now
    result = itemAt(t, int(k - 1))
  else: result = findIntNode(t, k)

proc findInt*(t: LuaTable; k: int64): ptr Value {.inline.} =
  if likely(uint64(k - 1) < uint64(t.e.limit)): itemAt(t, int(k - 1))
  else: findFarInt(t, k)

proc findObject*(t: LuaTable; k: Value): ptr Value =
  ## Keys that compare by identity, from kTable on.
  if nodeCount(t) == 0: return nil
  let p = cast[uint](k.s)
  var n = nodeAt(t, objectPlace(t, p))
  while true:
    if cast[uint](n.s) == p and ord(n.kind) == ord(k.kind): return addr n.val
    if n.next == 0'i32: return nil
    n = after(n)

proc findOther(t: LuaTable; k: Value): ptr Value {.nodestroy.} =
  if nodeCount(t) == 0: return nil
  var key {.noinit.}: Value
  var n = nodeAt(t, mainPlace(t, k))
  while true:
    readKey(addr key, n)
    if key.kind == k.kind and rawEquals(key, k): return addr n.val
    if n.next == 0'i32: return nil
    n = after(n)

proc putFarInt(t: LuaTable; k: int64; v: ptr Value; isTemporary: bool): bool {.noinline.} =
  let place = findFarInt(t, k)
  if place == nil: return false
  noteItem(t, v.kind)
  putValue(place, v, isTemporary)
  result = true

proc putInt*(t: LuaTable; k: int64; v: ptr Value; isTemporary: bool): bool {.alwaysInline.} =
  ## t[k] = v if the key is there.
  if unlikely(uint64(k - 1) >= uint64(t.e.limit)): return putFarInt(t, k, v, isTemporary)
  let place = itemAt(t, int(k - 1))
  if v.kind < kStr and not t.e.hasRefs: copyWords(place, v)
  else:
    noteItem(t, v.kind)
    putValue(place, v, isTemporary)
  result = true

proc find*(t: LuaTable; k: Value): ptr Value =
  case k.kind
  of kStr: findStr(t, k.s)
  of kInt: findInt(t, k.i)
  of kNil: nil
  of kTable .. kCell: findObject(t, k)
  of kFloat:
    var i = 0'i64
    if floatToInt(k.f, i): findInt(t, i) else: findOther(t, k)
  else: findOther(t, k)

proc store*(t: LuaTable; place: ptr Value; v: Value) =
  ## `place` is an entry of `t`.
  noteItem(t, v.kind)
  place[] = v

proc get*(t: LuaTable; k: Value): Value =
  let p = find(t, k)
  result = if p == nil: vNil() else: p[]

proc getInt*(t: LuaTable; k: int64): Value =
  let p = findInt(t, k)
  result = if p == nil: vNil() else: p[]

proc getStr*(t: LuaTable; k: string): Value = get(t, shortText(k))

# ---- change ----

proc setKey*(n: ptr Node; k: Value) {.nodestroy.} =
  if k.kind >= kStr: incRef(k)
  let isOld = n.kind >= kkStr
  var old {.noinit.}: Value
  if isOld: readKey(addr old, n)
  writeKey(n, addr k)
  if isOld: `=destroy`(old)

proc copyKey*(d: ptr Value; n: ptr Node) {.nodestroy.} =
  var k {.noinit.}: Value
  readKey(addr k, n)
  copyValue(d, addr k)

proc keyOf*(n: ptr Node): Value =
  result = vNil()
  copyKey(addr result, n)

proc forgetKey(n: ptr Node) {.nodestroy.} =
  ## The key is somewhere else now.
  let none = Value(kind: kNil)
  writeKey(n, addr none)

proc freeNode(t: LuaTable): int =
  ## A node without a key, or -1.
  while t.e.lastFree > 0'u32:
    t.e.lastFree = t.e.lastFree - 1'u32
    let i = int(t.e.lastFree)
    if nodeAt(t, i).kind == kkNil: return i
  result = -1

proc rehash(t: LuaTable; extra: Value) {.noinline.}

proc memoryToAdd*(t: LuaTable): int =
  ## The bytes that the next new key may need, 0 for a small table and while there are free nodes.
  let size = itemCount(t) + nodeCount(t)
  if size < 4096: return 0
  while t.e.lastFree > 0'u32:
    if nodeAt(t, int(t.e.lastFree) - 1).kind == kkNil: return 0
    t.e.lastFree = t.e.lastFree - 1'u32
  result = size * 2 * sizeof(Node)

proc newNode(t: LuaTable; k: Value): ptr Node =
  ## The place for a key that is not there, in its chain. Nil if there is no room. The value of the node is nil, but it may
  ## have an old key.
  if nodeCount(t) == 0: return nil
  var place = mainPlace(t, k)
  if nodeAt(t, place).val.kind != kNil:
    let free = freeNode(t)
    if free < 0: return nil
    let main = nodeAt(t, place)
    let target = nodeAt(t, free)
    var other = mainPlace(t, main)
    if other != place:                    # the node there is not in its main place and gives way
      while other + int(nodeAt(t, other).next) != place: other = other + int(nodeAt(t, other).next)
      nodeAt(t, other).next = int32(free - other)
      copyWords(addr target.val, addr main.val)
      moveKey(target, main)
      target.tag = main.tag
      target.next = if main.next != 0'i32: int32(int(main.next) + place - free) else: 0'i32
      main.next = 0'i32
      forgetKey(main)
      forget(addr main.val)
    else:
      target.next = if main.next != 0'i32: int32(place + int(main.next) - free) else: 0'i32
      main.next = int32(free - place)
      place = free
  result = nodeAt(t, place)
  if k.kind == kStr: result.tag = tagOf(hashOf(k.s))

proc addKey*(t: LuaTable; k: Value; v: ptr Value; isTemporary: bool) =
  ## Adds a key that is not there. Float keys with the value of an integer are integers here.
  if v.kind == kNil: return
  # A constructor usually fills empty nodes directly, without a collision or a change of size.
  if k.kind == kStr and nodeCount(t) != 0:
    let h = hashOf(k.s)
    let target = nodeAt(t, int(h and uint(nodeCount(t) - 1)))
    if target.kind == kkNil:
      t.e.missing = {}
      noteField(t, v.kind)
      incRef(k)
      writeKey(target, addr k)
      target.tag = tagOf(h)
      putValue(addr target.val, v, isTemporary)
      return
  let n = newNode(t, k)
  if n == nil:
    rehash(t, k)
    let p = find(t, k)
    if p != nil:
      noteItem(t, v.kind)
      putValue(p, v, isTemporary)
    else: addKey(t, k, v, isTemporary)
    return
  if k.kind == kStr: t.e.missing = {}
  noteField(t, k.kind)
  noteField(t, v.kind)
  setKey(n, k)
  putValue(addr n.val, v, isTemporary)

proc addKey(t: LuaTable; k, v: Value) =
  var copy = v
  addKey(t, k, addr copy, true)

proc resize(t: LuaTable; items, fields: int) {.nodestroy.} =
  ## Values and keys only move to other places, so no count changes.
  budget = budget - (items * sizeof(Value) + fields * sizeof(Node)) shr 8
  var key {.noinit.}: Value
  let old = t.e.nodes
  let oldCount = nodeCount(t)
  allocNodes(t, fields)
  let before = itemCount(t)
  if items < before:
    for i in items ..< before:
      if itemAt(t, i).kind != kNil:
        let n = newNode(t, vInt(i + 1))
        setKey(n, vInt(i + 1))
        copyWords(addr n.val, itemAt(t, i))
  if items != before: allocItems(t, items)
  t.e.limit = uint32(items)
  if old == nil: return
  for i in 0 ..< oldCount:
    let n = addr old[i]
    if n.val.kind == kNil:
      if n.kind >= kkStr: dropKey(n)
    elif n.kind == kkInt and uint64(n.i - 1) < uint64(items):
      noteItem(t, n.val.kind)
      copyWords(itemAt(t, int(n.i - 1)), addr n.val)
    else:
      readKey(addr key, n)
      let place = newNode(t, key)
      writeKey(place, addr key)
      copyWords(addr place.val, addr n.val)
  dealloc(old)

proc binaryLog(k: int): int =
  ## Rounded up.
  result = 0
  while (1 shl result) < k: inc result

proc rehash(t: LuaTable; extra: Value) {.noinline.} =
  ## New sizes for the present keys and `extra`.
  var counts = default(array[MaxBits + 1, int])         # of integers in 2^(i - 1) + 1 .. 2^i
  var integers = 0
  var total = 1
  var slice = 0
  for i in 0 ..< itemCount(t):
    if i + 1 > 1 shl slice: inc slice
    if itemAt(t, i).kind != kNil:
      inc counts[slice]
      inc integers
      inc total
  for i in 0 .. nodeCount(t):
    var isInteger = extra.kind == kInt
    var k = if isInteger: extra.i else: 0'i64
    if i < nodeCount(t):
      let n = nodeAt(t, i)
      if n.val.kind == kNil: continue
      inc total
      isInteger = n.kind == kkInt
      if isInteger: k = n.i
    if isInteger and k >= 1 and k <= 1'i64 shl MaxBits:
      inc counts[binaryLog(int(k))]
      inc integers
  var size = 0
  var inArray = 0
  var sum = 0
  var i = 0
  while i <= MaxBits and integers > (1 shl i) div 2:
    sum = sum + counts[i]
    if sum > (1 shl i) div 2:
      size = 1 shl i
      inArray = sum
    inc i
  resize(t, size, total - inArray)

proc setInt*(t: LuaTable; k: int64; v: Value) =
  let p = findInt(t, k)
  if p != nil: store(t, p, v) else: addKey(t, vInt(k), v)

proc setStr*(t: LuaTable; k: StrObj; v: Value) =
  let p = findStr(t, k)
  if p != nil: store(t, p, v) else: addKey(t, vStr(k), v)

proc set*(t: LuaTable; k, v: Value) =
  ## `k` is neither nil nor NaN.
  let p = find(t, k)
  if p != nil: store(t, p, v)
  else:
    var i = 0'i64
    if k.kind == kFloat and floatToInt(k.f, i): addKey(t, vInt(i), v) else: addKey(t, k, v)

# ---- texts of the program ----

# Constants, names of library functions and of metamethods with the same text are one object in all chunks, so a search
# for a field nearly always finds the same address and does not look at the text.
const
  LongText* = 40          ## not worth sharing between chunks
  FewTexts = 1024
var shared: LuaTable = nil
var textLimit = FewTexts

proc forgetTexts() =
  ## Keeps the texts that something else refers to.
  let old = shared
  shared = newTable()
  var count = 0
  for i in 0 ..< nodeCount(old):
    let n = nodeAt(old, i)
    if n.val.kind == kStr and hasMoreRefs(n.val, 2):
      set(shared, n.val, n.val)
      inc count
  textLimit = max(FewTexts, 2 * count)

proc sharedText*(v: Value): Value =
  ## The same text as `v`, a string.
  if v.s.s.len > LongText: return v
  if shared == nil: shared = newTable()
  let p = findStr(shared, v.s)
  if p != nil: return p[]
  if nodeCount(shared) >= 2 * textLimit: forgetTexts()
  set(shared, v, v)
  result = v

proc dropTexts*() = shared = nil

proc setStr*(t: LuaTable; k: string; v: Value) = set(t, sharedText(vStr(k)), v)

proc reserveItems*(t: LuaTable; n: int) =
  ## The array part gets at least `n` places.
  if n > itemCount(t):
    let fields = nodeCount(t)
    resize(t, n, fields)

proc shiftUp*(t: LuaTable; first, last: int) =
  ## t[first + 1 .. last] = t[first .. last - 1], all in the array part. Then t[first] is nil.
  if first >= last: return
  setNil(itemAt(t, last - 1))
  moveMem(itemAt(t, first), itemAt(t, first - 1), (last - first) * sizeof(Value))
  forget(itemAt(t, first - 1))

proc shiftDown*(t: LuaTable; first, last: int) =
  ## t[first .. last - 1] = t[first + 1 .. last], all in the array part. Then t[last] is nil.
  if first >= last: return
  setNil(itemAt(t, first - 1))
  moveMem(itemAt(t, first - 1), itemAt(t, first), (last - first) * sizeof(Value))
  forget(itemAt(t, last - 1))

# ---- length and traversal ----

proc isPowerOf2(n: int): bool {.inline.} = (n and (n - 1)) == 0

proc border(t: LuaTable; first, last: int): int =
  ## Between `first`, which is 0 or a key in use, and `last`, which is free.
  result = first
  var j = last
  while j - result > 1:
    let m = (result + j) div 2
    if itemAt(t, m - 1).kind == kNil: j = m else: result = m

proc isUsed(t: LuaTable; k: int64): bool =
  let p = findIntNode(t, k)
  result = p != nil and p.kind != kNil

proc searchHash(t: LuaTable; first: int64): int64 =
  ## `first` + 1 is in use.
  var i = 0'i64
  var j = max(first, 1'i64)
  while true:
    i = j
    if j > high(int64) div 2:
      if isUsed(t, high(int64)): return high(int64)
      j = high(int64)
      break
    j = j * 2
    if not isUsed(t, j): break
  while j - i > 1:
    let m = i + (j - i) div 2
    if isUsed(t, m): i = m else: j = m
  result = i

proc length*(t: LuaTable): int64 =
  ## A border: t[result] is not nil (or result is 0) and t[result + 1] is nil.
  let size = itemCount(t)
  let limit = int(t.e.limit)
  if limit > 0 and itemAt(t, limit - 1).kind == kNil:
    if limit >= 2 and itemAt(t, limit - 2).kind != kNil:
      if isPowerOf2(size) and not isPowerOf2(limit - 1): t.e.limit = uint32(limit - 1)
      return int64(limit - 1)
    let b = border(t, 0, limit)
    if isPowerOf2(size) and b > size div 2: t.e.limit = uint32(b)
    return int64(b)
  if limit < size:
    if itemAt(t, limit).kind == kNil: return int64(limit)
    if itemAt(t, size - 1).kind == kNil:
      t.e.limit = uint32(border(t, limit, size))
      return int64(t.e.limit)
  if not isUsed(t, int64(size) + 1): return int64(size)
  result = searchHash(t, int64(size))

proc indexOf(t: LuaTable; k: Value): int =
  ## The number of the entry behind the one of `k`, -1 if there is no such key.
  if k.kind == kNil: return 0
  var i = 0'i64
  let isInt = k.kind == kInt or (k.kind == kFloat and floatToInt(k.f, i))
  if k.kind == kInt: i = k.i
  if isInt and uint64(i - 1) < uint64(itemCount(t)): return int(i)
  let p = if isInt: findIntNode(t, i) else: find(t, k)
  if p == nil: return -1
  let offset = cast[int](p) - cast[int](nodeAt(t, 0))
  result = itemCount(t) + offset div sizeof(Node) + 1

proc next*(t: LuaTable; k: Value; key, val: ptr Value): bool =
  ## Writes the entry behind `k`. A nil key means that there is none. False if `k` is not a key of the table.
  var i = indexOf(t, k)
  if i < 0: return false
  while i < itemCount(t):
    if itemAt(t, i).kind != kNil:
      setInt(key, i + 1)
      copyValue(val, itemAt(t, i))
      return true
    inc i
  i = i - itemCount(t)
  while i < nodeCount(t):
    let n = nodeAt(t, i)
    if n.val.kind != kNil:
      copyKey(key, n)
      copyValue(val, addr n.val)
      return true
    inc i
  setNil(key)
  result = true
