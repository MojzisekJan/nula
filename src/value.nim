# Lua values and every type that a value can refer to.
#
# A value is an object variant of 16 bytes, one branch for each kind. Numbers, booleans and nil live inside, the others
# are counted refs. Measured with 10 million assignments between registers, in instructions for one assignment:
#
#                                           number   table (arc)   table (orc)   memory of a cycle
#   variant, hooks made by the compiler       33         34            53        freed
#   kind + bool variant, one base class       26         29            47        not measured
#   the first variant with the hooks below    22     not measured      47        freed
#   kind + int64, casts to the refs           23         30            49        lost: the collector follows only refs
#
# The hooks below test the kind once, so numbers change no count, and an assignment of a number needs 12 instructions.
#
# Memory management is `--mm:orc`. Closures refer to themselves through their upvalues all the time, so cycles must be
# freed, which `arc` and `atomicArc` never do. `yrc` frees them too, but it is made for threads: 68 instead of 47
# instructions for the assignment of a table. A Lua state belongs to one thread, so its atomic counters bring nothing.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import opcodes, files, bytes

type
  Kind* {.size: sizeof(uint64).} = enum
    kNil, kFalse, kTrue, kInt, kFloat,
    kLight,             ## an address that identifies something
    kStr, kTable, kClosure, kNative, kUserdata, kThread, kCell  # refs, the hooks rely on this order

  StrObj* = ref object
    s*: string
    h*: uint            ## hash, 0 until a table needs it

  Cell* = ref object
    ## A local variable that a closure captures. The register of the variable holds the cell.
    v*: Value

  KeyKind* {.size: sizeof(uint8).} = enum
    ## In the order of `Kind`.
    kkNil, kkFalse, kkTrue, kkInt, kkFloat, kkLight, kkStr, kkTable, kkClosure, kkNative, kkUserdata, kkThread, kkCell

  Node* = object
    ## An entry of the hash part. The key is not a `Value`, so that a node has 32 bytes and two fit in a line of the cache.
    val*: Value
    next*: int32        ## distance to the next node of the chain, 0 at its end
    tag*: uint16        ## a part of the hash if the key is a string
    case kind*: KeyKind
    of kkNil, kkFalse, kkTrue: discard
    of kkInt: i*: int64
    of kkFloat: f*: float
    of kkLight: p*: uint
    of kkStr: s*: StrObj
    of kkTable: t*: LuaTable
    of kkClosure: cl*: Closure
    of kkNative: nat*: Native
    of kkUserdata: ud*: Userdata
    of kkThread: th*: State
    of kkCell: cell*: Cell

  Event* = enum
    ## The metamethods, and the other fields of a metatable that have a meaning.
    evIndex, evNewindex, evCall, evLen, evEq, evLt, evLe, evConcat, evUnm, evBnot,
    evAdd, evSub, evMul, evMod, evPow, evDiv, evIdiv, evBand, evBor, evBxor, evShl, evShr,    # like the operations
    evClose, evGc, evMode, evTostring, evName, evPairs, evMetatable

  Missing* = enum
    noGc, noMode, noNewindex, noLen

  Entries* = object
    ## The contents of a table, see tables.nim. With the counts the object has 64 bytes, one line of the cache.
    items*: ptr UncheckedArray[Value]   ## the array part
    nodes*: ptr UncheckedArray[Node]    ## the hash part
    numItems*, numNodes*: uint32
    limit*: uint32      ## where the last search for the length ended
    lastFree*: uint32   ## the nodes from here on have a key
    mark*: int32        ## number of the last collection that reached the object
    missing*: set[Missing]    ## keys never found in this layout, cleared when a string key is added
    isFinal*: bool      ## it is in `Global.final`
    hasRefs*: bool      ## there may be a ref in `items`. Without one an old entry can be overwritten without a look at it
    hasCycles*: bool    ## there may be an entry other than numbers and strings, or there was a metatable, so the
                        ## collector has to look at the table

  MetaRef* = object
    ## The metatable of an object. It is freed like a value, because a chain of them can be very long.
    t*: LuaTable

  LuaTable* = ref object
    e*: Entries
    link*: MetaRef      ## see `meta`

  Userdata* = ref object
    ## A file.
    file*: FileHandle
    link*: MetaRef
    mark*: int32

  UpvalDesc* = object
    name*: string
    inStack*: bool      ## a register of the enclosing function, else one of its upvalues
    idx*: int

  LocVar* = object
    name*: string
    startPc*, endPc*: int
    reg*: int

  Proto* {.acyclic.} = ref object
    code*: seq[Ins]
    lines*: seq[int32]
    k*: seq[Value]
    protos*: seq[Proto]
    upvals*: seq[UpvalDesc]
    locVars*: seq[LocVar]
    numParams*, maxStack*: int
    isVararg*: bool
    source*: string
    lineDefined*, lastLine*: int

  Upvalues* = object
    ## The cells of the variables of a closure, which never moves. A single one needs no block of its own.
    data*: ptr UncheckedArray[Cell]     ## `one`, or a block
    one: Cell
    count: int32
    mark*: int32        ## of the closure. Here it shares a word with `count`, so a closure has 48 bytes

  Closure* = ref object
    p*: Proto
    up*: Upvalues

  Special* = enum
    ## Functions that the interpreter knows. Those behind `spYield` it runs itself, because they call Lua functions.
    ## `spStrArith` is an operation of strings with the number of the instruction in `up`.
    spNone, spStrArith, spNext, spIpairs, spYield, spPcall, spXpcall, spPairs, spDofile

  NativeFn* = proc (L: State; base, n: int): int {.nimcall, raises.}
    ## The arguments are L.stack[base ..< base + n]. The results are pushed, their number is returned.

  Native* = ref object
    name*: string
    fn*: NativeFn
    special*: Special
    up*: seq[Value]     ## values that belong to the function
    mark*: int32

  FrameKind* = enum
    fkLua, fkNative,
    fkPcall,            ## pcall and xpcall, the protected function is at `base`
    fkPass              ## pairs and dofile, they end with the results of the function at `base`, `nvar` says how many

  Link* = enum
    ## What happens when a frame ends, after the results are in their place.
    lkPlain,            ## the caller goes on
    lkFresh,            ## `execute` returns
    lkMeta              ## the caller first finishes the instruction that called the metamethod

  FrameFlag* = enum
    ffClosing,          ## it has ended and only closes its variables
    ffTail,             ## the function was called in the place of its caller
    ffEntered,          ## the hook knows about the call
    ffHook,             ## a hook runs, called from here
    ffFinalizer,        ## a finalizer runs, called from here
    ffNegated           ## `__lt` runs for a missing `__le`, with the operands exchanged

  Status* = enum
    stSuspended, stRunning, stNormal, stDead

  Frame* = object
    ## A running function. Its registers keep all refs alive, so a frame has none. Numbers that are written at the same
    ## time share a word: a call has to write a frame, and many processors write only once in a cycle.
    kind*: FrameKind
    link*: Link
    flags*: set[FrameFlag]
    isQuick*: bool      ## a plain call from a Lua function, and no hook is there
    guards*: int32      ## of a protected call: `State.guards` before it
    ip*: ptr Ins        ## the instruction that runs, see `pcOf`
    places*: uint64     ## `base` and `fn`
    counts*: uint64     ## `nres` and `nvar`

  State* = ref StateObj
  StateObj* = object
    ## A Lua thread. Each has a stack of its own, and calls between Lua functions only push a frame, so a coroutine
    ## can stop in any depth of calls.
    stack*: seq[Value]
    top*: int           ## end of the arguments or results that a call passes on
    frames*: seq[Frame]
    nf*: int            ## frames in use
    tbc*: seq[int]      ## places of the variables that have to be closed
    err*: Value         ## the error value while an error travels
    depth*: int         ## calls of `execute` inside each other
    guards*: int        ## protected calls inside each other
    nest*: int          ## calls of `execute` below those of this thread
    status*: Status
    yielded*: bool      ## the thread stops, this is not an error
    nyield*: int        ## number of values that `yield` or the end of the thread passes on
    failed*: bool       ## it ended with the error `err`
    handling*: int       ## number of frames below a message handler that runs, it gets some more stack
    shield*: int        ## errors do not reach the message handlers of the frames below
    handled*: bool      ## the message handler was already called for `err`
    handlerOverflow*: bool      ## a handler has used up its stack
    mark*: int32
    inHook*: bool
    hookMask*: int32    ## 0 without a hook
    hooks*: Hooks       ## nil if there never was a hook
    g*: Global

  Hooks* = ref object
    fn*: Value          ## the function of debug.sethook
    count*, base*: int  ## instructions until the next call, and what it was set to
    oldPc*: int         ## the instruction of the last line event
    transferFrame*, transferFirst*, transferCount*: int         ## arguments or results that a hook can look at

  HookEvent* = enum heCall, heTailCall, heReturn, heLine, heCount

  Warnings* = enum wnOff, wnOn, wnContinued

  Global* {.acyclic.} = ref object
    ## What all threads of a program share. It lives until the end, so the collector of cycles does not have to go through
    ## it. Whatever it refers to counts as used from outside.
    globals*: LuaTable
    registry*: LuaTable ## values that scripts cannot reach
    metas*: seq[LuaTable]               ## for each kind, metatables of the types that are not tables
    names*: seq[StrObj] ## "__index" and so on, for each event
    main*: State
    kindNames*: seq[StrObj]     ## what `type` gives for each kind
    statusNames*: seq[StrObj]   ## what `coroutine.status` gives for each status
    hookNames*: seq[StrObj]     ## what a hook gets for each event
    quiet*: Value       ## `pcall` for finalizers, it is not shown as a level
    final*: seq[LuaTable]       ## all tables that have a finalizer
    pending*: seq[LuaTable]     ## finalizers to run
    countdown*: int     ## like `budget`, until the next collection
    given*: int         ## the start of `budget`
    memoryLimit*: int   ## the collector of cycles runs when so many bytes are in use
    nextProbe*: int     ## check the reserve again at this heap size
    probeSteps*: int    ## or after this many collector steps
    stepCredit*: int    ## what collectgarbage("step") has added up since the last collection it did, in bytes
    needsMarks*: bool   ## there are finalizers or weak tables
    isStopped*: bool    ## by collectgarbage
    isBusy*: bool       ## finalizers run
    isClosing*: bool
    pause*, stepMul*, stepSize*, minorMul*, majorMul*: int64    ## what collectgarbage was told
    warnings*: Warnings
    mode*: string       ## what collectgarbage was told, without effect
    random*: array[4, uint64]           ## state of math.random

  Value* = object
    case kind*: Kind
    of kNil, kFalse, kTrue: discard
    of kInt: i*: int64
    of kFloat: f*: float
    of kLight: p*: uint
    of kStr: s*: StrObj
    of kTable: t*: LuaTable
    of kClosure: cl*: Closure
    of kNative: nat*: Native
    of kUserdata: ud*: Userdata
    of kThread: th*: State
    of kCell: cell*: Cell

