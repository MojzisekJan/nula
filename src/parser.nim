# The parser: tokens to a syntax tree. It also finds out what each name means and checks gotos, labels and constants.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, lexer, syntax, bytes

const
  MaxLevels = 198         ## nesting of statements and expressions, 200 calls in the original
  MaxUpvalues = 255
  NodesPerStep = 1024     ## more nodes than one step of the parser adds between two checks of the memory
  UnaryPriority = 12
  BreakWord = -2'i32      ## the name of the label behind a loop

type
  Block = object
    active: int           ## variables outside of the block
    firstLabel: int       ## start in Scope.visible
    firstGoto: int        ## start in Scope.pending

  Goto = object
    node, word: int32
    line: int
    active: int           ## active variables, corrected when a block ends

  Scope = object
    ## A function that is being read.
    fn: int
    active: seq[int32]    ## variables that are visible now
    visible: seq[int32]   ## labels that are visible now
    pending: seq[Goto]    ## gotos to labels that were not found yet
    blocks: seq[Block]

  Parser = object
    x: Lexer
    t: Tree
    scopes: seq[Scope]
    nextCheck: int        ## the number of nodes when the memory is checked again
    level: int
    env: int32            ## the word `_ENV`
    forFunctions: bool    ## fills `Function.outerConstants`

  List = object
    ## Nodes linked by `next`.
    first, last: int32

# ---- nodes ----

