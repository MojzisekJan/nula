# Lua inside another program, see doc/embedding.md.
#
#   var lua = newLua()
#   if not lua.run("function double(x) return 2 * x end"): echo lua.error
#   echo lua.call("double", [toLua(21)]).toInt

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, tables, state, vm, args, chunks
import baselib, packlib, corolib, tablib, iolib, oslib, strlib, mathlib, utf8lib, debuglib

export Value, Kind, State, NativeFn, push, vNil

type
  Lua* = object
    ## An interpreter with its own global variables.
    state*: State
    error*: string      ## the message of the last `run`, `runFile` or `call`, empty if there was no error

  Access* = enum
    accessNone,         ## scripts have no files, no other programs, no `os`, `debug` and `require`
    accessAll           ## all libraries of Lua

# ---- values ----

proc toLua*(x: int): Value = vInt(int64(x))
proc toLua*(x: float): Value = vFloat(x)
proc toLua*(x: bool): Value = vBool(x)
proc toLua*(x: string): Value = vStr(x)

proc isNil*(v: Value): bool = v.kind == kNil
proc isTable*(v: Value): bool = v.kind == kTable
proc isFunction*(v: Value): bool = v.kind == kClosure or v.kind == kNative

proc toInt*(v: Value; default = 0): int =
  ## An integer, or a float without a fraction. Anything else gives the default.
  result = default
  if v.kind == kInt: result = int(v.i)
  elif v.kind == kFloat and v.f >= -9007199254740992.0 and v.f <= 9007199254740992.0:
    let whole = int(v.f)
    if float(whole) == v.f: result = whole

proc toFloat*(v: Value; default = 0.0): float =
  if v.kind == kFloat: v.f
  elif v.kind == kInt: float(v.i)
  else: default

proc toBool*(v: Value): bool = truthy(v)
  ## As in Lua: only `nil` and `false` are false.

proc toText*(v: Value; default = ""): string =
  ## The text of a string. Numbers are not converted.
  if v.kind == kStr: v.s.s else: default

# ---- tables ----

proc newTable*(lua: Lua): Value = vTable(tables.newTable())

proc `[]`*(t: Value; key: string): Value =
  ## Without metamethods. `nil` if there is no such entry or `t` is not a table.
  if t.kind == kTable: getStr(t.t, key) else: vNil()

proc `[]`*(t: Value; index: int): Value =
  if t.kind == kTable: getInt(t.t, int64(index)) else: vNil()

proc put*(t: Value; key: string; v: Value) =
  ## Without metamethods. Does nothing if `t` is not a table.
  if t.kind == kTable: setStr(t.t, key, v)

proc put*(t: Value; index: int; v: Value) =
  if t.kind == kTable: setInt(t.t, int64(index), v)

proc len*(t: Value): int =
  ## The length of a table or string, as `#` without metamethods.
  if t.kind == kTable: int(length(t.t))
  elif t.kind == kStr: t.s.s.len
  else: 0

# ---- the interpreter ----

proc loadText(L: State; base, n: int): int {.nimcall, raises.} =
  ## `load` that refuses compiled code, because damaged compiled code can break the interpreter.
  for i in n ..< 3: push(L, vNil())
  L.stack[base + 2] = vStr("t")
  result = bound(L, base, 0).nat.fn(L, base, max(n, 3))

var openCount = 0       ## interpreters that are not closed

proc newLua*(access = accessNone): Lua =
  let L = newMainState()
  inc openCount
  openBase(L)
  if access == accessAll: openPackage(L)
  openCoroutine(L)
  openTable(L)
  if access == accessAll:
    openIo(L)
    openOs(L)
  openString(L)
  openMath(L)
  openUtf8(L)
  if access == accessAll: openDebug(L)
  else:
    let g = L.g.globals
    setStr(g, "dofile", vNil())
    setStr(g, "loadfile", vNil())
    setStr(getStr(g, "string").t, "dump", vNil())
    setStr(g, "load", newNative("load", loadText, @[getStr(g, "load")]))
  result = Lua(state: L, error: "")