template meta*(owner: LuaTable): untyped = owner.link.t
template meta*(owner: Userdata): untyped = owner.link.t

proc packed*(low, high: int): uint64 {.inline.} =
  (cast[uint64](low) and 0xFFFFFFFF'u64) or (cast[uint64](high) shl 32)

proc base*(f: Frame): int {.inline.} = int(f.places and 0xFFFFFFFF'u64)      ## register 0
proc fn*(f: Frame): int {.inline.} = int(f.places shr 32)   ## place of the function in the stack, results go here
proc nres*(f: Frame): int {.inline.} = int(cast[int32](f.counts and 0xFFFFFFFF'u64))   ## wanted results, -1 for all
proc nvar*(f: Frame): int {.inline.} = int(cast[int32](f.counts shr 32))
  ## Extra arguments, directly below `base`. With `ffClosing`: the number of results.
proc base*(f: ptr Frame): int {.inline.} = base(f[])
proc fn*(f: ptr Frame): int {.inline.} = fn(f[])
proc nres*(f: ptr Frame): int {.inline.} = nres(f[])
proc nvar*(f: ptr Frame): int {.inline.} = nvar(f[])

# The cell of every object begins with the number of the further references. The lowest bits are flags.
const OneRef = 16

# The table of the global variables and the main thread also live until the end. If the collector of cycles followed them,
# it would go through nearly all data of the program each time.
var pinned: array[2, uint] = [0'u, 0'u]

proc pin*(t: LuaTable; th: State) =
  pinned = [cast[uint](t), cast[uint](th)]

proc unpin*(t: LuaTable) =
  ## Does nothing if another state was opened later.
  if cast[uint](t) == pinned[0]: pinned = [0'u, 0'u]

proc freeRef*(v: Value) {.noinline.}

when defined(lengi):
  proc copyWords*(d, s: ptr Value) {.alwaysInline, nodestroy.} = d[] = s[]
else:
  # The C compiler would join the two words to one again.
  {.passC: "-fno-tree-slp-vectorize".}

  proc copyWords*(d, s: ptr Value) {.alwaysInline, nodestroy.} =
    ## Copies without a change of the counts, in two words of 8 bytes. The parts of a value are also written as two words
    ## when it is made. If both were read with one instruction soon after that, the processor could not take them from the
    ## writes that are still on their way, it would have to wait until they have reached the cache.
    var kind {.noinit.}: uint64
    var content {.noinit.}: uint64
    copyMem(addr kind, s, 8)
    copyMem(addr content, cast[pointer](cast[uint](s) + 8'u), 8)
    copyMem(d, addr kind, 8)
    copyMem(cast[pointer](cast[uint](d) + 8'u), addr content, 8)

# A key as a value. Both types keep the content in their last 8 bytes.
const KeyContent = sizeof(Node) - 8

proc readKey*(d: ptr Value; n: ptr Node) {.alwaysInline, nodestroy.} =
  ## Changes no count and does not look at the old value of `d`.
  let kind = uint64(ord(n.kind))
  copyMem(d, addr kind, 8)
  copyMem(cast[pointer](cast[uint](d) + 8'u), cast[pointer](cast[uint](n) + uint(KeyContent)), 8)

proc writeKey*(n: ptr Node; s: ptr Value) {.alwaysInline, nodestroy.} =
  ## The same in the other direction.
  let kind = uint8(ord(s.kind))
  copyMem(addr n.kind, addr kind, 1)
  copyMem(cast[pointer](cast[uint](n) + uint(KeyContent)), cast[pointer](cast[uint](s) + 8'u), 8)

proc moveKey*(d, s: ptr Node) {.alwaysInline, nodestroy.} =
  copyMem(addr d.kind, addr s.kind, 1)
  copyMem(cast[pointer](cast[uint](d) + uint(KeyContent)), cast[pointer](cast[uint](s) + uint(KeyContent)), 8)

proc `=wasMoved`*(v: var Value) {.inline, nodestroy.} =
  v = Value(kind: kNil)

proc cellOf(v: Value): ptr UncheckedArray[int] {.alwaysInline, nodestroy.} =
  cast[ptr UncheckedArray[int]](cast[uint](v.s))        # all refs are at the same place

proc dropCell(v: Value; cell: ptr UncheckedArray[int]) {.alwaysInline, nodestroy.} =
  ## The second word of a cell is the place in the list of the objects that the collector will look at. Only the last
  ## reference, and an object that has to go to this list, need a call.
  if likely(cell[0] >= OneRef and (v.kind == kStr or cell[1] > 0)): cell[0] = cell[0] - OneRef
  else: freeRef(v)

proc dropRef(v: Value) {.alwaysInline, nodestroy.} =
  let cell = cellOf(v)
  if cell != nil: dropCell(v, cell)             # nil if the ref was moved out of a temporary value

proc dropPlace(v: Value) {.alwaysInline, nodestroy.} =
  ## `v` was in a register or a table, where the kind and the ref always fit together.
  dropCell(v, cellOf(v))

proc `=destroy`*(v: Value) {.alwaysInline.} =
  if v.kind >= kStr: dropRef(v)

proc incRef*(v: Value) {.inline, nodestroy.} =
  let cell = cellOf(v)
  cell[0] = cell[0] + OneRef

proc hasMoreRefs*(v: Value; count: int): bool {.nodestroy.} =
  ## More than `count` references to an object?
  cellOf(v)[0] div OneRef >= count

proc `=dup`*(v: Value): Value {.alwaysInline, nodestroy.} =
  if v.kind >= kStr: incRef(v)
  result = v

proc `=copy`*(d: var Value; s: Value) {.alwaysInline, nodestroy.} =
  let old = d
  if s.kind >= kStr: incRef(s)
  copyWords(addr d, addr s)
  if old.kind >= kStr: dropRef(old)

proc isPinned(v: Value): bool {.inline, nodestroy.} =
  let a = cast[uint](v.s)
  a == pinned[0] or a == pinned[1]

proc isPlain*(t: LuaTable): bool {.inline, nodestroy.} =
  ## Numbers and strings only and never a metatable, so the table is not in a cycle.
  not t.e.hasCycles

const NoCollection* = -1'i32
var reached* = NoCollection
  ## The number that the last marking gave to all objects in use, while the collector of cycles frees the others.

proc isInUse(v: Value): bool {.inline, nodestroy.} =
  case v.kind
  of kTable: v.t.e.mark == reached
  of kClosure: v.cl.up.mark == reached
  of kNative: v.nat.mark == reached
  of kUserdata: v.ud.mark == reached
  of kThread: v.th.mark == reached
  else: false

proc hasCycles(v: Value): bool {.inline, nodestroy.} =
  ## Does the collector have to follow `v`? What is not followed counts as used from outside. All parts of a collection
  ## must get the same answer. The collector sets refs in garbage to nil on its way.
  if v.kind <= kStr or cellOf(v) == nil or isInUse(v) or isPinned(v): false
  else: v.kind != kTable or not isPlain(v.t)

proc `=trace`*(v: var Value; env: pointer) =
  if not hasCycles(v): return
  case v.kind
  of kTable: `=trace`(v.t, env)
  of kClosure: `=trace`(v.cl, env)
  of kNative: `=trace`(v.nat, env)
  of kUserdata: `=trace`(v.ud, env)
  of kThread: `=trace`(v.th, env)
  of kCell: `=trace`(v.cell, env)
  else: discard

proc `=trace`*(L: var StateObj; env: pointer) =
  ## Without a look at the stack of a thread in use, which may have lost a reference.
  if L.mark == reached: return
  for i in 0 ..< L.stack.len: `=trace`(rawData(L.stack)[i], env)
  `=trace`(L.err, env)
  `=trace`(L.hooks, env)

# Large array parts come from the C library: it can give a block more room by a change of the memory map, without a copy.
const LargeItems = (128 shl 10) div sizeof(Value)

var largeBytes = 0

proc usedMemory*(): int = getOccupiedMem() + largeBytes

proc scriptMemory*(): int =
  ## Without the list of the objects that the collector of cycles will look at. The list has at least 1024 places of 16
  ## bytes and is there or not depending on the last collection, so a script would see its memory jump.
  result = usedMemory()
  when defined(gcOrc):
    let count = GC_prepareOrc()
    if count > 0:
      var places = 1024
      while places < count: places = places + places div 2
      result = result - (places * 16 div 4096 + 1) * 4096

proc len*(u: Upvalues): int {.inline.} = int(u.count)

proc newClosure*(p: Proto): Closure =
  ## With room for all upvalues, which are nil.
  let count = p.upvals.len
  result = Closure(p: p, up: Upvalues(data: nil, one: nil, count: int32(count), mark: 0'i32))
  if count == 1: result.up.data = cast[ptr UncheckedArray[Cell]](addr result.up.one)
  elif count > 1: result.up.data = cast[ptr UncheckedArray[Cell]](alloc0(count * sizeof(Cell)))

proc `=wasMoved`*(u: var Upvalues) {.inline, nodestroy.} =
  u.data = nil
  u.one = nil
  u.count = 0'i32

proc `=destroy`*(u: Upvalues) {.nodestroy.} =
  for i in 0 ..< int(u.count): `=destroy`(u.data[i])
  if u.count > 1'i32: dealloc(u.data)

proc `=copy`*(d: var Upvalues; s: Upvalues) {.error.}
proc `=dup`*(s: Upvalues): Upvalues {.error.}

proc `=trace`*(u: var Upvalues; env: pointer) =
  if u.mark == reached: return
  for i in 0 ..< int(u.count): `=trace`(u.data[i], env)

proc freeItems*(p: ptr UncheckedArray[Value]; count: int) =
  if count >= LargeItems:
    largeBytes = largeBytes - count * sizeof(Value)
    cFree(p)
  elif p != nil: dealloc(p)

proc resizedItems*(p: ptr UncheckedArray[Value]; before, count: int): ptr UncheckedArray[Value] =
  ## The same values in a block with room for `count`, which is not 0. New places are not initialized. Nil if there is no
  ## memory.
  let size = count * sizeof(Value)
  var q: pointer = nil
  if before >= LargeItems and count >= LargeItems: q = cRealloc(p, csize_t(size))
  else:
    q = if count >= LargeItems: cMalloc(csize_t(size)) else: alloc(size)
    if q != nil and p != nil:
      copyMem(q, p, min(before, count) * sizeof(Value))
      freeItems(p, before)
  if q != nil and count >= LargeItems:
    largeBytes = largeBytes + size - (if before >= LargeItems and p != nil: before * sizeof(Value) else: 0)
  result = cast[ptr UncheckedArray[Value]](q)

proc `=wasMoved`*(e: var Entries) {.inline, nodestroy.} =
  e.items = nil
  e.nodes = nil
  e.numItems = 0'u32
  e.numNodes = 0'u32

proc dropKey*(n: ptr Node) {.nodestroy.} =
  ## Gives up the reference of the key, which stays there.
  var k {.noinit.}: Value
  readKey(addr k, n)
  dropRef(k)

proc `=destroy`*(e: Entries) {.nodestroy.} =
  if e.items != nil:
    if e.hasRefs:
      for i in 0 ..< int(e.numItems):
        if e.items[i].kind >= kStr: dropRef(e.items[i])
    freeItems(e.items, int(e.numItems))
  if e.nodes != nil:
    for i in 0 ..< int(e.numNodes):
      let n = addr e.nodes[i]
      if n.val.kind >= kStr: dropRef(n.val)
      if n.kind >= kkStr: dropKey(n)
    dealloc(e.nodes)

proc `=copy`*(d: var Entries; s: Entries) {.error.}
proc `=dup`*(s: Entries): Entries {.error.}

proc traceKey(n: var Node; env: pointer) {.nodestroy.} =
  var k {.noinit.}: Value
  readKey(addr k, addr n)
  if not hasCycles(k): return
  case n.kind
  of kkTable: `=trace`(n.t, env)
  of kkClosure: `=trace`(n.cl, env)
  of kkNative: `=trace`(n.nat, env)
  of kkUserdata: `=trace`(n.ud, env)
  of kkThread: `=trace`(n.th, env)
  of kkCell: `=trace`(n.cell, env)
  else: discard

proc `=trace`*(e: var Entries; env: pointer) =
  if e.hasCycles and e.mark != reached:
    if e.hasRefs:
      for i in 0 ..< int(e.numItems):
        if e.items[i].kind > kStr: `=trace`(e.items[i], env)
    for i in 0 ..< int(e.numNodes):
      let n = addr e.nodes[i]
      if n.val.kind > kStr: `=trace`(n.val, env)
      if n.kind > kkStr: traceKey(n[], env)

proc `=wasMoved`*(m: var MetaRef) {.inline, nodestroy.} = m.t = nil

proc `=destroy`*(m: MetaRef) {.inline, nodestroy.} =
  if m.t != nil: dropRef(Value(kind: kTable, t: m.t))

proc `=copy`*(d: var MetaRef; s: MetaRef) {.error.}
proc `=dup`*(s: MetaRef): MetaRef {.error.}

proc `=trace`*(m: var MetaRef; env: pointer) {.nodestroy.} =
  if hasCycles(Value(kind: kTable, t: m.t)): `=trace`(m.t, env)

# A list with a million nodes must not need a million nested destructor calls, so below a certain depth the values wait
# here for the outermost call.
const MaxFreeDepth = 100
var freeDepth = 0
var waiting: seq[Value] = @[]

proc freeNow(v: Value) =
  case v.kind
  of kTable: `=destroy`(v.t)
  of kClosure: `=destroy`(v.cl)
  of kNative: `=destroy`(v.nat)
  of kUserdata: `=destroy`(v.ud)
  of kThread: `=destroy`(v.th)
  of kCell: `=destroy`(v.cell)
  else: discard

proc freeNested(v: Value) {.nodestroy.} =
  if freeDepth >= MaxFreeDepth:
    waiting.add v
    return
  inc freeDepth
  freeNow(v)
  if freeDepth == 1:
    while waiting.len > 0:
      freeNow(waiting.pop())
  dec freeDepth

proc freeRef*(v: Value) {.noinline.} =
  ## Gives up one reference.
  if v.kind == kStr: `=destroy`(v.s)
  elif isPinned(v) and cellOf(v)[0] >= OneRef: cellOf(v)[0] = cellOf(v)[0] - OneRef
  else: freeNested(v)

# ---- constructors ----

const nilValue* = Value(kind: kNil)

proc vNil*(): Value {.inline.} = Value(kind: kNil)
proc vBool*(b: bool): Value {.inline.} = (if b: Value(kind: kTrue) else: Value(kind: kFalse))
proc vInt*(i: int64): Value {.inline.} = Value(kind: kInt, i: i)
proc vFloat*(f: float): Value {.inline.} = Value(kind: kFloat, f: f)
var budget* = 2000
  ## What may still be allocated before `collectStep` looks at the memory: an object is 1, and 256 bytes are 1.

proc newStr*(s: sink string): StrObj {.inline.} =
  budget = budget - 1 - s.len shr 8
  result = StrObj(s: s, h: 0)

proc computeHash(s: StrObj): uint {.noinline.} =
  result = hashStr(s.s)
  if result == 0: result = 1
  s.h = result
proc hashOf*(s: StrObj): uint {.inline.} = (if likely(s.h != 0): s.h else: computeHash(s))
# The parameters are `sink`: a new object that is copied and then released once would go to the list of the objects that the
# collector of cycles looks at.
proc vStr*(s: sink StrObj): Value {.inline.} = Value(kind: kStr, s: s)
proc vStr*(s: sink string): Value = Value(kind: kStr, s: newStr(s))
proc vTable*(t: sink LuaTable): Value {.inline.} = Value(kind: kTable, t: t)
proc vClosure*(c: sink Closure): Value {.inline.} = Value(kind: kClosure, cl: c)
proc vNative*(n: sink Native): Value {.inline.} = Value(kind: kNative, nat: n)
proc vCell*(c: sink Cell): Value {.inline.} = Value(kind: kCell, cell: c)
proc vThread*(t: sink State): Value {.inline.} = Value(kind: kThread, th: t)
proc vUserdata*(u: sink Userdata): Value {.inline.} = Value(kind: kUserdata, ud: u)
proc vLight*(p: uint): Value {.inline.} = Value(kind: kLight, p: p)

proc itemCount*(t: LuaTable): int {.inline.} = int(t.e.numItems)
proc nodeCount*(t: LuaTable): int {.inline.} = int(t.e.numNodes)
proc itemAt*(t: LuaTable; i: int): ptr Value {.inline.} = addr t.e.items[i]
proc nodeAt*(t: LuaTable; i: int): ptr Node {.inline.} = addr t.e.nodes[i]

proc noteItem*(t: LuaTable; k: Kind) {.alwaysInline.} =
  ## Has to be called before a value of this kind gets into the array part.
  if k >= kStr:
    t.e.hasRefs = true
    if k > kStr: t.e.hasCycles = true

proc noteField*(t: LuaTable; k: Kind) {.alwaysInline.} =
  ## The same for keys and values of the hash part.
  if k > kStr: t.e.hasCycles = true

# ---- numbers and booleans written to a register, without a temporary value ----

template release(d: ptr Value) =
  if d.kind >= kStr: dropPlace(d[])

proc setNil*(d: ptr Value) {.alwaysInline, nodestroy.} =
  let old = d[]
  d[] = Value(kind: kNil)
  if old.kind >= kStr: dropPlace(old)

proc forget*(d: ptr Value) {.alwaysInline, nodestroy.} =
  ## The value is somewhere else now.
  d[] = Value(kind: kNil)

proc swapValues*(a, b: ptr Value) {.alwaysInline, nodestroy.} =
  var old {.noinit.}: Value
  copyWords(addr old, a)
  copyWords(a, b)
  copyWords(b, addr old)

proc moveValue*(d, s: ptr Value) {.alwaysInline, nodestroy.} =
  ## `s` is nil afterwards.
  if d == s: return
  let old = d[]
  copyWords(d, s)
  s[] = Value(kind: kNil)
  if old.kind >= kStr: dropPlace(old)

proc copyValue*(d, s: ptr Value) {.alwaysInline, nodestroy.} =
  let old = d[]
  let v = s[]
  if v.kind >= kStr:
    # A loop often writes the same function or object again. Then no count has to change twice.
    if cast[uint](old.s) == cast[uint](v.s) and old.kind >= kStr: return
    incRef(v)
  copyWords(d, addr v)
  if old.kind >= kStr: dropPlace(old)

proc putValue*(d, s: ptr Value; isTemporary: bool) {.alwaysInline, nodestroy.} =
  ## Like `copyValue`, but nothing needs `s` afterwards if it is temporary. Then a new table never loses a reference, and so
  ## the collector of cycles does not put it on its list.
  let old = d[]
  if s.kind >= kStr:
    if isTemporary:
      copyWords(d, s)
      s[] = Value(kind: kNil)
    else:
      if cast[uint](old.s) == cast[uint](s.s) and old.kind >= kStr: return
      incRef(s[])
      copyWords(d, s)
  else: copyWords(d, s)
  if old.kind >= kStr: dropPlace(old)

# The rare case has a proc of its own: a number that has to survive a call would be stored in memory in all cases, and
# a chain of calculations would wait for that memory each time.

proc replaceByInt(d: ptr Value; i: int64) {.noinline, nodestroy.} =
  dropPlace(d[])
  d[] = Value(kind: kInt, i: i)

proc replaceByFloat(d: ptr Value; f: float) {.noinline, nodestroy.} =
  dropPlace(d[])
  d[] = Value(kind: kFloat, f: f)

proc setInt*(d: ptr Value; i: int64) {.alwaysInline, nodestroy.} =
  if d.kind >= kStr: replaceByInt(d, i)
  else: d[] = Value(kind: kInt, i: i)
proc setFloat*(d: ptr Value; f: float) {.alwaysInline, nodestroy.} =
  if d.kind >= kStr: replaceByFloat(d, f)
  else: d[] = Value(kind: kFloat, f: f)
proc setBool*(d: ptr Value; b: bool) {.alwaysInline, nodestroy.} =
  release(d)
  d[] = (if b: Value(kind: kTrue) else: Value(kind: kFalse))

proc truthy*(v: Value): bool {.inline.} = v.kind > kFalse
proc isNumber*(v: Value): bool {.inline.} = v.kind == kInt or v.kind == kFloat

proc kindName*(k: Kind): string =
  case k
  of kNil: "nil"
  of kFalse, kTrue: "boolean"
  of kInt, kFloat: "number"
  of kStr: "string"
  of kTable: "table"
  of kClosure, kNative: "function"
  of kLight, kUserdata: "userdata"
  of kThread: "thread"
  of kCell: "cell"

proc typeName*(v: Value): string = kindName(v.kind)

proc address*(v: Value): uint =
  ## The address of the object, only to print, hash and compare it.
  if v.kind >= kStr: cast[uint](v.s) elif v.kind == kLight: v.p else: 0'u

proc sameNumber(i: int64; f: float): bool =
  ## Exact, also above 2^53.
  f >= -9223372036854775808.0 and f < 9223372036854775808.0 and int64(f) == i and float(i) == f

proc rawEquals*(a, b: Value): bool =
  if a.kind != b.kind:
    if a.kind == kInt and b.kind == kFloat: return sameNumber(a.i, b.f)
    if a.kind == kFloat and b.kind == kInt: return sameNumber(b.i, a.f)
    return false
  case a.kind
  of kNil, kFalse, kTrue: true
  of kInt: a.i == b.i
  of kFloat: a.f == b.f
  of kStr: address(a) == address(b) or a.s.s == b.s.s
  else: address(a) == address(b)