proc node(p: var Parser; kind: NodeKind; line: int; a = 0'i32; b = 0'i32; c = 0'i32): int32 =
  result = int32(p.t.nodes.len)
  p.t.nodes.add SynNode(kind: kind, op: oAdd, line: int32(line), next: 0, a: a, b: b, c: c, d: 0, e: 0, at: int32(line),
    last: 0)

proc operation(p: var Parser; kind: NodeKind; op: Operator; line: int; a, b: int32): int32 =
  result = node(p, kind, line, a, b)
  p.t.nodes[int(result)].op = op

proc literal(p: var Parser; kind: NodeKind; v: Value): int32 =
  p.t.literals.add v
  result = node(p, kind, p.x.line, int32(p.t.literals.len - 1))

proc wordLiteral(p: var Parser; word: int32): int32 =
  ## All constants with the same short text are one literal.
  var place = p.x.words[int(word)].literal
  if place < 0:
    place = int32(p.t.literals.len)
    p.t.literals.add vStr(p.x.words[int(word)].text)
    p.x.words[int(word)].literal = place
  result = node(p, nString, p.x.line, place)

proc stringLiteral(p: var Parser): int32 =
  ## The current token.
  let word = p.x.tok.word
  if word != NoWord: return wordLiteral(p, word)
  let text = p.x.tok.val
  result = literal(p, nString, text)

proc settle(p: var Parser; n: int32) =
  ## The value of the expression is fetched now, also the one of the last operand of `and` and `or`.
  var i = int(n)
  while true:
    p.t.nodes[i].at = int32(p.x.lastLine)
    let kind = p.t.nodes[i].kind
    if kind == nAnd or kind == nOr: i = int(p.t.nodes[i].b)
    elif kind == nUnary and p.t.nodes[i].op == oNot:
      i = int(p.t.nodes[i].a)
      if p.t.nodes[i].kind in {nIndex, nUpval}: break        # fetched for the `not`
    else: break

proc append(p: var Parser; list: var List; n: int32) =
  if list.first == 0: list.first = n
  else: p.t.nodes[int(list.last)].next = n
  list.last = n

proc lastOf(p: Parser; first: int32): int32 =
  result = first
  while p.t.nodes[int(result)].next != 0: result = p.t.nodes[int(result)].next

proc kindOf(p: Parser; n: int32): NodeKind = p.t.nodes[int(n)].kind

proc isConstant(p: Parser; n: int32): bool = kindOf(p, n) in {nNil, nTrue, nFalse, nNumber, nString}

# ---- tokens ----

proc checkToken(p: var Parser; kind: Tok) {.raises.} =
  if p.x.tok.kind != kind: failHere(p.x, tokenText(kind, ' ') & " expected")

proc expect(p: var Parser; kind: Tok) {.raises.} =
  checkToken(p, kind)
  next p.x

proc expectChar(p: var Parser; c: char) {.raises.} =
  if not isChar(p.x, c): failHere(p.x, tokenText(tkChar, c) & " expected")
  next p.x

proc accept(p: var Parser; kind: Tok): bool {.raises.} =
  result = p.x.tok.kind == kind
  if result: next p.x

proc acceptChar(p: var Parser; c: char): bool {.raises.} =
  result = isChar(p.x, c)
  if result: next p.x

proc failMatch(p: var Parser; what, opening: string; line: int) {.raises.} =
  if line == p.x.line: failHere(p.x, what & " expected")
  failHere(p.x, what & " expected (to close " & opening & " at line " & $line & ")")

proc expectEnd(p: var Parser; opening: Tok; line: int; closing = tkEnd) {.raises.} =
  if p.x.tok.kind != closing: failMatch(p, tokenText(closing, ' '), tokenText(opening, ' '), line)
  next p.x

proc expectClosing(p: var Parser; closing, opening: char; line: int) {.raises.} =
  if not isChar(p.x, closing): failMatch(p, tokenText(tkChar, closing), tokenText(tkChar, opening), line)
  next p.x

proc name(p: var Parser): int32 {.raises.} =
  ## As a word of the lexer.
  checkToken(p, tkName)
  result = p.x.tok.word
  next p.x

proc checkMemory(p: var Parser) {.raises.} =
  ## Space for the nodes until the next check, and for everything else that belongs to them.
  let count = p.t.nodes.len
  p.nextCheck = max(count + count div 4, 1 shl 16)
  if not reserve(p.t.nodes, p.nextCheck + NodesPerStep) or not hasMemory(count * (2 * sizeof(Value))):
    p.x.error = "not enough memory"
    raise SyntaxError

proc enter(p: var Parser) {.raises.} =
  if p.t.nodes.len >= p.nextCheck: checkMemory p
  inc p.level
  if p.level >= MaxLevels:
    p.x.error = TooDeep
    raise SyntaxError

proc leave(p: var Parser) = dec p.level

proc checkLimit(p: var Parser; n, limit: int; what: string) {.raises.} =
  if n <= limit: return
  let line = p.t.functions[p.scopes[p.scopes.len - 1].fn].line
  let place = if line == 0: "main function" else: "function at line " & $line
  failHere(p.x, "too many " & what & " (limit is " & $limit & ") in " & place)

# ---- variables ----

proc newVariable(p: var Parser; word: int32; name: string): int32 =
  ## Not visible yet, see `activate`.
  result = int32(p.t.variables.len)
  p.t.variables.add Variable(name: name, word: word, hidden: -1, level: int32(p.scopes.len - 1), attrib: atNone,
    captured: false, constant: 0, reg: 0)

proc newVariable(p: var Parser; word: int32): int32 = newVariable(p, word, textOf(p.x, word))

proc checkVariables(p: var Parser; more: int) {.raises.} =
  let top = p.scopes.len - 1
  checkLimit(p, p.scopes[top].active.len + more, MaxVariables, "local variables")

proc declare(p: var Parser; word: int32; earlier: int): int32 {.raises.} =
  ## A new variable, `earlier` of the same statement are not visible yet.
  checkVariables(p, earlier + 1)
  result = newVariable(p, word)

proc activate(p: var Parser; v: int32) =
  p.scopes[p.scopes.len - 1].active.add v
  let word = int(p.t.variables[int(v)].word)
  if word >= 0:
    p.t.variables[int(v)].hidden = p.x.words[word].variable
    p.x.words[word].variable = v

proc deactivate(p: var Parser; count: int) =
  ## Only the first `count` variables of the function stay visible.
  let s = addr p.scopes[p.scopes.len - 1]
  for i in countdown(s.active.len - 1, count):
    let v = addr p.t.variables[int(s.active[i])]
    if v.word >= 0'i32: p.x.words[int(v.word)].variable = v.hidden
  shrink(s.active, count)

proc findUpvalue(p: Parser; scope: int; word: int32): int =
  let f = p.scopes[scope].fn
  for i in 0 ..< p.t.functions[f].upvalues.len:
    if p.t.functions[f].upvalues[i].word == word: return i
  result = -1

type Meaning = enum mGlobal, mLocal, mUpvalue, mConstant

proc resolve(p: var Parser; scope: int; word: int32; index: var int32): Meaning {.raises.} =
  ## Adds the upvalues that are needed on the way.
  let v = p.x.words[int(word)].variable
  if v >= 0:
    index = v
    if p.t.variables[int(v)].attrib == atConstant: return mConstant
    if int(p.t.variables[int(v)].level) == scope: return mLocal
  elif word != p.env: return mGlobal
  let u = findUpvalue(p, scope, word)
  if u >= 0:
    index = int32(u)
    return mUpvalue
  let outer = resolve(p, scope - 1, word, index)        # the chunk itself has the upvalue _ENV
  var attrib = atNone
  if outer == mLocal:
    p.t.variables[int(index)].captured = true
    attrib = p.t.variables[int(index)].attrib
  else:
    attrib = p.t.functions[p.scopes[scope - 1].fn].upvalues[int(index)].attrib
  let f = p.scopes[scope].fn
  let count = p.t.functions[f].upvalues.len
  checkLimit(p, count + 1, MaxUpvalues, "upvalues")
  p.t.functions[f].upvalues.add Upvalue(name: textOf(p.x, word), word: word, fromLocal: outer == mLocal, source: index,
    attrib: attrib)
  index = int32(count)
  result = mUpvalue

proc copyOf(p: var Parser; n: int32): int32 =
  ## A constant is used at several places, but a node can be in one list only.
  var c = p.t.nodes[int(n)]
  c.next = 0
  result = int32(p.t.nodes.len)
  p.t.nodes.add c

proc noteOuterConstant(p: var Parser; v: int32) =
  ## The constant `v` is used without an upvalue. Remembers it for a function that is compiled separately.
  var f = p.scopes[p.scopes.len - 1].fn
  while f > 0 and int(v) < p.t.functions[f].firstParam:
    for i in 0 ..< p.t.functions[f].outerConstants.len:
      if p.t.functions[f].outerConstants[i] == v: return        # then the enclosing functions have it too
    p.t.functions[f].outerConstants.add v
    f = p.t.functions[f].parent

proc variable(p: var Parser; word: int32; line: int): int32 {.raises.} =
  var index = 0'i32
  case resolve(p, p.scopes.len - 1, word, index)
  of mLocal: result = node(p, nLocal, line, index)
  of mUpvalue: result = node(p, nUpval, line, index)
  of mConstant:
    if p.forFunctions: noteOuterConstant(p, index)
    result = copyOf(p, p.t.variables[int(index)].constant)
  of mGlobal:
    let env = variable(p, p.env, line)
    let key = wordLiteral(p, word)
    result = node(p, nIndex, line, env, key)

proc checkWritable(p: var Parser; n, word: int32) {.raises.} =
  ## `word` is the name in the source, a constant has no other.
  var attrib = atNone
  var shown = ""
  let index = int(p.t.nodes[int(n)].a)
  case kindOf(p, n)
  of nLocal:
    attrib = p.t.variables[index].attrib
    shown = p.t.variables[index].name
  of nUpval:
    let f = p.scopes[p.scopes.len - 1].fn
    attrib = p.t.functions[f].upvalues[index].attrib
    shown = p.t.functions[f].upvalues[index].name
  of nIndex: discard
  else:
    attrib = atConstant
    shown = textOf(p.x, word)
  if attrib != atNone: fail(p.x, "attempt to assign to const variable '" & shown & "'")

# ---- blocks, labels and gotos ----

proc openBlock(p: var Parser) =
  let s = addr p.scopes[p.scopes.len - 1]
  s.blocks.add Block(active: s.active.len, firstLabel: s.visible.len, firstGoto: s.pending.len)

proc newLabel(p: var Parser; word: int32; line: int): int32 =
  result = int32(p.t.labels.len)
  p.t.labels.add Label(word: word, line: line, active: 0, pc: -1)

proc solve(p: var Parser; label: int32) {.raises.} =
  ## Connects the gotos of the current block that wait for this label.
  let s = addr p.scopes[p.scopes.len - 1]
  let word = p.t.labels[int(label)].word
  let active = p.t.labels[int(label)].active
  var kept = s.blocks[s.blocks.len - 1].firstGoto
  for i in kept ..< s.pending.len:
    let g = s.pending[i]
    if g.word == word:
      if g.active < active:
        let v = int(s.active[g.active])
        fail(p.x, "<goto " & textOf(p.x, word) & "> at line " & $g.line & " jumps into the scope of local '" &
          p.t.variables[v].name & "'")
      p.t.nodes[int(g.node)].a = label
    else:
      s.pending[kept] = g
      inc kept
  shrink(s.pending, kept)

proc closeBlock(p: var Parser) {.raises.} =
  let top = p.scopes.len - 1
  let b = pop(p.scopes[top].blocks)
  deactivate(p, b.active)
  shrink(p.scopes[top].visible, b.firstLabel)
  if p.scopes[top].blocks.len > 0:
    for i in b.firstGoto ..< p.scopes[top].pending.len:
      if p.scopes[top].pending[i].active > b.active: p.scopes[top].pending[i].active = b.active
  elif p.scopes[top].pending.len > 0:
    let g = p.scopes[top].pending[0]
    if g.word == BreakWord: fail(p.x, "break outside loop at line " & $g.line)
    fail(p.x, "no visible label '" & textOf(p.x, g.word) & "' for <goto> at line " & $g.line)

proc findLabel(p: Parser; word: int32): int32 =
  let s = p.scopes.len - 1
  for i in 0 ..< p.scopes[s].visible.len:
    let l = p.scopes[s].visible[i]
    if p.t.labels[int(l)].word == word: return l
  result = -1

proc jump(p: var Parser; word: int32; line: int): int32 =
  ## A goto or a break.
  let top = p.scopes.len - 1
  result = node(p, nGoto, line, -1, (if word == BreakWord: 1'i32 else: 0'i32))
  let l = findLabel(p, word)
  if l >= 0: p.t.nodes[int(result)].a = l
  else: p.scopes[top].pending.add Goto(node: result, word: word, line: line, active: p.scopes[top].active.len)

proc openLoop(p: var Parser): int32 =
  openBlock p
  result = newLabel(p, BreakWord, 0)

proc closeLoop(p: var Parser; label: int32) {.raises.} =
  ## The label for `break` is behind the loop, outside of all its variables.
  let top = p.scopes.len - 1
  let outside = p.scopes[top].blocks[p.scopes[top].blocks.len - 1].active
  p.t.labels[int(label)].active = outside
  deactivate(p, outside)
  solve(p, label)
  closeBlock p

# ---- expressions ----

proc expression(p: var Parser): int32 {.raises.}
proc statement(p: var Parser): int32 {.raises.}
proc block0(p: var Parser): int32 {.raises.}

proc blockEnds(p: Parser; withUntil: bool): bool =
  case p.x.tok.kind
  of tkElse, tkElseif, tkEnd, tkEos: true
  of tkUntil: withUntil
  else: false

proc statements(p: var Parser): int32 {.raises.} =
  var list = List(first: 0, last: 0)
  while not blockEnds(p, true):
    let isReturn = p.x.tok.kind == tkReturn
    let s = statement(p)
    if s != 0: append(p, list, s)
    if isReturn: break
  result = list.first

proc parameters(p: var Parser; f: int) {.raises.} =
  if not isChar(p.x, ')'):
    while true:
      if p.x.tok.kind == tkName:
        let v = declare(p, p.x.tok.word, 0)
        next p.x
        activate(p, v)
        inc p.t.functions[f].numParams
      elif accept(p, tkDots):
        p.t.functions[f].isVararg = true
        break
      else: failHere(p.x, "<name> or '...' expected")
      if not acceptChar(p, ','): break

proc newFunction(p: var Parser; line: int; isVararg: bool): int =
  result = p.t.functions.len
  let parent = if p.scopes.len > 0: p.scopes[p.scopes.len - 1].fn else: -1
  p.t.functions.add Function(parent: parent, firstParam: p.t.variables.len, numParams: 0, isVararg: isVararg, body: 0,
                             upvalues: @[], line: line, lastLine: 0,
                             firstByte: 0, endByte: 0, paramLine: 0, methodBody: false, outerConstants: @[])
  p.scopes.add Scope(fn: result, active: @[], visible: @[], pending: @[], blocks: @[])
  openBlock p

proc functionBody(p: var Parser; isMethod: bool; line: int): int32 {.raises.} =
  let f = newFunction(p, line, false)
  p.t.functions[f].firstByte = p.x.pos
  p.t.functions[f].paramLine = p.x.line
  p.t.functions[f].methodBody = isMethod
  expectChar(p, '(')
  if isMethod:
    let self = newVariable(p, wordOf(p.x, "self"))
    activate(p, self)
    p.t.functions[f].numParams = 1
  parameters(p, f)
  expectChar(p, ')')
  let body = statements(p)
  p.t.functions[f].body = body
  p.t.functions[f].lastLine = p.x.line
  p.t.functions[f].endByte = p.x.pos
  expectEnd(p, tkFunction, line)
  closeBlock p
  shrink(p.scopes, p.scopes.len - 1)
  result = node(p, nFunction, p.x.lastLine, int32(f))

proc expressionList(p: var Parser; count: var int): int32 {.raises.} =
  var list = List(first: 0, last: 0)
  count = 0
  while true:
    let e = expression(p)
    append(p, list, e)
    inc count
    if not acceptChar(p, ','): break
    settle(p, e)
  result = list.first

proc constructor(p: var Parser): int32 {.raises.} =
  let line = p.x.line
  let begin = p.x.lastLine
  var list = List(first: 0, last: 0)
  var items = 0'i32
  var item = 0'i32              # without a key, not fetched yet
  var pairs = 0'i32
  expectChar(p, '{')
  while not isChar(p.x, '}'):
    var key = 0'i32
    if p.x.tok.kind == tkName:
      if isNextChar(p.x, '='):
        key = wordLiteral(p, p.x.tok.word)
        next p.x
    elif acceptChar(p, '['):
      key = expression(p)
      expectChar(p, ']')
    if key != 0:
      expectChar(p, '=')
      let val = expression(p)
      append(p, list, node(p, nPair, p.x.lastLine, key, val))
      inc pairs
    else:
      item = expression(p)
      append(p, list, node(p, nItem, p.x.lastLine, item))
      inc items
    if not acceptChar(p, ',') and not acceptChar(p, ';'): break
    if item != 0: settle(p, item)
    item = 0
  if item != 0 and kindOf(p, item) in {nCall, nMethod, nVararg}: dec items      # nobody knows how many
  expectClosing(p, '}', '{', line)
  if item != 0: settle(p, item)
  result = node(p, nTable, begin, list.first, items, pairs)
  settle(p, result)

proc arguments(p: var Parser): int32 {.raises.} =
  let line = p.x.line
  if p.x.tok.kind == tkString:
    result = stringLiteral(p)
    next p.x
  elif isChar(p.x, '{'): result = constructor(p)
  elif acceptChar(p, '('):
    result = 0
    var count = 0
    if not isChar(p.x, ')'): result = expressionList(p, count)
    expectClosing(p, ')', '(', line)
    if result != 0: settle(p, lastOf(p, result))
  else: failHere(p.x, "function arguments expected")

proc primary(p: var Parser): int32 {.raises.} =
  let line = p.x.line
  if p.x.tok.kind == tkName:
    let id = name(p)
    result = variable(p, id, line)
  elif acceptChar(p, '('):
    result = expression(p)
    expectClosing(p, ')', '(', line)
    settle(p, result)
    if kindOf(p, result) in {nCall, nMethod, nVararg, nLocal, nUpval, nIndex}: result = node(p, nParen, line, result)
  else: failHere(p.x, "unexpected symbol")

proc fieldName(p: var Parser): int32 {.raises.} =
  ## Behind the dot or colon.
  next p.x
  checkToken(p, tkName)
  result = wordLiteral(p, p.x.tok.word)
  next p.x

proc startsArguments(p: Parser): bool =
  p.x.tok.kind == tkString or isChar(p.x, '(') or isChar(p.x, '{')

proc suffixed(p: var Parser): int32 {.raises.} =
  result = primary(p)
  while true:
    settle(p, result)
    if isChar(p.x, '.'):
      let key = fieldName(p)
      result = node(p, nIndex, p.x.lastLine, result, key)
    elif acceptChar(p, '['):
      let key = expression(p)
      expectChar(p, ']')
      result = node(p, nIndex, p.x.lastLine, result, key)
    elif isChar(p.x, ':'):
      let key = fieldName(p)
      let nameLine = p.x.lastLine
      let line = p.x.line
      let args = arguments(p)
      result = node(p, nMethod, line, result, args, p.t.nodes[int(key)].a)
      p.t.nodes[int(result)].d = int32(nameLine)
    elif startsArguments(p):
      let line = p.x.line
      let args = arguments(p)
      result = node(p, nCall, line, result, args)
    else: break

proc simple(p: var Parser): int32 {.raises.} =
  case p.x.tok.kind
  of tkNumber:
    let num = p.x.tok.val
    result = literal(p, nNumber, num)
  of tkString: result = stringLiteral(p)
  of tkNil: result = node(p, nNil, p.x.line)
  of tkTrue: result = node(p, nTrue, p.x.line)
  of tkFalse: result = node(p, nFalse, p.x.line)
  of tkDots:
    if not p.t.functions[p.scopes[p.scopes.len - 1].fn].isVararg:
      failHere(p.x, "cannot use '...' outside a vararg function")
    result = node(p, nVararg, p.x.lastLine)
  of tkFunction:
    next p.x
    let line = p.x.line
    return functionBody(p, false, line)
  else:
    if isChar(p.x, '{'): return constructor(p)
    return suffixed(p)
  next p.x

# ---- operators ----

proc unaryOperator(p: Parser; op: var Operator): bool =
  result = true
  if p.x.tok.kind == tkNot: op = oNot
  elif isChar(p.x, '-'): op = oNeg
  elif isChar(p.x, '~'): op = oBnot
  elif isChar(p.x, '#'): op = oLen
  else: result = false

proc binaryOperator(p: Parser; kind: var NodeKind; op: var Operator; left, right: var int): bool =
  ## Sets the priorities to the left and to the right.
  kind = nBinary
  result = true
  template found(o: Operator; l, r: int) =
    op = o
    left = l
    right = r
  case p.x.tok.kind
  of tkAnd:
    kind = nAnd
    found(oAdd, 2, 2)
  of tkOr:
    kind = nOr
    found(oAdd, 1, 1)
  of tkEq: found(oEq, 3, 3)
  of tkNe: found(oNe, 3, 3)
  of tkLe: found(oLe, 3, 3)
  of tkGe: found(oGe, 3, 3)
  of tkShl: found(oShl, 7, 7)
  of tkShr: found(oShr, 7, 7)
  of tkIdiv: found(oIdiv, 11, 11)
  of tkConcat: found(oConcat, 9, 8)
  of tkChar:
    case p.x.tok.c
    of '+': found(oAdd, 10, 10)
    of '-': found(oSub, 10, 10)
    of '*': found(oMul, 11, 11)
    of '/': found(oDiv, 11, 11)
    of '%': found(oMod, 11, 11)
    of '^': found(oPow, 14, 13)
    of '&': found(oBand, 6, 6)
    of '|': found(oBor, 4, 4)
    of '~': found(oBxor, 5, 5)
    of '<': found(oLt, 3, 3)
    of '>': found(oGt, 3, 3)
    else: result = false
  else: result = false

proc bitOperation(op: Operator; a, b: int64): int64 =
  case op
  of oBand: a and b
  of oBor: a or b
  of oBxor: a xor b
  of oShl: shiftLeft(a, b)
  of oShr: (if b == low(int64): 0'i64 else: shiftLeft(a, 0'i64 - b))
  else: 0

