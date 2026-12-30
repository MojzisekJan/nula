# What native functions need: their arguments, errors about them, and tables of functions.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, tables, state, files

proc argError*(L: State; arg: int; msg: string) {.raises, noreturn.} =
  var isMethod = false
  let name = nativeName(L, isMethod)
  var n = arg
  if isMethod:
    dec n
    if n == 0: failNative(L, "calling '" & name & "' on bad self (" & msg & ")")
  failNative(L, "bad argument #" & $n & " to '" & name & "' (" & msg & ")")

proc argTypeError*(L: State; base, n, arg: int; expected: string) {.raises, noreturn.} =
  var got = "no value"
  if arg <= n:
    let v = L.stack[base + arg - 1]
    got = if v.kind == kLight: "light userdata" else: typeNameOf(L, v)
  argError(L, arg, expected & " expected, got " & got)

proc checkAny*(L: State; base, n, arg: int) {.raises.} =
  if arg > n: argError(L, arg, "value expected")

proc checkTable*(L: State; base, n, arg: int) {.raises.} =
  if arg > n or L.stack[base + arg - 1].kind != kTable: argTypeError(L, base, n, arg, "table")

proc argument*(L: State; base, arg: int): ptr Value {.inline.} =
  ## Only for `arg` <= the number of arguments.
  addr rawData(L.stack)[base + arg - 1]

proc convertInt(L: State; base, n, arg: int): int64 {.raises, noinline.} =
  result = 0
  if arg > n: argTypeError(L, base, n, arg, "number")
  let v {.cursor.} = L.stack[base + arg - 1]
  if not toInt(v, result):
    var number = vNil()
    if toNumber(v, number): argError(L, arg, "number has no integer representation")
    argTypeError(L, base, n, arg, "number")

proc checkInt*(L: State; base, n, arg: int): int64 {.raises, inline.} =
  if arg <= n and argument(L, base, arg).kind == kInt: argument(L, base, arg).i
  else: convertInt(L, base, n, arg)

proc checkString*(L: State; base, n, arg: int): string {.raises.} =
  if arg > n: argTypeError(L, base, n, arg, "string")
  let v = L.stack[base + arg - 1]
  if v.kind == kStr: result = v.s.s
  elif isNumber(v): result = numberToText(v)
  else: argTypeError(L, base, n, arg, "string")

proc optional*(L: State; base, n, arg: int): Value =
  if arg > n: vNil() else: L.stack[base + arg - 1]

proc isAbsent*(L: State; base, n, arg: int): bool {.inline.} =
  ## Missing or nil.
  arg > n or argument(L, base, arg).kind == kNil

proc optionalInt*(L: State; base, n, arg: int; default: int64): int64 {.raises, inline.} =
  if isAbsent(L, base, n, arg): default else: checkInt(L, base, n, arg)

proc convertFloat(L: State; base, n, arg: int): float {.raises, noinline.} =
  result = 0.0
  if arg > n or not toFloat(L.stack[base + arg - 1], result): argTypeError(L, base, n, arg, "number")

proc checkFloat*(L: State; base, n, arg: int): float {.raises, inline.} =
  if arg <= n and argument(L, base, arg).kind == kFloat: argument(L, base, arg).f
  else: convertFloat(L, base, n, arg)

proc convertStr(L: State; base, n, arg: int) {.raises, noinline.} =
  if arg > n: argTypeError(L, base, n, arg, "string")
  let at = base + arg - 1
  if isNumber(L.stack[at]):
    let s = numberToText(L.stack[at])
    L.stack[at] = vStr(s)
  if L.stack[at].kind != kStr: argTypeError(L, base, n, arg, "string")

proc checkStr*(L: State; base, n, arg: int): StrObj {.raises, inline.} =
  ## Like `checkString`. A number in the stack becomes a string, so the stack keeps the text alive.
  if arg > n or argument(L, base, arg).kind != kStr: convertStr(L, base, n, arg)
  result = argument(L, base, arg).s

proc checkOption*(L: State; base, n, arg: int; default: string; names: openArray[string]): int {.raises.} =
  ## The number of the string in `names`. Without a default the argument must be there.
  let s = if default.len > 0 and isAbsent(L, base, n, arg): default else: checkString(L, base, n, arg)
  for i in 0 ..< names.len:
    if names[i] == s: return i
  argError(L, arg, "invalid option '" & s & "'")

proc optionalString*(L: State; base, n, arg: int; default: string): string {.raises.} =
  if isAbsent(L, base, n, arg): default else: checkString(L, base, n, arg)

proc position*(i: int64; len: int): int64 =
  ## Negative positions count from the end, 0 is before the first character.
  if i >= 0: i
  elif i < -int64(len): 0'i64
  else: int64(len) + i + 1

proc checkFunction*(L: State; base, n, arg: int) {.raises.} =
  if arg > n or L.stack[base + arg - 1].kind notin {kClosure, kNative}: argTypeError(L, base, n, arg, "function")

proc bound*(L: State; base, i: int): Value {.inline.} =
  ## A value that belongs to the running native function.
  L.stack[base - 1].nat.up[i]

proc newNative*(name: string; fn: NativeFn; up: sink seq[Value]): Value =
  vNative(Native(name: name, fn: fn, special: spNone, up: up))

proc register*(t: LuaTable; name: string; fn: NativeFn; special = spNone) =
  setStr(t, name, vNative(Native(name: name, fn: fn, special: special, up: @[])))

proc library*(L: State; name: string): LuaTable =
  ## A new table in a global variable.
  result = newTable()
  setStr(L.g.globals, name, vTable(result))
  setStr(getStr(L.g.registry, "_LOADED").t, name, vTable(result))

# ---- results of the operating system ----

proc pushOutcome*(L: State; ok: bool; name: string): int {.raises.} =
  ## true, or nil, a message and the number of the error.
  let code = errno()
  if ok:
    push(L, vBool(true))
    return 1
  let msg = if code != 0: errorText(code) else: "(no extra info)"
  push(L, vNil())
  push(L, vStr(if name.len > 0: name & ": " & msg else: msg))
  push(L, vInt(code))
  result = 3

proc pushExit*(L: State; status: int): int {.raises.} =
  ## What became of a process. The status holds the signal in its lowest 7 bits and the exit code above them.
  if status != 0 and errno() != 0: return pushOutcome(L, false, "")
  let signal = status and 127
  let code = if signal == 0: (status shr 8) and 255 else: signal
  push(L, (if signal == 0 and code == 0: vBool(true) else: vNil()))
  push(L, vStr(if signal == 0: "exit" else: "signal"))
  push(L, vInt(code))
  result = 3
