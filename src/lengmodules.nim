# Discovery uses the parsed AST, so comments and string contents cannot
# introduce dependencies. No code from the input runs during compilation.
from std/os import splitFile, fileExists
from chunks import withoutFirstComment

type
  UnitKind = enum unitMain, unitModule, unitText, unitFile
  SourceUnit = object
    kind: UnitKind
    key, path, source: string

proc modulePath(key: string; dotted: bool): string =
  result = ""
  if key.len == 0 or key.len > 255: return ""
  for c in key:
    if c == '.' and dotted:
      if result.len == 0 or result[result.len-1] == '/': return ""
      result.add '/'
    elif c in {'a'..'z','A'..'Z','0'..'9','-','_'}: result.add c
    elif not dotted and c in {'.','/'}:
      if (c == '/' and result.len == 0) or (c == '.' and result.len > 0 and result[result.len-1] == '.'): return ""
      result.add c
    else: return ""
  if result.len > 0 and result[result.len-1] == '/': return ""

# Literal strings and arrays give a finite set of possible load inputs.
# We never run a reader at compile time. Its actual output must still
# match one of the compiled chunks byte for byte.
proc addText(units: var seq[SourceUnit]; key: string) =
  if key.len > 0 and key[0] == '\27': return
  for i in 0 ..< units.len:
    if units[i].kind == unitText and units[i].key == key: return
  units.add SourceUnit(kind: unitText, key: key, path: key, source: key)

proc initializers(t: Tree): seq[int32] =
  ## The expression that gives each variable its first value, or 0.
  result = newSeq[int32](t.variables.len)
  for i in 1 ..< t.nodes.len:
    let n = t.nodes[i]
    if n.kind == nLocalStat: result[int(n.a)] = n.b

proc literalText(t: Tree; id: int32; dest: var string; depth: int): bool =
  if depth > 64: return false
  let n = node(t,id)
  case n.kind
  of nString:
    dest.add t.literals[int(n.a)].s.s
    result = true
  of nBinary:
    result = n.op == oConcat and literalText(t,n.a,dest,depth+1) and literalText(t,n.b,dest,depth+1)
  of nParen: result = literalText(t,n.a,dest,depth+1)
  else: result = false

proc literalList(t: Tree; id: int32; units: var seq[SourceUnit]; join: bool) =
  let list = node(t,id)
  if list.kind != nTable or list.c != 0: return
  var field = list.a
  var key = ""
  while field != 0:
    let item = node(t,field)
    if not literalText(t,item.a,key,0): return
    if not join:
      addText(units,key)
      key = ""
    field = item.next
  if join: addText(units,key)

# Precompile a bounded set of possible load arguments. These are candidates
# only: at run time load still compares the complete, actual source bytes.
const MaxTemplate = 128 * 1024

proc named(t: Tree; id: int32; name: string): bool =
  let n = node(t,id)
  result = (n.kind == nIndex and literalKey(t,n.b,name)) or
           (n.kind == nLocal and t.variables[int(n.a)].name == name)

proc stringOp(t: Tree; n: SynNode; name: string; source, arg: var int32): bool =
  if n.kind == nMethod and t.literals[int(n.c)].s.s == name:
    source = n.a
    arg = n.b
  elif n.kind == nCall and named(t,n.a,name):
    source = n.b
    arg = node(t,n.b).next
  else: return false
  result = arg != 0

