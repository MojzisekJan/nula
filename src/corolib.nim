# The library `coroutine`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, tables, state, vm, args

const statusNames: array[Status, string] = ["suspended", "running", "normal", "dead"]

proc checkThread(L: State; base, n: int): State {.raises.} =
  if n < 1 or L.stack[base].kind != kThread: argTypeError(L, base, n, 1, "thread")
  result = L.stack[base].th

proc newThread(L: State; base, n: int): Value {.raises.} =
  checkFunction(L, base, n, 1)
  let co = newState(L.g, 40)          # six such stacks fit in a page of the allocator
  push(co, L.stack[base])
  result = vThread(co)

proc continueThread(L, co: State; first, count: int): int {.raises.} =
  ## Moves the values from `first` to the top into the thread, and what it gives to the top. -1 for an error, whose value
  ## is pushed.
  if co.status != stSuspended:
    push(L, vStr("cannot resume " & (if co.status == stDead: "dead" else: "non-suspended") & " coroutine"))
    return -1
  let limit = if co.nf > 0: MaxDepth + 1 else: MaxDepth        # its first call needs one level more, as in the original
  if L.nest + L.depth + L.guards >= limit:
    push(L, vStr("C stack overflow"))
    return -1
  if not hasRoom(co, count):
    push(L, vStr("too many arguments to resume"))
    return -1
  ensureStack(co, co.top + count)
  for i in 0 ..< count: moveValue(addr rawData(co.stack)[co.top + i], addr rawData(L.stack)[first + i])
  co.top = co.top + count
  L.top = first
  if not resume(L, co, count):
    push(L, co.err)
    return -1
  result = co.nyield
  if not hasRoom(L, result + 1):
    co.top = co.top - result
    push(L, vStr("too many results to resume"))
    return -1
  ensureStack(L, L.top + result)
  for i in 0 ..< result: moveValue(addr rawData(L.stack)[L.top + i], addr rawData(co.stack)[co.top - result + i])
  L.top = L.top + result
  co.top = co.top - result
  if co.status == stDead:
    co.stack = @[]
    co.frames = @[]

proc coCreate(L: State; base, n: int): int {.nimcall, raises.} =
  push(L, newThread(L, base, n))
  result = 1

proc coResume(L: State; base, n: int): int {.nimcall, raises.} =
  let co = checkThread(L, base, n)
  result = continueThread(L, co, base + 1, n - 1)
  L.stack[L.top - abs(result) - 1] = vBool(result >= 0)       # the place of the thread or of an argument
  result = abs(result) + 1

proc wrapped(L: State; base, n: int): int {.nimcall, raises.} =
  let co = bound(L, base, 0).th
  result = continueThread(L, co, base, n)
  if result >= 0: return
  var error = L.stack[L.top - 1]
  if co.failed:
    discard closeThread(L, co)
    error = co.err
  if error.kind == kStr: failNative(L, error.s.s)
  raiseValue(L, error)

proc coWrap(L: State; base, n: int): int {.nimcall, raises.} =
  let co = newThread(L, base, n)
  push(L, newNative("wrap", wrapped, @[co]))
  result = 1

proc coYield(L: State; base, n: int): int {.nimcall, raises.} =
  yieldValues(L, n)
  result = 0

proc coStatus(L: State; base, n: int): int {.nimcall, raises.} =
  let co = checkThread(L, base, n)
  push(L, vStr(statusNames[co.status]))
  result = 1

proc coRunning(L: State; base, n: int): int {.nimcall, raises.} =
  push(L, vThread(L))
  push(L, vBool(L == L.g.main))
  result = 2

proc coIsYieldable(L: State; base, n: int): int {.nimcall, raises.} =
  let co = if n == 0: L else: checkThread(L, base, n)
  push(L, vBool(co != L.g.main and co.depth <= 1))
  result = 1

proc coClose(L: State; base, n: int): int {.nimcall, raises.} =
  let co = checkThread(L, base, n)
  if co.status in {stRunning, stNormal}: failNative(L, "cannot close a " & statusNames[co.status] & " coroutine")
  let ok = closeThread(L, co)
  push(L, vBool(ok))
  if ok: return 1
  push(L, co.err)
  result = 2

proc openCoroutine*(L: State) =
  let t = library(L, "coroutine")
  register(t, "create", coCreate)
  register(t, "resume", coResume)
  register(t, "wrap", coWrap)
  register(t, "yield", coYield, spYield)
  register(t, "status", coStatus)
  register(t, "running", coRunning)
  register(t, "isyieldable", coIsYieldable)
  register(t, "close", coClose)