proc close*(lua: var Lua) =
  ## Runs the finalizers that are left and frees the interpreter. Values of it must not be used any more. After the last
  ## one Nimony looks for cycles by itself again.
  let L = lua.state
  if L == nil: return
  try: closeState(L)
  except: discard
  L.g.main = nil        # the two refer to each other
  lua.state = nil
  GC_fullCollect()
  dec openCount
  if openCount == 0: GC_enableOrc()

proc `[]`*(lua: Lua; name: string): Value = getStr(lua.state.g.globals, name)
  ## A global variable.

proc put*(lua: Lua; name: string; v: Value) = setStr(lua.state.g.globals, name, v)

proc function*(name: string; fn: NativeFn): Value = newNative(name, fn, @[])
  ## A proc that Lua can call. `name` is only used in messages.

proc put*(lua: Lua; name: string; fn: NativeFn) = lua.put(name, function(name, fn))

proc describe(L: State; v: Value): string =
  if v.kind == kStr: v.s.s
  elif isNumber(v): toText(L, v)
  else: "(error object is a " & typeName(v) & " value)"

proc callAll*(lua: var Lua; f: Value; arguments: openArray[Value]): seq[Value] =
  ## All results. If there is an error, the result is empty and `lua.error` has the message.
  let L = lua.state
  result = @[]
  let fn = L.top
  var error = ""        # `lua.error` can change during the call, if a proc of the program calls Lua again
  try:
    ensureStack(L, fn + arguments.len + 3)
    L.stack[fn] = L.g.quiet
    L.stack[fn + 1] = f
    for i in 0 ..< arguments.len: L.stack[fn + 2 + i] = arguments[i]
    L.top = fn + 2 + arguments.len
    if protectedCall(L, fn, arguments.len):
      for i in fn + 1 ..< L.top: result.add L.stack[i]
    else:
      error = describe(L, L.stack[fn + 1])
      if error.len == 0: error = "error without a message"
  except: error = "error in error handling"
  lua.error = error
  L.top = fn

proc call*(lua: var Lua; f: Value; arguments: openArray[Value]): Value =
  ## The first result. `nil` without one, or if there is an error, then `lua.error` has the message.
  let all = callAll(lua, f, arguments)
  result = if all.len > 0: all[0] else: vNil()

proc call*(lua: var Lua; name: string; arguments: openArray[Value]): Value =
  let f = lua[name]
  if f.kind == kNil:
    lua.error = "there is no function '" & name & "'"
    return vNil()
  result = call(lua, f, arguments)

proc call*(lua: var Lua; name: string): Value =
  let none: seq[Value] = @[]
  result = call(lua, name, none)

proc start(lua: var Lua; f: Value; error: string): bool =
  if f.kind == kNil:
    lua.error = error
    return false
  let none: seq[Value] = @[]
  discard callAll(lua, f, none)
  result = lua.error.len == 0

proc run*(lua: var Lua; code: string; name = "script"): bool =
  ## Compiles and runs the text of a script. `name` is the one in messages. False if there is an error, see `lua.error`.
  var error = ""
  let f = loadChunk(lua.state, code, "=" & name, vTable(lua.state.g.globals), error, "t")
  result = start(lua, f, error)

proc runFile*(lua: var Lua; path: string): bool =
  var error = ""
  let f = loadFile(lua.state, path, false, vTable(lua.state.g.globals), error, "t")
  result = start(lua, f, error)

# ---- for a proc that Lua calls ----

proc raiseError*(L: State; message: string) {.raises, noreturn.} = failNative(L, message)
  ## An error in Lua, with the file and line of the call in front of the message.

proc intArg*(L: State; base, n, number: int): int {.raises.} = int(checkInt(L, base, n, number))
  ## Argument `number`, from 1 on. A wrong type is an error in Lua, with the message that Lua's own functions give.

proc floatArg*(L: State; base, n, number: int): float {.raises.} = checkFloat(L, base, n, number)
proc textArg*(L: State; base, n, number: int): string {.raises.} = checkString(L, base, n, number)
proc arg*(L: State; base, n, number: int): Value = optional(L, base, n, number)
  ## `nil` if it is absent.