# Only literal repetition and concatenation. No evaluation of Lua functions.
proc repeatedText(t: Tree; id: int32; text: var string; depth: int): bool =
  if depth > 64: return false
  let n = node(t,id)
  case n.kind
  of nString:
    let s = t.literals[int(n.a)].s.s
    if s.len > MaxTemplate - text.len: return false
    text.add s
    result = true
  of nBinary:
    result = n.op == oConcat and repeatedText(t,n.a,text,depth+1) and repeatedText(t,n.b,text,depth+1)
  of nParen: result = repeatedText(t,n.a,text,depth+1)
  of nCall, nMethod:
    var source, arg: int32 = 0
    if not stringOp(t,n,"rep",source,arg): return false
    let count = node(t,arg)
    if count.kind != nNumber or count.next != 0: return false
    let v = t.literals[int(count.a)]
    if v.kind != kInt or v.i < 0 or v.i > MaxTemplate: return false
    var piece = ""
    if not literalText(t,source,piece,0): return false
    if piece.len > 0:
      if v.i > int64((MaxTemplate - text.len) div piece.len): return false
      for i in 0 ..< int(v.i): text.add piece
    result = true
  else: result = false

proc addCandidate(units: var seq[SourceUnit]; source: string) =
  var left = 2 * MaxTemplate
  var count = 128
  for i in 0 ..< units.len:
    if units[i].kind == unitText:
      left -= units[i].key.len
      dec count
  if count > 0 and source.len <= left: addText(units,source)

proc replaceLiteral(units: var seq[SourceUnit]; text, marker, value: string) =
  if value.len > MaxTemplate: return
  # A percent escape in a replacement would need Lua pattern semantics.
  for c in value:
    if c == '%': return
  var expanded = ""
  var i = 0
  while i < text.len:
    var j = 0
    while j < marker.len and i+j < text.len and text[i+j] == marker[j]: inc j
    if j == marker.len:
      if value.len > MaxTemplate - expanded.len: return
      expanded.add value
      i += j
    else:
      if expanded.len == MaxTemplate: return
      expanded.add text[i]
      inc i
  addCandidate(units,expanded)

proc templateText(t: Tree; initial: seq[int32]; id: int32; units: var seq[SourceUnit]) =
  var text = ""
  if repeatedText(t,id,text,0):
    addCandidate(units,text)
    return
  var source, arg: int32 = 0
  if not stringOp(t,node(t,id),"gsub",source,arg): return
  text = ""
  var marker = ""
  if not literalText(t,source,text,0) or text.len > MaxTemplate: return
  if not literalText(t,arg,marker,0) or marker.len == 0 or marker.len > 64: return
  for c in marker:
    if c in {'^','$','(',')','%','.','[',']','*','+','-','?'}: return
  let replacement = node(t,node(t,arg).next)
  if replacement.next != 0: return
  if replacement.kind == nString:
    replaceLiteral(units,text,marker,t.literals[int(replacement.a)].s.s)
    return
  if replacement.kind != nLocal: return
  for i in 1 ..< t.nodes.len:
    let loop = t.nodes[i]
    if loop.kind != nForIn or loop.e < 2 or replacement.a != loop.a+5: continue
    let iter = node(t,loop.b)
    if iter.kind != nCall or not (named(t,iter.a,"pairs") or named(t,iter.a,"ipairs")): return
    var list = node(t,iter.b)
    if list.kind == nLocal: list = node(t,initial[int(list.a)])
    if list.kind != nTable or list.b+list.c > 128: return
    var field = list.a
    while field != 0:
      let item = node(t,field)
      let value = node(t,if item.kind == nPair: item.b else: item.a)
      if value.kind == nString: replaceLiteral(units,text,marker,t.literals[int(value.a)].s.s)
      field = item.next
    return

# A local alias (even one captured by a child function) can hide the
# global load. Its name is only a hint to consider literal templates.
proc capturesLoad(t: Tree): bool =
  for f in t.functions:
    for u in f.upvalues:
      if u.name == "load": return true
  result = false

proc possibleLoad(t: Tree; fn: SynNode): bool =
  if fn.kind == nLocal: return t.variables[int(fn.a)].name == "load"
  if fn.kind == nUpval:
    for i in 0 ..< t.functions.len:
      let f = t.functions[i]
      if fn.line >= int32(f.line) and fn.line <= int32(f.lastLine) and
         int(fn.a) < f.upvalues.len and f.upvalues[int(fn.a)].name == "load": return true
  result = false

