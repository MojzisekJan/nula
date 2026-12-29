# Finalizers, weak tables and cycles.
#
# Memory is freed by reference counts and the collector of cycles in Nimony, but neither knows what `__gc` and `__mode`
# mean. A table with a finalizer stays in the list `Global.final`, and weak tables hold real references. A collection
# marks all values that a script can still reach, and then
#
#   - removes the entries of weak tables whose key or value was not reached,
#   - moves the tables with a finalizer that were not reached to `Global.pending`, where the interpreter calls them.
#
# The collector of cycles then only looks at what was not reached, see `collectGarbage`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, tables, state

const MinObjects* = 2000         ## new objects before a collection starts by itself

var epoch = 0'i32               ## number of the last marking, of all states together

type
  Pile = object
    ## Values whose contents are not marked yet. It changes no counts.
    values: ptr UncheckedArray[Value]
    len, room: int

  Marker = object
    epoch: int32
    isThorough: bool            ## also for finalizers and weak tables
    count: int
    gray: Pile
    weakValues: seq[LuaTable]
    weakKeys: seq[LuaTable]     ## a value is reached through its key
    weakBoth: seq[LuaTable]

proc add(p: var Pile; v: ptr Value) {.inline, nodestroy.} =
  if p.len == p.room:
    p.values = resizedItems(p.values, p.room, max(256, p.room * 2))
    if p.values == nil: noMemory()
    p.room = max(256, p.room * 2)
  copyWords(addr p.values[p.len], v)
  inc p.len

proc newMarker(isThorough: bool): Marker =
  inc epoch
  result = Marker(epoch: epoch, isThorough: isThorough, count: 0, gray: Pile(values: nil, len: 0, room: 0),
    weakValues: @[], weakKeys: @[], weakBoth: @[])

