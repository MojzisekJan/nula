# The syntax tree.
#
# The original generates code while it parses. Here the whole chunk is read first: the code generator has to know
# if a closure captures a variable when it is declared.
#
# The nodes are in one list and refer to each other by index, 0 stands for none. So neither a long chain of operators nor
# a long block needs nested destructor calls. `next` links the statements of a block and the items of a list.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std/syncio
import value, files, bytes

type
  NodeKind* = enum
    nNone,
    nNil, nTrue, nFalse, nNumber, nString,  ## a: literal
    nVararg,
    nFunction,      ## a: function
    nLocal,         ## a: variable of the current function
    nUpval,         ## a: upvalue of the current function
    nIndex,         ## a[b]
    nCall,          ## a: function, b: first argument
    nMethod,        ## a:c(b ...), c: literal
    nBinary,        ## a op b
    nAnd, nOr,      ## a, b
    nUnary,         ## op a
    nParen,         ## a, a variable or something with several results
    nTable,         ## a: first field, b: number of items, c: number of pairs
    nItem,          ## a
    nPair,          ## [a] = b
    nLocalStat,     ## a: first variable, c: number of variables, b: first expression
    nLocalFunction, ## a: variable, b: nFunction
    nAssign,        ## a: first target, b: first expression
    nCallStat,      ## a: call
    nDo,            ## a: block
    nWhile,         ## a: condition, b: block, c: label for break
    nRepeat,        ## a: block, b: condition, c: label for break
    nIf,            ## a: condition, b: block, c: nIf or nDo for the rest
    nForNum,        ## a: first control variable, b: start, limit and step, c: block, d: label for break
    nForIn,         ## a: first control variable, b: first expression, c: block, d: label, e: number of variables
    nReturn,        ## a: first expression
    nGoto,          ## a: label, also for break
    nLabel          ## a: label

  Operator* = enum
    oAdd, oSub, oMul, oMod, oPow, oDiv, oIdiv, oBand, oBor, oBxor, oShl, oShr, oConcat,
    oEq, oLt, oLe, oNe, oGt, oGe,
    oNeg, oBnot, oNot, oLen

  SynNode* = object
    kind*: NodeKind
    op*: Operator
    line*, next*, a*, b*, c*, d*, e*: int32
    at*: int32          ## the line where the original fetches the value of an expression
    last*: int32        ## the line of the last token in the block of a statement

  Attrib* = enum
    atNone, atConst, atClose,
    atConstant      ## the value is known, there is no register

  Variable* = object
    name*: string
    word*: int32        ## the name as a word of the lexer, -1 for a variable without a name
    hidden*: int32      ## the variable with the same name that is visible again when this one goes, or -1
    level*: int32       ## how many functions enclose the one that it belongs to
    attrib*: Attrib
    captured*: bool     ## a closure uses it, so it lives in a cell
    constant*: int32    ## node of the value for atConstant
    reg*: int           ## set by the code generator

  Upvalue* = object
    name*: string
    word*: int32
    fromLocal*: bool
    source*: int32      ## a variable, or an upvalue of the enclosing function
    attrib*: Attrib

  Label* = object
    word*: int32        ## the name
    line*: int
    active*: int        ## number of active variables where it stands
    pc*: int            ## set by the code generator, -1 before

  Function* = object
    parent*: int
    firstParam*, numParams*: int
    isVararg*: bool
    body*: int32
    upvalues*: seq[Upvalue]
    # The native compiler uses the parameter list and body to save a
    # function independently of its enclosing chunk.
    firstByte*, endByte*, paramLine*: int
    methodBody*: bool
    outerConstants*: seq[int32]
    line*, lastLine*: int

  NodeList* = object
    ## Only grows. The memory comes from the C library, which can give a large block more room without a copy and returns
    ## it to the system at the end. A `seq` would leave all its smaller blocks behind.
    data: ptr UncheckedArray[SynNode]
    len, cap: int

  Tree* = object
    nodes*: NodeList
    literals*: seq[Value]
    variables*: seq[Variable]
    functions*: seq[Function]
    labels*: seq[Label]
    source*: string

proc `=wasMoved`*(l: var NodeList) {.inline, nodestroy.} =
  l.data = nil
  l.len = 0
  l.cap = 0

proc `=destroy`*(l: NodeList) {.nodestroy.} =
  if l.data != nil: cFree(l.data)

proc `=copy`*(d: var NodeList; s: NodeList) {.error.}
proc `=dup`*(s: NodeList): NodeList {.error.}

proc initNodeList*(): NodeList = NodeList(data: nil, len: 0, cap: 0)

proc len*(l: NodeList): int {.inline.} = l.len

proc `[]`*(l: NodeList; i: int): var SynNode {.inline.} = l.data[i]

proc reserve*(l: var NodeList; cap: int): bool =
  ## Room for `cap` nodes. False if there is no memory, then the list is as before.
  if cap <= l.cap: return true
  let data = cRealloc(l.data, csize_t(cap * sizeof(SynNode)))
  result = data != nil
  if result:
    l.data = cast[ptr UncheckedArray[SynNode]](data)
    l.cap = cap

proc add*(l: var NodeList; n: SynNode) =
  if l.len == l.cap and not reserve(l, max(64, l.cap + l.cap div 2)):
    complain("not enough memory\n")
    quit 1
  l.data[l.len] = n
  inc l.len

const MaxVariables* = 200
const TooDeep* = "C stack overflow"        ## the only error of a source text that has no position