proc discoverText(t: Tree; initial: seq[int32]; arg: int32; units: var seq[SourceUnit]) =
  var key = ""
  let value = node(t,arg)
  if literalText(t,arg,key,0): addText(units,key)
  elif value.kind in {nBinary,nCall,nMethod,nParen}: templateText(t,initial,arg,units)
  elif value.kind == nLocal:
    var text = ""
    if literalText(t,initial[int(value.a)],text,0): addText(units,text)
    for i in 1 ..< t.nodes.len:
      let loop = t.nodes[i]
      if loop.kind == nForIn and value.a == loop.a+5:
        let iter = node(t,loop.b)
        if iter.kind == nCall and node(t,iter.a).kind == nIndex and literalKey(t,node(t,iter.a).b,"ipairs"):
          let list = node(t,iter.b)
          if list.kind == nLocal: literalList(t,initial[int(list.a)],units,false)
          else: literalList(t,iter.b,units,false)
  elif value.kind == nFunction:
    let f = t.functions[int(value.a)]
    for j in 0 ..< f.upvalues.len:
      let up = f.upvalues[j]
      if up.fromLocal: literalList(t,initial[int(up.source)],units,true)
    var parts = ""
    for i in 1 ..< t.nodes.len:
      let part = t.nodes[i]
      if part.kind == nReturn and part.line >= int32(f.line) and part.line <= int32(f.lastLine):
        var fragment = ""
        if literalText(t,part.a,fragment,0): parts.add fragment
    if parts.len > 0: addText(units,parts)

proc readable(path: string; source: var string): bool =
  ## Get the text of a module. A file that cannot be read counts as missing, as in package.searchpath.
  if not fileExists(path): return false
  try:
    source = readFile(path)
    result = true
  except: result = false

proc discover(t: Tree; units: var seq[SourceUnit]; dirs: seq[string]) {.raises.} =
  let initial = initializers(t)
  let captured = capturesLoad(t)
  for i in 1 ..< t.nodes.len:
    let n = t.nodes[i]
    if n.kind != nCall or n.b == 0: continue
    var field = node(t,n.a)
    var argument = n.b
    if node(t,argument).kind in {nBinary,nCall,nMethod,nParen} and
        (field.kind != nUpval or captured) and possibleLoad(t,field):
      templateText(t,initial,argument,units)
      continue
    if field.kind == nLocal:
      field = node(t,initial[int(field.a)])
      if field.kind == nOr: field = node(t,field.b)
    if field.kind != nIndex or node(t,field.a).kind != nUpval: continue
    if literalKey(t,field.b,"pcall"):
      field = node(t,argument)
      argument = field.next
      if argument == 0 or field.kind != nIndex or node(t,field.a).kind != nUpval: continue
    if literalKey(t,field.b,"load"):
      discoverText(t,initial,argument,units)
      continue
    var kind = unitModule
    if literalKey(t,field.b,"dofile") or literalKey(t,field.b,"loadfile"): kind = unitFile
    elif not literalKey(t,field.b,"require"): continue
    var key = ""
    if not literalText(t,argument,key,0): continue
    var known = false
    for j in 0 ..< units.len:
      if units[j].kind == kind and units[j].key == key: known = true
    if known: continue
    let rel = modulePath(key,kind == unitModule)
    if rel.len == 0: continue
    var path = ""
    var src = ""
    for dir in dirs:
      let prefix = if dir.len == 0: "" else: dir & "/"
      let name = prefix & rel
      if kind == unitFile:
        if rel.len >= 4 and substr(rel,rel.len-4) == ".lua" and readable(name,src): path = name
      elif readable(name & ".lua",src): path = name & ".lua"
      elif readable(name & "/init.lua",src): path = name & "/init.lua"
      if path.len > 0: break
    if path.len > 0:
      units.add SourceUnit(kind: kind, key: key, path: path, source: withoutFirstComment(src))
