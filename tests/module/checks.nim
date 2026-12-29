# Checks of src/nula.nim: errors, access, several interpreters, calls in both directions, values that outlive a call.
{.feature: "assumeSync".}      # one thread, so `inner` needs no lock

import std/syncio
import ../../src/nula

var failures = 0
proc check(name: string; ok: bool) =
  if not ok:
    inc failures
    echo "failed: ", name

proc runs(code: string): bool =
  var lua = newLua()
  result = lua.run(code)
  if not result: echo lua.error
  lua.close()

var inner: Lua          # the interpreter that `twice` calls again

proc twice(L: State; base, n: int): int {.nimcall, raises.} =
  let f = arg(L, base, n, 1)
  let first = inner.call(f, [arg(L, base, n, 2)])
  if inner.error.len > 0: raiseError(L, "twice: " & inner.error)
  push(L, inner.call(f, [first]))
  result = 1

proc errors =
  var lua = newLua()
  check "syntax error", not lua.run("x = = 1", "a.lua") and lua.error == "a.lua:1: unexpected symbol near '='"
  check "error value", not lua.run("error({})") and lua.error == "(error object is a table value)"
  check "empty message", not lua.run("error('', 0)") and lua.error.len > 0
  check "after errors", lua.run("x = 1") and lua.error == "" and lua["x"].toInt == 1
  check "deep calls", not lua.run("local function f() return 1 + f() end f()") and lua.error.len > 0
  for i in 1 .. 1000: discard lua.call("missing")
  for i in 1 .. 1000: discard lua.run("error('again')")
  check "stack after errors", lua.state.top == 0 and lua.state.nf == 0
  lua.close()

proc access =
  check "no files", runs("""
    assert(io == nil and os == nil and require == nil and package == nil and debug == nil)
    assert(dofile == nil and loadfile == nil and string.dump == nil and ("").dump == nil)
    assert(load('return 1 + 1')() == 2)
    assert(load('return x', 'c', 't', { x = 5 })() == 5)
    local parts = { 'return ', '7' }
    assert(load(function() return table.remove(parts, 1) end)() == 7)
    local f, message = load('\27Lua', 'c', 'b')
    assert(f == nil and message:find('attempt to load a binary chunk'))
    assert(getmetatable('').__index == string)""")
  var lua = newLua(accessAll)
  check "all libraries", lua.run("assert(io and os and debug and package and require('string') == string and string.dump)")
  lua.close()

proc nested =
  inner = newLua()
  inner.put("twice", twice)
  check "calls in both directions", inner.run("""
    assert(twice(function(x) return x * 3 end, 2) == 18)
    assert(twice(function(x) return twice(function(y) return y + 1 end, x) end, 2) == 6)
    local ok, message = pcall(twice, function() error('inside') end, 1)
    assert(not ok and message:find('^twice: script:%d+: inside$'), message)
    ok, message = pcall(function() twice(function() error('second', 0) end, 1) end)
    assert(not ok and message:find('^script:%d+: twice: second$'), message)""")
  if inner.error.len > 0: echo inner.error
  inner.close()

proc several =
  var a = newLua()
  var b = newLua()
  check "a", a.run("x = {} for i = 1, 3000 do x[i] = { i } end")
  check "b", b.run("x = 'b' t = {} for i = 1, 3000 do t[i] = { t } end")
  a.close()
  check "b after a", b.run("collectgarbage() assert(x == 'b' and #t == 3000 and t[7][1] == t)")
  var c = newLua()
  check "c", c.run("local s = '' for i = 1, 300 do s = s .. i end x = #s") and c["x"].toInt == 792
  b.close()
  check "c after b", c.run("collectgarbage() assert(x == 792 and ('abc'):upper() == 'ABC')")
  c.close()

proc values =
  var lua = newLua()
  let t = lua.newTable()
  t.put("name", toLua("heron"))
  for i in 1 .. 100: t.put(i, toLua(i * i))
  discard lua.run("collectgarbage()")
  check "table of the program", t["name"].toText == "heron" and t.len == 100 and t[10].toInt == 100
  lua.put("t", t)
  check "seen by Lua", lua.run("assert(t.name == 'heron' and #t == 100) t.name = nil")
  check "changed by Lua", t["name"].isNil and t["name"]["more"].isNil
  check "conversions", toLua(2.0).toInt == 2 and toLua(2.5).toInt(-1) == -1 and toLua("2").toInt(-1) == -1 and
    toLua(18014398509481984.0).toInt == 18014398509481984 and toLua(1.0e19).toInt(-1) == -1 and toLua(3).toFloat == 3.0 and not vNil().toBool and toLua(0).toBool
  check "many results", lua.callAll(lua["string"]["byte"], [toLua("abcd"), toLua(1), toLua(-1)]).len == 4
  lua.close()

proc finalizers =
  var lua = newLua()
  check "set up", lua.run("log = '' function make() return setmetatable({}, { __gc = function() log = log .. 'x' end }) end")
  block:
    let kept = lua.call("make")
    lua.put("kept", kept)
  check "kept in a variable", lua.run("collectgarbage() assert(log == '')")
  check "dropped", lua.run("kept = nil collectgarbage() assert(log == 'x', log)")
  lua.close()

proc mainThread =
  ## `close` also frees everything if a script holds the main thread. Shows up as a leak in lengi.
  check "main thread", runs("X = coroutine.running() Y = { X } Y[2] = Y")

type Knot = ref object
  other: nil Knot
  data: array[16, int]

proc makeCycles =
  for i in 0 ..< 100_000:
    let a = Knot(other: nil)
    let b = Knot(other: a)
    a.other = b

proc cyclesOfTheProgram =
  let before = getOccupiedMem()
  block:
    var a = newLua()
    var b = newLua()
    a.close()
    b.close()
  makeCycles()
  check "cycles are freed after the last close", getOccupiedMem() < before + (4 shl 20)

errors()
access()
mainThread()
nested()
several()
values()
finalizers()
cyclesOfTheProgram()
echo (if failures == 0: "module: all right" else: "module: " & $failures & " failed")
quit(if failures == 0: 0 else: 1)
