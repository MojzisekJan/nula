# The basic functions of Lua.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, chars, tables, state, vm, collector, files, chunks, args, bytes

# ---- text ----

proc hexAddress*(v: Value): string =
  const digits = "0123456789abcdef"
  var text {.noinit.}: array[18, char]
  var first = text.len
  var a = address(v)
  while a > 0'u:
    dec first
    text[first] = digits[int(a and 15'u)]
    a = a shr 4
  text[first - 1] = 'x'
  text[first - 2] = '0'
  result = ""
  addBytes(result, cast[Text](addr text[first - 2]), text.len - first + 2)

proc toText*(L: State; v: Value): string =
  ## As `tostring` without the metamethod.
  case v.kind
  of kNil: "nil"
  of kFalse: "false"
  of kTrue: "true"
  of kInt, kFloat: numberToText(v)
  of kStr: v.s.s
  else:
    let name = metamethod(L, v, evName)
    (if name.kind == kStr: name.s.s else: typeName(v)) & ": " & hexAddress(v)

proc display*(L: State; v: Value): string {.raises.} =
  ## The text that `print` shows.
  let f = metamethod(L, v, evTostring)
  if f.kind == kNil: return toText(L, v)
  let r = callValue(L, f, v, vNil(), 1)
  if r.kind != kStr and not isNumber(r): failNative(L, "'__tostring' must return a string")
  result = toText(L, r)

proc luaPrint(L: State; base, n: int): int {.nimcall, raises.} =
  for i in 0 ..< n:
    if i > 0: put("\t")
    put(display(L, L.stack[base + i]))
  put("\n")
  discard flush(cStdout)        # as the original, so that others can follow the output
  result = 0

proc luaToString(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  let v = L.stack[base]
  push(L, (if v.kind == kStr: v else: vStr(display(L, v))))
  result = 1

proc luaType(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  push(L, vStr(L.g.kindNames[ord(L.stack[base].kind)]))
  result = 1

proc parseWithBase(s: string; radix: int; r: var int64): bool =
  var i = 0
  while i < s.len and isSpace(s[i]): inc i
  let neg = i < s.len and s[i] == '-'
  if neg or (i < s.len and s[i] == '+'): inc i
  var digits = 0
  var x = 0'i64
  while i < s.len and (isDigit(s[i]) or (isLetter(s[i]) and s[i] != '_')):
    let d = if isDigit(s[i]): ord(s[i]) - ord('0') else: (ord(s[i]) or 32) - ord('a') + 10
    if d >= radix: return false
    x = x * int64(radix) + int64(d)
    inc i
    inc digits
  while i < s.len and isSpace(s[i]): inc i
  r = if neg: 0'i64 - x else: x
  result = digits > 0 and i == s.len

proc luaToNumber(L: State; base, n: int): int {.nimcall, raises.} =
  result = 1
  if optional(L, base, n, 2).kind == kNil:
    checkAny(L, base, n, 1)
    var r = vNil()
    if toNumber(L.stack[base], r): push(L, r) else: push(L, vNil())
    return
  let radix = checkInt(L, base, n, 2)
  if L.stack[base].kind != kStr: argTypeError(L, base, n, 1, "string")
  if radix < 2 or radix > 36: argError(L, 2, "base out of range")
  var i = 0'i64
  if parseWithBase(L.stack[base].s.s, int(radix), i): push(L, vInt(i)) else: push(L, vNil())

# ---- errors ----

proc luaError(L: State; base, n: int): int {.nimcall, raises.} =
  var level = 1'i64
  if optional(L, base, n, 2).kind != kNil: level = checkInt(L, base, n, 2)
  let v = optional(L, base, n, 1)
  if v.kind == kStr and level > 0:
    raiseValue(L, vStr(where(L, L.nf - 1 - int(min(level, int64(L.nf)))) & v.s.s))
  raiseValue(L, v)

proc luaAssert(L: State; base, n: int): int {.nimcall, raises.} =
  if n > 0 and truthy(L.stack[base]): return n
  checkAny(L, base, n, 1)
  let v = if n > 1: L.stack[base + 1] else: vStr("assertion failed!")
  if v.kind == kStr: failNative(L, v.s.s)
  raiseValue(L, v)

proc luaPcall*(L: State; base, n: int): int {.nimcall, raises.} =
  ## Only wrong calls come here, see `startPcall`.
  result = 0
  var isMethod = false
  if nativeName(L, isMethod) == "xpcall" or n > 0: argTypeError(L, base, n, 2, "function")
  checkAny(L, base, n, 1)

# ---- tables ----

proc luaNext(L: State; base, n: int): int {.nimcall, raises.} =
  checkTable(L, base, n, 1)
  ensureStack(L, base + 4)
  let s = cast[ptr UncheckedArray[Value]](argument(L, base, 1))
  if n < 2: setNil(addr s[1])
  if not next(s[0].t, s[1], addr s[2], addr s[3]): failPlain(L, "invalid key to 'next'")
  result = if s[2].kind == kNil: 1 else: 2
  L.top = base + 2 + result

proc luaPairs(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  push(L, getStr(L.g.registry, "next"))
  push(L, L.stack[base])
  push(L, vNil())
  result = 3

proc ipairsStep(L: State; base, n: int): int {.nimcall, raises.} =
  let i = checkInt(L, base, n, 2) + 1
  let t {.cursor.} = L.stack[base]
  let v = if t.kind == kTable and t.t.meta == nil: getInt(t.t, i) else: getIndex(L, t, vInt(i))
  if v.kind == kNil:
    push(L, vNil())
    return 1
  push(L, vInt(i))
  push(L, v)
  result = 2

proc luaIpairs(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  push(L, getStr(L.g.registry, "ipairs step"))
  push(L, L.stack[base])
  push(L, vInt(0))
  result = 3

proc luaSelect(L: State; base, n: int): int {.nimcall, raises.} =
  let first = optional(L, base, n, 1)
  if first.kind == kStr and first.s.s.len > 0 and first.s.s[0] == '#':
    push(L, vInt(n - 1))
    return 1
  var i = checkInt(L, base, n, 1)
  if i < 0: i = int64(n) + i
  elif i > int64(n): i = int64(n)
  if i < 1: argError(L, 1, "index out of range")
  result = n - int(i)

proc luaRawGet(L: State; base, n: int): int {.nimcall, raises.} =
  checkTable(L, base, n, 1)
  checkAny(L, base, n, 2)
  push(L, get(L.stack[base].t, L.stack[base + 1]))
  result = 1

proc luaRawSet(L: State; base, n: int): int {.nimcall, raises.} =
  checkTable(L, base, n, 1)
  checkAny(L, base, n, 2)
  checkAny(L, base, n, 3)
  rawStore(L, L.stack[base].t, L.stack[base + 1], L.stack[base + 2])
  push(L, L.stack[base])
  result = 1

proc luaRawEqual(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  checkAny(L, base, n, 2)
  push(L, vBool(rawEquals(L.stack[base], L.stack[base + 1])))
  result = 1

proc luaRawLen(L: State; base, n: int): int {.nimcall, raises.} =
  let v = optional(L, base, n, 1)
  if v.kind == kTable: push(L, vInt(length(v.t)))
  elif v.kind == kStr: push(L, vInt(v.s.s.len))
  else: argTypeError(L, base, n, 1, "table or string")
  result = 1

# ---- metatables ----

proc luaGetMetatable(L: State; base, n: int): int {.nimcall, raises.} =
  checkAny(L, base, n, 1)
  let v = L.stack[base]
  let hidden = metamethod(L, v, evMetatable)
  let m = metatable(L, v)
  push(L, (if hidden.kind != kNil: hidden elif m == nil: vNil() else: vTable(m)))
  result = 1

proc luaSetMetatable(L: State; base, n: int): int {.nimcall, raises.} =
  checkTable(L, base, n, 1)
  if n < 2: argTypeError(L, base, n, 2, "nil or table")
  let m = argument(L, base, 2)
  if m.kind != kNil and m.kind != kTable: argTypeError(L, base, n, 2, "nil or table")
  let v = argument(L, base, 1)
  if v.t.meta != nil and fieldOf(L, v.t.meta, evMetatable) != nil: failNative(L, "cannot change a protected metatable")
  setMeta(L, v[], (if m.kind == kTable: m.t else: nil))
  L.top = base + 1                    # returns its first argument
  result = 1

# ---- chunks ----

proc readPieces(L: State; reader: Value): string {.raises.} =
  ## The source comes in pieces from a function.
  result = ""
  var next = 0
  while true:
    let fn = L.top
    push(L, reader)
    call(L, fn, 0, 1)
    var piece = move(L.stack[fn])
    L.top = fn
    if piece.kind == kNil: break
    if isNumber(piece): piece = vStr(toText(L, piece))
    if piece.kind != kStr:
      try: failNative(L, "reader function must return a string")
      except: handleOuter L
      raise Failure
    if piece.s.s.len == 0: break
    checkGrowth(L, result.len, next)
    result.add piece.s.s

proc pushChunk(L: State; f: Value; error: string): int {.raises.} =
  push(L, f)
  if f.kind != kNil: return 1
  push(L, loadMessage(L, error))
  result = 2

proc luaLoad(L: State; base, n: int): int {.nimcall, raises.} =
  let chunk = optional(L, base, n, 1)
  let given = optional(L, base, n, 2)
  let env = if n >= 4: L.stack[base + 3] else: vTable(L.g.globals)
  var src = ""
  var source = "=(load)"
  if chunk.kind == kStr or isNumber(chunk):
    src = toText(L, chunk)
    source = src
  elif chunk.kind == kClosure or chunk.kind == kNative:
    try: src = readPieces(L, chunk)
    except:
      L.handled = false
      push(L, vNil())
      push(L, L.err)
      return 2
  else: argTypeError(L, base, n, 1, "function")
  if given.kind != kNil: source = checkString(L, base, n, 2)
  let mode = optionalString(L, base, n, 3, "bt")
  var error = ""
  let f = loadChunk(L, src, source, env, error, mode)
  result = pushChunk(L, f, error)

proc luaLoadFile(L: State; base, n: int): int {.nimcall, raises.} =
  let name = optionalString(L, base, n, 1, "")
  let mode = optionalString(L, base, n, 2, "bt")
  let env = if n >= 3: L.stack[base + 2] else: vTable(L.g.globals)
  var error = ""
  let f = loadFile(L, name, isAbsent(L, base, n, 1), env, error, mode)
  result = pushChunk(L, f, error)

proc luaDoFile(L: State; base, n: int): int {.nimcall, raises.} =
  ## Only wrong calls come here, see `startDofile`.
  discard optionalString(L, base, n, 1, "")
  result = 0

proc setParameter(parameter: var int64; value: int64): int64 =
  ## The previous value, which the original keeps in a byte as a quarter. The numbers have no effect.
  result = parameter
  parameter = ((value div 4) and 255) * 4

proc collectAll(L: State) {.raises.} =
  L.g.stepCredit = 0
  collectGarbage(L, true, true, runFinalizers)

proc collectByStep(L: State; size: int64): bool {.raises.} =
  ## A collection cannot stop in the middle. So a step only adds the memory that the original would have looked at, and the
  ## one that reaches the memory in use does all the work. `size` is in KB, 0 for the usual step.
  const
    UsualStep = 8 shl 10
    Reach = 100         ## bytes of the memory in use for each byte of the size
  let g = L.g
  if size < 0: return false
  g.stepCredit = g.stepCredit + (if size == 0: UsualStep else: int(min(size, 1'i64 shl 32)) shl 10) * Reach
  result = g.stepCredit >= usedMemory()
  if result: collectAll(L)

proc luaCollect(L: State; base, n: int): int {.nimcall, raises.} =
  ## Memory is freed as soon as it is not used. A collection is for cycles, weak tables and finalizers.
  let what = checkOption(L, base, n, 1, "collect", ["stop", "restart", "collect", "count", "step", "setpause",
    "setstepmul", "isrunning", "generational", "incremental"])
  let g = L.g
  let x = if what >= 4 and what != 7: optionalInt(L, base, n, 2, 0) else: 0'i64
  let y = if what >= 8: optionalInt(L, base, n, 3, 0) else: 0'i64
  let z = if what == 9: optionalInt(L, base, n, 4, 0) else: 0'i64
  result = 1
  if g.isBusy:                                            # called by a finalizer
    push(L, vNil())
    return
  case what
  of 0, 1:
    g.isStopped = what == 0
    push(L, vInt(0))
  of 2:
    collectAll(L)
    push(L, vInt(0))
  of 4: push(L, vBool(collectByStep(L, x)))
  of 3: push(L, vFloat(float(scriptMemory()) / 1024.0))
  of 5: push(L, vInt(setParameter(g.pause, x)))
  of 6: push(L, vInt(setParameter(g.stepMul, x)))
  of 7: push(L, vBool(not g.isStopped))
  else:
    push(L, vStr(g.mode))
    g.mode = if what == 8: "generational" else: "incremental"
    if what == 8:
      if x != 0: g.minorMul = x
      if y != 0: g.majorMul = y
    else:
      if x != 0: discard setParameter(g.pause, x)
      if y != 0: discard setParameter(g.stepMul, y)
      if z != 0: g.stepSize = z

proc luaWarn(L: State; base, n: int): int {.nimcall, raises.} =
  discard checkStr(L, base, n, 1)
  for i in 2 .. n: discard checkStr(L, base, n, i)
  for i in 0 ..< n: warning(L, L.stack[base + i].s.s, i < n - 1)
  result = 0

# ---- setup ----

proc openBase*(L: State) =
  let g = L.g.globals
  let loaded = newTable()
  setStr(loaded, "_G", vTable(g))
  setStr(L.g.registry, "_LOADED", vTable(loaded))
  register(g, "print", luaPrint)
  register(g, "tostring", luaToString)
  register(g, "tonumber", luaToNumber)
  register(g, "type", luaType)
  register(g, "error", luaError)
  register(g, "assert", luaAssert)
  register(g, "pcall", luaPcall, spPcall)
  register(g, "xpcall", luaPcall, spXpcall)
  register(g, "next", luaNext, spNext)
  register(g, "pairs", luaPairs, spPairs)
  register(g, "ipairs", luaIpairs)
  register(g, "select", luaSelect)
  register(g, "rawget", luaRawGet)
  register(g, "rawset", luaRawSet)
  register(g, "rawequal", luaRawEqual)
  register(g, "rawlen", luaRawLen)
  register(g, "getmetatable", luaGetMetatable)
  register(g, "setmetatable", luaSetMetatable)
  register(g, "load", luaLoad)
  register(g, "collectgarbage", luaCollect)
  register(g, "warn", luaWarn)
  register(g, "loadfile", luaLoadFile)
  register(g, "dofile", luaDoFile, spDofile)
  setStr(g, "_G", vTable(g))
  setStr(g, "_VERSION", vStr("Lua 5.4"))
  setStr(L.g.registry, "next", getStr(g, "next"))
  register(L.g.registry, "ipairs step", ipairsStep, spIpairs)
  L.g.quiet = vNative(Native(name: "", fn: luaPcall, special: spPcall, up: @[]))
