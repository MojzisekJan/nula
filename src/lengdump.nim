# A native dump contains Lua syntax, never a function pointer, machine
# code or a serialized heap. Only the selected body is exported. Its
# lexical context is reconstructed without reading any mutable captures.
from numbers import formatFloat

proc constantSource(t: Tree; id: int32): string =
  let n = node(t,id)
  case n.kind
  of nTrue: result = "true"
  of nFalse: result = "false"
  of nNumber:
    let v = t.literals[int(n.a)]
    if v.kind == kInt:
      if v.i == low(int64): result = "0x8000000000000000"
      else: result = $v.i
    else:
      result = formatFloat(v.f,cstring"%a")
      if result == "inf": result = "1e999"
      elif result == "-inf": result = "-1e999"
  of nString: result = escape(t.literals[int(n.a)].s.s,true)
  else: result = "nil"

proc savedFunction(t: Tree; index: int; entry: var int): string =
  ## The declarations that stand before the function in a dump.
  let f = t.functions[index]
  result = ""
  # Lua has a 200-local limit but a closure may have 255 upvalues.
  # The wrapper is parsed only, never executed. Use an extra scope
  # for large capture sets.
  entry = 1
  var locals = 0
  for i in 0 ..< f.outerConstants.len:
    if locals == MaxVariables:
      result.add "return function() "
      inc entry
      locals = 0
    inc locals
    let v = t.variables[int(f.outerConstants[i])]
    result.add "local " & v.name & " <const> = " & constantSource(t,v.constant) & ";"
  for i in 0 ..< f.upvalues.len:
    let name = f.upvalues[i].name
    if name != "_ENV":
      if locals == MaxVariables:
        result.add "return function() "
        inc entry
        locals = 0
      inc locals
      result.add "local " & name & ";"
  result.add "return function"
  for i in f.line ..< f.paramLine: result.add '\n'
  result.add '('
  if f.methodBody:
    result.add "self"
    if f.numParams > 1 or f.isVararg: result.add ','
  # dumpFunction adds the text of the function and an "end" for each wrapper.