proc integerOperation(op: Operator; a, b: int64): int64 =
  case op
  of oAdd: a + b
  of oSub: a - b
  of oMul: a * b
  of oMod: floorMod(a, b)
  else: floorDiv(a, b)

proc floatOperation(op: Operator; a, b: float): float =
  case op
  of oAdd: a + b
  of oSub: a - b
  of oMul: a * b
  of oMod: floorMod(a, b)
  of oPow: power(a, b)
  of oDiv: a / b
  else: floor(a / b)

proc compute*(op: Operator; a, b: Value; r: var Value): bool =
  ## Both are numbers. False if the operation could fail or its result is no good constant.
  case op
  of oBand, oBor, oBxor, oShl, oShr:
    var x = 0'i64
    var y = 0'i64
    if not (toInt(a, x) and toInt(b, y)): return false
    r = vInt(bitOperation(op, x, y))
    return true
  of oAdd, oSub, oMul, oMod, oIdiv:
    if a.kind == kInt and b.kind == kInt:
      if b.i == 0 and op in {oMod, oIdiv}: return false
      r = vInt(integerOperation(op, a.i, b.i))
      return true
  of oPow, oDiv: discard
  else: return false
  var x = 0.0
  var y = 0.0
  if not (toFloat(a, x) and toFloat(b, y)): return false
  if y == 0.0 and op in {oDiv, oMod, oIdiv}: return false
  let f = floatOperation(op, x, y)
  if f != f or f == 0.0: return false      # the constant table does not tell 0.0 from -0.0
  r = vFloat(f)
  result = true

