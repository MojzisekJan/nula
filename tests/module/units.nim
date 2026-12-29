# Checks of single modules of src, for what a script cannot see: tokens and their lines, the result of the parser, the parts of
# a table, exact borders of numbers, the search for the start of a match, damaged binary chunks, what is freed.
{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std/syncio
import ../../src/[value, numbers, lexer, syntax, parser, codegen, dump, tables, patterns, bytes, texts, state, collector,
  opcodes, nula]

var failures = 0
proc check(name: string; ok: bool) =
  if not ok:
    inc failures
    echo "failed: ", name

# ---- lexer ----

proc repeated(s: string; count: int): string =
  result = ""
  for i in 1 .. count: result.add s

proc tokens(source: string): string =
  ## Every token with its line, or the message of the error.
  result = ""
  var x = initLexer(source, "chunk")
  try:
    next x
    while x.tok.kind != tkEos:
      result.add (case x.tok.kind
        of tkNumber: numberToText(x.tok.val)
        of tkString: "<" & textOf(x, x.tok) & ">"
        of tkName: textOf(x, x.tok)
        else: tokenText(x.tok.kind, x.tok.c))
      result.add ":" & $x.line & " "
      next x
  except: result.add x.error

proc lexing =
  check "names and numbers", tokens("a1 _b 0x10 1e2 3..4") == "a1:1 _b:1 16:1 100.0:1 chunk:1: malformed number near '3..4'"
  check "operators", tokens("a//b...<<~=::") == "a:1 '//':1 b:1 '...':1 '<<':1 '~=':1 '::':1 "
  check "newlines", tokens("a\r\nb\n\rc\n\nd\re") == "a:1 b:2 c:3 d:5 e:6 "
  check "comments", tokens("a --[[ x\n]] b -- c\n--[==[ ]] ]==] d") == "a:1 b:2 d:3 "
  check "escapes", tokens("'\\65\\x42\\u{43}\\z  \n D\\\nE'") == "<ABCD\nE>:3 "
  check "long text", tokens("[[\nx\r\ny]] [=[]]]=]") == "<x\ny>:3 <]]>:3 "
  check "unfinished", tokens("x 'abc\n'") == "x:1 chunk:1: unfinished string near ''abc'"
  check "strange character", tokens("\1") == "'<\\1>':1 "
  var x = initLexer("a = c", "chunk")
  var ahead = ""
  try:
    next x
    if isNextChar(x, '=') and not isNextChar(x, '-'): ahead = textOf(x, x.tok)
    next x
    ahead.add x.tok.c
    next x
    ahead.add textOf(x, x.tok)
  except: ahead = "error"
  check "one token ahead", ahead == "a=c"
  var words = initLexer("a 'b' a b 'a' " & "x".repeated(41) & " '" & "x".repeated(41) & "'", "chunk")
  var places: seq[int32] = @[]
  try:
    next words
    while words.tok.kind != tkEos:
      places.add words.tok.word
      next words
  except: discard
  check "equal words", places == @[0'i32, 1'i32, 0'i32, 1'i32, 0'i32, 2'i32, NoWord]
  check "name of a chunk", chunkId("=stdin") == "stdin" and chunkId("@a.lua") == "a.lua" and chunkId("x = 1\ny") == "[string \"x = 1...\"]"

# ---- parser and code ----

proc messageOf(source: string): string =
  result = ""
  try: discard compile(source, "=c", result)
  except: discard

proc compiled(source: string): Proto =
  var error = ""
  try: result = compile(source, "=c", error)
  except: result = nil

proc count(p: Proto; op: Op): int =
  result = 0
  for i in 0 ..< p.code.len:
    if p.code[i].op == op: inc result

proc compiling =
  var error = ""
  var functions = 0
  var captured = false
  try:
    let tree = parse("local a, b <const> = 1, 2 local function f(x, ...) return a + b, function() return x end end", "=c", error)
    functions = tree.functions.len
    captured = tree.variables[0].captured and not tree.variables[1].captured and tree.functions[1].isVararg
  except: discard
  check "tree", functions == 3 and captured
  let p = compiled("local x = 1 local y <const> = 2 * 3 + 1 return x + y, 'a', 'a'")
  check "constants", p != nil and count(p, opAdd) == 0 and p.locVars.len == 1 and p.locVars[0].name == "x" and p.isVararg
  var texts = 0
  for i in 0 ..< p.k.len:
    if p.k[i].kind == kStr: inc texts
  check "one constant for equal texts", texts <= 1
  check "a line for each instruction", p.lines.len == p.code.len
  check "functions", compiled("return function(a, b) return function(...) end end").protos[0].numParams == 2
  check "messages", messageOf("goto x") == "c:1: no visible label 'x' for <goto> at line 1" and
    messageOf("local a <const> = 1\na = 2") == "c:2: attempt to assign to const variable 'a'" and
    messageOf("break") == "c:1: break outside loop at line 1" and
    messageOf("f(\n1") == "c:2: ')' expected (to close '(' at line 1) near <eof>" and
    messageOf("x = }") == "c:1: unexpected symbol near '}'"

proc nestedChunk(depth: int): string =
  ## Empty functions inside each other, without names and lines.
  const none = "\x80"
  const function = none & none & none & none & "\x82" & none & none & none & none
  result = substr(dump(compiled("return"), true), 0, 38)
  for i in 1 .. depth: result.add function & "\x81"
  result.add function & none & none & none
  for i in 1 .. depth: result.add none & none

proc dumping =
  let p = compiled("local a <close> = nil local t = {1.5, 'x', -3, [10] = true} return function(b) return a, b, t end")
  for strip in [false, true]:
    let data = dump(p, strip)
    var error = ""
    let q = undump(data, "copy", error)
    check "copy", q != nil and q.code.len == p.code.len and q.protos.len == 1 and (q.lines.len == 0) == strip and dump(q, strip) == data
    # A damaged chunk gives a message or a function. It is not executed, but reading it must stay in the text.
    var refused = 0
    for i in 0 ..< data.len:
      var damaged = data
      damaged[i] = char(ord(damaged[i]) xor 0x91)
      error = ""
      if undump(damaged, "damaged", error) == nil and error.len > 0: inc refused
      error = ""
      check "cut", undump(substr(data, 0, i - 1), "cut", error) == nil and error.len > 0
    check "damaged", refused >= 40
  var other = dump(p, false)
  let digit = 31 + 1 + 5         # behind the header, the number of upvalues and "nula "
  check "place of the version", substr(other, digit - 5, digit) == "nula " & $InstructionSet
  other[digit] = '1'
  var error = ""
  check "other instructions", undump(other, "old", error) == nil and error == "old: bad binary format (made by another interpreter)"
  # Functions inside functions, deeper than any source text can have them.
  check "nesting", undump(nestedChunk(100), "deep", error) != nil and undump(nestedChunk(100_000), "deep", error) == nil

# ---- numbers ----

proc numbersAndText =
  const big = 9007199254740993'i64          # 2^53 + 1, no float
  check "integers and floats", lessIF(9007199254740992'i64, 9007199254740994.0) and not lessIF(big, 9007199254740992.0) and
    lessEqFI(9007199254740992.0, big) and lessFI(9007199254740992.0, big) and lessEqIF(big, 9007199254740994.0) and
    not lessEqIF(high(int64), 9.2e18) and lessIF(high(int64), 9223372036854775808.0)
  let nan = 0.0 / 0.0
  check "nan", not lessIF(high(int64), nan) and not lessEqIF(high(int64), nan) and not lessFI(nan, high(int64)) and not lessEqFI(nan, high(int64))
  check "division", floorDiv(-7'i64, 2) == -4 and floorMod(-7'i64, 2) == 1 and floorDiv(low(int64), -1) == low(int64) and
    floorMod(low(int64), -1) == 0 and floorMod(5.5, -2.0) == -0.5
  check "shifts", shiftLeft(1, 63) == low(int64) and shiftLeft(1, 64) == 0 and shiftLeft(-1, -63) == 1 and
    shiftRight(-1, 63) == 1 and shiftRight(1, -1) == 2 and shiftRight(1, low(int64)) == 0 and shiftLeft(1, low(int64)) == 0
  var i = 0'i64
  check "to integer", floatToInt(-9223372036854775808.0, i) and i == low(int64) and not floatToInt(9223372036854775808.0, i) and
    not floatToInt(nan, i) and floatToInt(2.5, i, rFloor) and i == 2 and floatToInt(-2.5, i, rCeil) and i == -2
  var m = 0.0
  check "exponent", exponentOf(8.0, m) == 4 and m == 0.5 and exponentOf(5e-324, m) == -1073 and m == 0.5 and exponentOf(0.0, m) == 0
  check "powers of two", ldexp(1.0, -1074) == 5e-324 and ldexp(1.0, 1023) == 8.98846567431158e307 and ldexp(3.0, -1075) == 1e-323 and ldexp(1.0, 5000) == 1.0 / 0.0
  var v = vNil()
  check "text", parseNumber(" -0x10 ", v) and v.i == -16 and parseNumber("1e1", v) and v.f == 10.0 and not parseNumber("1x", v)
  check "text of floats", floatToText(1e15) == "1e+15" and floatToText(-0.0) == "-0.0" and floatToText(1.0 / 0.0) == "inf" and floatToText(3.0) == "3.0"

# ---- tables ----

proc tableParts =
  let t = newTable()
  for i in 1 .. 100: setInt(t, int64(i), vInt(int64(i)))
  check "array part", itemCount(t) == 128 or itemCount(t) == 64
  check "length", length(t) == 100 and getInt(t, 100).i == 100 and getInt(t, 101).kind == kNil
  set(t, vFloat(101.0), vBool(true))
  check "float key", getInt(t, 101).kind == kTrue and length(t) == 101
  let words = newTable(0, 5)
  check "size of the hash part", nodeCount(words) == 8
  let name = "name"
  setStr(words, name, vInt(1))
  setStr(words, vStr("na" & "me").s, vInt(2))       # another object with the same text
  setStr(words, vStr("other").s, vInt(3))
  check "texts", getStr(words, "name").i == 2 and getStr(words, "other").i == 3 and getStr(words, "none").kind == kNil
  setStr(words, "name", vNil())
  var key = vNil()
  var value = vNil()
  var seen = 0
  var found = next(words, vNil(), addr key, addr value)
  while found and key.kind != kNil:
    inc seen
    let last = key
    found = next(words, last, addr key, addr value)
  check "traversal without removed entries", seen == 1
  reserveItems(words, 10)
  check "reserved", itemCount(words) >= 10 and length(words) == 0
  # Texts of the program are kept once, but not when nothing else refers to them.
  let kept = sharedText(vStr("kept text"))
  for i in 1 .. 5000: discard sharedText(vStr("text " & $i))
  check "shared text", address(sharedText(vStr("kept " & "text"))) == address(kept)
  dropTexts()

# ---- patterns ----

proc found(L: State; text, pattern: string; first = 0): string =
  ## The start and the end of the first match from `first` on.
  let s = vStr(text)
  let p = vStr(pattern)
  var m {.noinit.}: Matcher
  start(m, s.s, p.s)
  result = "none"
  try:
    prepare(L, m, 0)
    var at = nextStart(m, first)
    while at <= text.len:
      restart(m)
      let last = match(L, m, at, 0)
      if last != NoMatch: return $at & "-" & $last & " " & $m.level
      if at == text.len: break
      at = nextStart(m, at + 1)
  except: result = "error"

proc matching =
  let L = newMainState()
  check "first character", found(L, "aaab", "b") == "3-4 0" and found(L, "aaa", "b") == "none"
  check "class", found(L, "ab12", "%d+") == "2-4 0" and found(L, "ab12", "([^%a])") == "2-3 1" and found(L, "", "%d*") == "0-0 0"
  check "balance and frontier", found(L, "x(a(b))y", "%b()") == "1-7 0" and found(L, "ab cd", "%f[%w]cd%f[%W]") == "3-5 0"
  check "captures", found(L, "xyxy", "((x)(y))%1") == "0-4 3" and found(L, "ab", "()b()") == "1-2 2"
  check "wrong pattern", found(L, "x", "[x") == "error"
  var m {.noinit.}: Matcher
  let s = vStr("one two two")
  let p = vStr("two")
  start(m, s.s, p.s)
  check "plain text", isPlain(m) and findText(m, 0) == 4 and findText(m, 5) == 8 and findText(m, 9) < 0

# ---- texts and memory ----

proc cuts =
  let text = "abcdefghijklmnopqrstuvwxyz"
  var ok = true
  for len in 0 .. 20:
    for i in 0 .. text.len - len:
      let v = cutText(at(readRawData(text), i), len)
      if v.s.s != (if len == 0: "" else: substr(text, i, i + len - 1)): ok = false
  check "cut texts", ok
  let a = cutText(readRawData(text), 5)
  let b = cutText(readRawData(text), 5)
  check "the same object", address(a) == address(b)
  dropCutTexts()

proc collecting =
  let L = newMainState()
  let weak = newTable()
  let mode = newTable()
  setStr(mode, "__mode", vStr("v"))
  setMeta(L, vTable(weak), mode)
  setStr(L.g.globals, "weak", vTable(weak))
  let kept = newTable()
  setStr(L.g.globals, "kept", vTable(kept))
  setInt(weak, 1, vTable(kept))
  block:
    let circle = newTable()
    setStr(circle, "self", vTable(circle))
    setInt(weak, 2, vTable(circle))
    setInt(weak, 3, vStr("a text is a value"))
  collect(L)
  check "weak values", getInt(weak, 1).kind == kTable and getInt(weak, 2).kind == kNil and getInt(weak, 3).kind == kStr

lexing()
compiling()
dumping()
numbersAndText()
tableParts()
matching()
cuts()
collecting()
echo (if failures == 0: "units: all right" else: "units: " & $failures & " failed")
quit(if failures == 0: 0 else: 1)