proc forgetKey(n: ptr Node) =
  ## A removed entry has its key so that a loop can go on behind it, which needs another reference to the key. A short
  ## string stays: a script can make the same text again and go on with that.
  if n.kind >= kkStr and (n.kind != kkStr or n.s.s.len > LongText) and not hasMoreRefs(keyOf(n), 2):
    setKey(n, vLight(0'u))

proc forgetKeys(t: LuaTable) =
  for i in 0 ..< nodeCount(t):
    let n = nodeAt(t, i)
    if n.val.kind == kNil: forgetKey(n)

proc mark(m: var Marker; v: ptr Value) {.nodestroy.} =
  case v.kind
  of kTable:
    if v.t.e.mark == m.epoch: return
    v.t.e.mark = m.epoch
    if isPlain(v.t):
      if m.isThorough: forgetKeys v.t
      inc m.count
      return
  of kClosure:
    if v.cl.up.mark == m.epoch: return
    v.cl.up.mark = m.epoch
  of kNative:
    if v.nat.mark == m.epoch: return
    v.nat.mark = m.epoch
  of kUserdata:
    if v.ud.mark == m.epoch: return
    v.ud.mark = m.epoch
  of kThread:
    if v.th.mark == m.epoch: return
    v.th.mark = m.epoch
  of kCell:
    if v.cell == nil: return
  else: return
  inc m.count
  add(m.gray, v)

proc mark(m: var Marker; t: LuaTable) {.nodestroy.} =
  var v {.noinit.}: Value
  v = Value(kind: kTable, t: t)
  mark(m, addr v)

proc mark(m: var Marker; th: State) {.nodestroy.} =
  var v {.noinit.}: Value
  v = Value(kind: kThread, th: th)
  mark(m, addr v)

proc isDead(m: Marker; v: Value): bool =
  ## Strings are values, they are never removed.
  case v.kind
  of kTable: v.t.e.mark != m.epoch
  of kClosure: v.cl.up.mark != m.epoch
  of kNative: v.nat.mark != m.epoch
  of kUserdata: v.ud.mark != m.epoch
  of kThread: v.th.mark != m.epoch
  else: false

proc markKey(m: var Marker; n: ptr Node) {.nodestroy.} =
  var k {.noinit.}: Value
  readKey(addr k, n)
  mark(m, addr k)

proc markArray(m: var Marker; t: LuaTable) =
  for i in 0 ..< itemCount(t): mark(m, itemAt(t, i))

proc markTable(L: State; m: var Marker; t: LuaTable) =
  if m.isThorough: forgetKeys t
  var hasWeakKeys = false
  var hasWeakValues = false
  if t.meta != nil:
    mark(m, t.meta)
    let mode = if m.isThorough: findStr(t.meta, L.g.names[ord(evMode)]) else: nil
    if mode != nil and mode.kind == kStr:
      for c in mode.s.s:
        if c == 'k': hasWeakKeys = true
        if c == 'v': hasWeakValues = true
  if hasWeakKeys and hasWeakValues: m.weakBoth.add t
  elif hasWeakKeys:
    markArray(m, t)
    m.weakKeys.add t
  else:
    if hasWeakValues: m.weakValues.add t
    else: markArray(m, t)
    for i in 0 ..< nodeCount(t):
      if nodeAt(t, i).val.kind != kNil:
        if nodeAt(t, i).kind > kkStr: markKey(m, nodeAt(t, i))
        if not hasWeakValues: mark(m, addr nodeAt(t, i).val)

proc shortenStack(th: State) =
  ## After a deep recursion each collection would go through the whole stack. The block stays where it is.
  const Long = 1000
  if th.stack.len < Long: return
  var used = th.top
  for i in 0 ..< th.nf:
    let f = addr th.frames[i]
    if f.kind == fkLua: used = max(used, int(f.base) + th.stack[int(f.fn)].cl.p.maxStack)
  let size = 2 * (used + Spare)
  if size < th.stack.len div 2: shrink(th.stack, size)

proc markThread(m: var Marker; th: State) =
  let top = min(th.top, th.stack.len)
  for i in 0 ..< top: mark(m, addr th.stack[i])
  shortenStack(th)
  for i in top ..< th.stack.len:        # places that no function uses any more, most of them are nil already
    if th.stack[i].kind != kNil: setNil(addr th.stack[i])
  mark(m, addr th.err)
  if th.hooks != nil: mark(m, addr th.hooks.fn)

proc propagate(L: State; m: var Marker) =
  while m.gray.len > 0:
    dec m.gray.len
    let v = addr m.gray.values[m.gray.len]
    case v.kind                 # `v` is overwritten by the first new value
    of kTable: markTable(L, m, v.t)
    of kClosure:
      let c {.cursor.} = v.cl
      for i in 0 ..< c.up.len:
        if c.up.data[i] != nil: mark(m, addr c.up.data[i].v)
    of kNative:
      let n {.cursor.} = v.nat
      for i in 0 ..< n.up.len: mark(m, addr n.up[i])
    of kUserdata:
      if v.ud.meta != nil: mark(m, v.ud.meta)
    of kThread: markThread(m, v.th)
    of kCell: mark(m, addr v.cell.v)
    else: discard

proc markValuesOfKeys(m: var Marker; t: LuaTable; backwards: bool): bool =
  ## Marks the values whose keys were reached.
  result = false
  let last = nodeCount(t) - 1
  for j in 0 .. last:
    let i = if backwards: last - j else: j
    if nodeAt(t, i).val.kind != kNil and isDead(m, nodeAt(t, i).val) and not isDead(m, keyOf(nodeAt(t, i))):
      mark(m, addr nodeAt(t, i).val)
      result = true

proc converge(L: State; m: var Marker) =
  ## A value can reach the key of another entry, so this goes on until nothing changes.
  propagate(L, m)
  var isChanged = true
  var backwards = false
  while isChanged:
    isChanged = false
    var i = 0
    while i < m.weakKeys.len:
      let t = m.weakKeys[i]
      if markValuesOfKeys(m, t, backwards):
        propagate(L, m)
        isChanged = true
      inc i
    backwards = not backwards

proc clearValues(m: Marker; list: seq[LuaTable]; first: int) =
  for j in first ..< list.len:
    let t = list[j]
    for i in 0 ..< itemCount(t):
      if isDead(m, itemAt(t, i)[]): itemAt(t, i)[] = vNil()
    for i in 0 ..< nodeCount(t):
      let n = nodeAt(t, i)
      if isDead(m, n.val):
        n.val = vNil()
        forgetKey(n)

proc clearKeys(m: Marker; list: seq[LuaTable]) =
  for j in 0 ..< list.len:
    let t = list[j]
    for i in 0 ..< nodeCount(t):
      if isDead(m, keyOf(nodeAt(t, i))):
        setKey(nodeAt(t, i), vLight(0'u))       # the place stays in use, so that searches go on behind it
        nodeAt(t, i).val = vNil()

proc takeFinal(L: State; m: Marker) =
  ## Finds the tables to finalize, the youngest first.
  let g = L.g
  var kept = 0
  for i in countdown(g.final.len - 1, 0):
    if g.final[i].e.mark != m.epoch:
      g.final[i].e.isFinal = false
      let t = g.final[i]
      g.pending.add t
  for i in 0 ..< g.final.len:
    if g.final[i].e.isFinal:
      if i != kept: g.final[kept] = g.final[i]
      inc kept
  shrink(g.final, kept)

proc markRoots(L: State; m: var Marker) =
  let g = L.g
  mark(m, g.globals)
  mark(m, g.registry)
  for i in 0 ..< g.metas.len:
    if g.metas[i] != nil: mark(m, g.metas[i])
  for i in 0 ..< g.pending.len:
    if g.pending[i] != nil: mark(m, g.pending[i])
  mark(m, g.main)
  mark(m, L)

proc collect*(L: State) =
  ## Marks everything, empties weak tables and fills `Global.pending`.
  let g = L.g
  var m = newMarker(true)
  markRoots(L, m)
  converge(L, m)
  clearValues(m, m.weakValues, 0)
  clearValues(m, m.weakBoth, 0)
  let values = m.weakValues.len
  let both = m.weakBoth.len
  let first = g.pending.len
  takeFinal(L, m)
  for i in first ..< g.pending.len: mark(m, g.pending[i])
  converge(L, m)
  clearKeys(m, m.weakKeys)
  clearKeys(m, m.weakBoth)
  clearValues(m, m.weakValues, values)
  clearValues(m, m.weakBoth, both)
  g.countdown = max(MinObjects, m.count * 8)
  freeItems(m.gray.values, m.gray.room)

proc collectGarbage*(L: State; isThorough, wantsCycles: bool; finish: proc (L: State) {.nimcall.}) =
  ## `L.top` must be behind all values in use. `isThorough`: also weak tables and finalizers, which `finish` calls.
  ## The collector of cycles would go through all data that lost a reference since the last time, some of it more than
  ## once. It is faster to mark what is in use, then it only has to look at the rest.
  var isMarked = false
  if isThorough:
    collect(L)
    isMarked = L.g.pending.len == 0
    if not isMarked: finish(L)
  if wantsCycles:
    if not isMarked:
      var m = newMarker(false)
      markRoots(L, m)
      propagate(L, m)
      freeItems(m.gray.values, m.gray.room)
    reached = epoch
    collectCycles(L.g)

proc setMeta*(L: State; v: Value; m: LuaTable) =
  ## The metatable of a table or userdata, for the other types the one that all their values share.
  let g = L.g
  if v.kind == kTable:
    v.t.link.t = m
    if m == nil: return
    v.t.e.hasCycles = true
    if not v.t.e.isFinal and not g.isClosing and hasEvent(L, m, noGc):
      v.t.e.isFinal = true
      g.final.add v.t
      g.needsMarks = true
    elif hasEvent(L, m, noMode): g.needsMarks = true
  elif v.kind == kUserdata: v.ud.link.t = m
  else:
    let group = case v.kind
      of kFalse, kTrue: {kFalse, kTrue}
      of kInt, kFloat: {kInt, kFloat}
      of kClosure, kNative: {kClosure, kNative}
      else: {v.kind}
    for kind in group: g.metas[ord(kind)] = m