proc numberAt(p: Parser; n: int32; v: var Value): bool =
  result = kindOf(p, n) == nNumber
  if result: v = p.t.literals[int(p.t.nodes[int(n)].a)]

proc foldBinary(p: var Parser; op: Operator; a, b: int32): int32 =
  ## The node of the result, 0 if it is not constant.
  var x = vNil()
  var y = vNil()
  var r = vNil()
  if numberAt(p, a, x) and numberAt(p, b, y) and compute(op, x, y, r): literal(p, nNumber, r) else: 0'i32

proc foldLogic(p: var Parser; kind: NodeKind; a, b: int32): int32 =
  ## The second operand if the first one is a constant that never decides, else 0.
  if not isConstant(p, a) or (kindOf(p, a) in {nNil, nFalse}) != (kind == nOr): return 0
  result = if kindOf(p, b) in {nCall, nMethod, nVararg}: node(p, nParen, p.x.line, b) else: b   # it gives one value only

proc foldUnary(p: var Parser; op: Operator; a: int32): int32 =
  var x = vNil()
  result = 0
  if op == oNot:
    case kindOf(p,a)
    of nNil, nFalse: return node(p,nTrue,p.x.lastLine)
    of nTrue, nString, nNumber: return node(p,nFalse,p.x.lastLine)
    else: return
  if not numberAt(p, a, x): return
  if op == oNeg:
    if x.kind == kInt: result = literal(p, nNumber, vInt(0'i64 - x.i))
    elif x.f != 0.0 and x.f == x.f: result = literal(p, nNumber, vFloat(-x.f))
  elif op == oBnot:
    var i = 0'i64
    if toInt(x, i): result = literal(p, nNumber, vInt(not i))

proc subexpression(p: var Parser; limit: int): int32 {.raises.} =
  enter p
  var op = oAdd
  if unaryOperator(p, op):
    let line = p.x.line
    next p.x
    let a = subexpression(p, UnaryPriority)
    settle(p, a)
    result = foldUnary(p, op, a)
    if result == 0: result = operation(p, nUnary, op, (if op == oNot: p.x.lastLine else: line), a, 0)
  else: result = simple(p)
  var kind = nBinary
  var left = 0
  var right = 0
  while binaryOperator(p, kind, op, left, right) and left > limit:
    let line = p.x.line
    let thisKind = kind
    let thisOp = op
    next p.x
    settle(p, result)
    let b = subexpression(p, right)
    settle(p, b)
    let folded = if thisKind == nBinary: foldBinary(p, thisOp, result, b) else: foldLogic(p, thisKind, result, b)
    if folded != 0: result = folded
    else:
      let isComparison = thisKind == nBinary and thisOp >= oEq
      result = operation(p, thisKind, thisOp, (if isComparison: p.x.lastLine else: line), result, b)
  leave p

proc expression(p: var Parser): int32 {.raises.} =
  result = subexpression(p, 0)
  settle(p, result)

# ---- statements ----

proc block0(p: var Parser): int32 {.raises.} =
  openBlock p
  result = statements(p)
  closeBlock p

proc ifStatement(p: var Parser; line: int): int32 {.raises.} =
  var list = List(first: 0, last: 0)      # linked by `c`
  while true:
    next p.x                              # if or elseif
    let cond = expression(p)
    expect(p, tkThen)
    settle(p, cond)
    let body = block0(p)
    let part = node(p, nIf, line, cond, body)
    p.t.nodes[int(part)].last = int32(p.x.lastLine)
    if list.first == 0: list.first = part
    else: p.t.nodes[int(list.last)].c = part
    list.last = part
    if p.x.tok.kind != tkElseif: break
  if accept(p, tkElse):
    let body = block0(p)
    let rest = node(p, nDo, line, body)
    p.t.nodes[int(rest)].last = int32(p.x.lastLine)
    p.t.nodes[int(list.last)].c = rest
  expectEnd(p, tkIf, line)
  result = list.first

proc whileStatement(p: var Parser; line: int): int32 {.raises.} =
  next p.x
  let cond = expression(p)
  let label = openLoop(p)
  expect(p, tkDo)
  let body = block0(p)
  let last = p.x.lastLine
  expectEnd(p, tkWhile, line)
  closeLoop(p, label)
  result = node(p, nWhile, line, cond, body, label)
  p.t.nodes[int(result)].last = int32(last)

proc repeatStatement(p: var Parser; line: int): int32 {.raises.} =
  let label = openLoop(p)
  openBlock p
  next p.x
  let body = statements(p)
  expectEnd(p, tkRepeat, line, tkUntil)
  let cond = expression(p)                # sees the variables of the block
  closeBlock p
  closeLoop(p, label)
  result = node(p, nRepeat, line, body, cond, label)

proc controlVariables(p: var Parser; n: int): int32 =
  result = newVariable(p, NoWord, "(for state)")
  for i in 1 ..< n: discard newVariable(p, NoWord, "(for state)")

proc loopBody(p: var Parser; first: int32; control, vars: int; doLine: var int): int32 {.raises.} =
  expect(p, tkDo)
  doLine = p.x.lastLine
  openBlock p
  for i in 0 ..< vars: activate(p, first + int32(control + i))
  result = block0(p)
  closeBlock p

proc numericFor(p: var Parser; line: int; id: int32): int32 {.raises.} =
  checkVariables(p, 4)
  let first = controlVariables(p, 3)
  discard newVariable(p, id)
  next p.x                                # =
  var list = List(first: 0, last: 0)
  let start = expression(p)
  append(p, list, start)
  expectChar(p, ',')
  let limit = expression(p)
  append(p, list, limit)
  if acceptChar(p, ','):
    let step = expression(p)
    append(p, list, step)
  for i in 0'i32 ..< 3'i32: activate(p, first + i)
  var doLine = 0
  let body = loopBody(p, first, 3, 1, doLine)
  result = node(p, nForNum, line, first, list.first, body)
  p.t.nodes[int(result)].at = int32(doLine)
  p.t.nodes[int(result)].last = int32(p.x.lastLine)

proc genericFor(p: var Parser; line: int; id: int32): int32 {.raises.} =
  checkVariables(p, 5)
  let first = controlVariables(p, 4)
  p.t.variables[int(first) + 3].attrib = atClose
  discard newVariable(p, id)
  var vars = 1
  while acceptChar(p, ','):
    let another = name(p)
    checkVariables(p, 5 + vars)
    discard newVariable(p, another)
    inc vars
  expect(p, tkIn)
  let exprLine = p.x.line
  var count = 0
  let list = expressionList(p, count)
  for i in 0'i32 ..< 4'i32: activate(p, first + i)
  var doLine = 0
  let body = loopBody(p, first, 4, vars, doLine)
  result = node(p, nForIn, exprLine, first, list, body)
  p.t.nodes[int(result)].e = int32(vars)
  p.t.nodes[int(result)].at = int32(doLine)
  p.t.nodes[int(result)].last = int32(p.x.lastLine)

proc forStatement(p: var Parser; line: int): int32 {.raises.} =
  let label = openLoop(p)
  next p.x
  let id = name(p)
  if isChar(p.x, '='): result = numericFor(p, line, id)
  elif isChar(p.x, ',') or p.x.tok.kind == tkIn: result = genericFor(p, line, id)
  else: failHere(p.x, "'=' or 'in' expected")
  expectEnd(p, tkFor, line)
  closeLoop(p, label)
  p.t.nodes[int(result)].d = label

proc functionStatement(p: var Parser; line: int): int32 {.raises.} =
  next p.x
  let id = name(p)
  var target = variable(p, id, line)
  var isMethod = false
  while isChar(p.x, '.'):
    let key = fieldName(p)
    target = node(p, nIndex, p.x.lastLine, target, key)
  if isChar(p.x, ':'):
    let key = fieldName(p)
    target = node(p, nIndex, p.x.lastLine, target, key)
    isMethod = true
  let f = functionBody(p, isMethod, line)
  if kindOf(p, target) == nLocal: p.t.nodes[int(f)].line = int32(line)
  checkWritable(p, target, id)
  result = node(p, nAssign, line, target, f)

proc localFunction(p: var Parser; line: int): int32 {.raises.} =
  let id = name(p)
  let v = declare(p, id, 0)
  activate(p, v)
  let f = functionBody(p, false, p.x.line)
  result = node(p, nLocalFunction, line, v, f)

proc attribute(p: var Parser): Attrib {.raises.} =
  result = atNone
  if acceptChar(p, '<'):
    let id = name(p)
    expectChar(p, '>')
    let text = textOf(p.x, id)
    if text == "const": result = atConst
    elif text == "close": result = atClose
    else: fail(p.x, "unknown attribute '" & text & "'")

proc localStatement(p: var Parser): int32 {.raises.} =
  var first = 0'i32
  var vars = 0
  var closes = false
  while true:
    let id = name(p)
    let v = declare(p, id, vars)
    if vars == 0: first = v
    let attrib = attribute(p)
    if attrib == atClose:
      if closes: fail(p.x, "multiple to-be-closed variables in local list")
      closes = true
    p.t.variables[int(v)].attrib = attrib
    inc vars
    if not acceptChar(p, ','): break
  var list = 0'i32
  var count = 0
  if acceptChar(p, '='): list = expressionList(p, count)
  let last = int(first) + vars - 1
  if count == vars and p.t.variables[last].attrib == atConst:
    let e = lastOf(p, list)
    if isConstant(p, e):
      p.t.variables[last].attrib = atConstant
      p.t.variables[last].constant = e
  for i in 0'i32 ..< int32(vars): activate(p, first + i)
  result = node(p, nLocalStat, p.x.lastLine, first, list, int32(vars))

proc isTarget(p: Parser; n: int32; wasName: bool): bool =
  # the name of a constant is a target too, `checkWritable` refuses it with a better message
  kindOf(p, n) in {nLocal, nUpval, nIndex} or (wasName and isConstant(p, n))

proc expressionStatement(p: var Parser): int32 {.raises.} =
  var id = p.x.tok.word
  var isName = p.x.tok.kind == tkName
  let first = suffixed(p)
  if isChar(p.x, '=') or isChar(p.x, ','):
    var list = List(first: 0, last: 0)
    var target = first
    var depth = 0
    while true:
      if not isTarget(p, target, isName): failHere(p.x, "syntax error")
      checkWritable(p, target, id)
      append(p, list, target)
      if not acceptChar(p, ','): break
      id = p.x.tok.word
      isName = p.x.tok.kind == tkName
      target = suffixed(p)
      enter p
      inc depth
    expectChar(p, '=')
    var count = 0
    let values = expressionList(p, count)
    p.level = p.level - depth
    result = node(p, nAssign, p.x.lastLine, list.first, values)
  else:
    if kindOf(p, first) notin {nCall, nMethod}: failHere(p.x, "syntax error")
    result = node(p, nCallStat, p.x.lastLine, first)

proc returnStatement(p: var Parser): int32 {.raises.} =
  next p.x
  var list = 0'i32
  var count = 0
  if not blockEnds(p, true) and not isChar(p.x, ';'): list = expressionList(p, count)
  result = node(p, nReturn, p.x.lastLine, list)
  discard acceptChar(p, ';')

proc labelStatement(p: var Parser; line: int): int32 {.raises.} =
  next p.x
  let id = name(p)
  expect(p, tkDbColon)
  # Labels and semicolons behind it do nothing. If the block ends then, its variables are already out of scope.
  var list = List(first: 0, last: 0)
  while isChar(p.x, ';') or p.x.tok.kind == tkDbColon:
    let s = statement(p)
    if s != 0: append(p, list, s)
  let old = findLabel(p, id)
  if old >= 0:
    fail(p.x, "label '" & textOf(p.x, id) & "' already defined on line " & $p.t.labels[int(old)].line)
  let label = newLabel(p, id, line)
  let top = p.scopes.len - 1
  let current = p.scopes[top].blocks[p.scopes[top].blocks.len - 1].active
  p.t.labels[int(label)].active = if blockEnds(p, false): current else: p.scopes[top].active.len
  p.scopes[top].visible.add label
  solve(p, label)
  # all of them stand at the same place, so the following labels can go into a block of this one
  result = node(p, nLabel, line, label, list.first)

proc statement(p: var Parser): int32 {.raises.} =
  ## 0 for an empty statement.
  let line = p.x.line
  enter p
  result = 0
  case p.x.tok.kind
  of tkIf: result = ifStatement(p, line)
  of tkWhile: result = whileStatement(p, line)
  of tkDo:
    next p.x
    let body = block0(p)
    let last = p.x.lastLine
    expectEnd(p, tkDo, line)
    result = node(p, nDo, line, body)
    p.t.nodes[int(result)].last = int32(last)
  of tkFor: result = forStatement(p, line)
  of tkRepeat: result = repeatStatement(p, line)
  of tkFunction: result = functionStatement(p, line)
  of tkLocal:
    next p.x
    result = if accept(p, tkFunction): localFunction(p, line) else: localStatement(p)
  of tkDbColon: result = labelStatement(p, line)
  of tkReturn: result = returnStatement(p)
  of tkBreak:
    next p.x
    result = jump(p, BreakWord, line)
  of tkGoto:
    next p.x
    let nameLine = p.x.line
    let id = name(p)
    result = jump(p, id, nameLine)
    p.t.nodes[int(result)].line = int32(p.x.lastLine)
  else:
    if isChar(p.x, ';'): next p.x
    else: result = expressionStatement(p)
  leave p

proc parseChunk(p: var Parser) {.raises.} =
  discard newFunction(p, 0, true)
  p.env = wordOf(p.x, "_ENV")
  p.t.functions[0].upvalues.add Upvalue(name: "_ENV", word: p.env, fromLocal: true, source: 0, attrib: atNone)
  next p.x
  let body = statements(p)
  checkToken(p, tkEos)
  p.t.functions[0].lastLine = p.x.lastLine
  p.t.functions[0].body = body
  closeBlock p

proc parse*(src: sink string; source: string; error: var string; forFunctions = true): Tree {.raises.} =
  ## Function 0 is the chunk itself. `error` gets the message before SyntaxError is raised. Without `forFunctions` the
  ## functions do not know which constants from outside they use.
  var p = Parser(x: initLexer(src, chunkId(source)),
    t: Tree(nodes: initNodeList(), literals: @[], variables: @[], functions: @[], labels: @[], source: source),
    scopes: @[], level: 0, nextCheck: 0, env: NoWord, forFunctions: forFunctions)
  discard node(p, nNone, 0)
  try: parseChunk p
  except:
    error = p.x.error
    raise SyntaxError
  result = move p.t
