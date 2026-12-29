# Included in lengout.nim. A table has one owner and a stable layout.
# Table identities never become Lua values or escape the enclosing block.
proc literalKey(t: Tree; id: int32; name: string): bool =
  let n = node(t, id)
  result = n.kind == nString and t.literals[int(n.a)].s.s == name

proc builtin(t: Tree; id: int32; name: string): bool =
  let n = node(t, id)
  if n.kind != nIndex: return false
  let env = node(t, n.a)
  result = env.kind == nUpval and env.a == 0 and literalKey(t, n.b, name)

proc libraryCall(t: Tree; n: SynNode; name: string): bool =
  if n.kind != nCall: return false
  let target = node(t, n.a)
  result = target.kind == nIndex and builtin(t, target.a, "table") and literalKey(t, target.b, name)

proc appends(t: Tree; target: SynNode): bool =
  # a[#a + 1] = value
  let tab = node(t, target.a)
  let add = node(t, target.b)
  if tab.kind != nLocal or add.kind != nBinary or add.op != oAdd: return false
  let length = node(t, add.a)
  let one = node(t, add.b)
  if length.kind != nUnary or length.op != oLen or one.kind != nNumber: return false
  let source = node(t, length.a)
  let v = t.literals[int(one.a)]
  result = source.kind == nLocal and source.a == tab.a and v.kind == kInt and v.i == 1

proc fieldIndex(g: var Generator; t: Tree; tab: int; key: int32): int {.raises.} =
  for i in 0 ..< g.tables[tab].fields.len:
    if literalKey(t, key, g.tables[tab].fields[i].name): return i
  reject(g, node(t, key), "unknown record field")

proc tableId(g: var Generator; t: Tree; id: int32; depth = 0): int {.raises.} =
  let n = node(t, id)
  if depth > 100: reject(g, n, "table nesting limit")
  if n.kind == nLocal and g.tables[int(n.a)].mode != tmNone: return int(n.a)
  if n.kind == nIndex:
    let owner = tableId(g, t, n.a, depth + 1)
    if g.tables[owner].mode == tmRecord:
      let index = fieldIndex(g, t, owner, n.b)
      let refId = g.tables[owner].fields[index].refId
      if refId >= 0: return refId
  reject(g, n, "expected a local table")

proc element(g: var Generator; n: SynNode; tab: int; kind: Shape) {.raises.} =
  if kind notin {tyInt, tyFloat, tyString}: reject(g, n, "expected a scalar array element")
  if g.tables[tab].item == tyUnknown: g.tables[tab].item = kind
  elif g.tables[tab].item != kind: reject(g, n, "array changes element type")

proc keyStride(t: Tree; key: int32): int64 =
  # Compress an indexed table when every write has the same positive
  # literal factor. bounds() separately proves the product cannot wrap.
  result = 1
  let mul = node(t, key)
  if mul.kind != nBinary or mul.op != oMul: return
  let factor = node(t, mul.b)
  if factor.kind == nNumber:
    let k = t.literals[int(factor.a)]
    if k.kind == kInt and k.i > 1: result = k.i

proc denseFill(g: Generator; t: Tree; tab, following: int32): int =
  # A single unconditional store per iteration defines the complete prefix.
  # The table must be freshly declared just before this loop.
  let loop = node(t, following)
  if loop.kind != nForNum: return 0
  let assign = node(t, loop.c)
  if assign.kind != nAssign or assign.next != 0 or node(t, assign.b).kind in {nTrue, nFalse}: return 0
  let slot = node(t, assign.a)
  if slot.kind != nIndex or slot.next != 0: return 0
  let dest = node(t, slot.a)
  let index = node(t, slot.b)
  if dest.kind != nLocal or dest.a != tab or index.kind != nLocal or index.a != loop.a + 3: return 0
  let limit = node(t, loop.b).next
  if node(t, limit).next != 0: return 0
  let a = bounds(g, t, loop.b)
  let b = bounds(g, t, limit)
  if a.known and a.lo == 1 and a.hi == 1 and b.known and b.lo == b.hi and b.lo > 0 and b.hi <= high(int32):
    return int(b.hi)
  result = 0

proc constructor(g: var Generator; t: Tree; v: int32; n: SynNode; top: bool; following: int32) {.raises.} =
  let tab = int(v)
  if t.variables[tab].captured: reject(g, n, "captured table")
  let name = local(v)
  if n.a == 0:
    if g.active >= 0: reject(g, n, "dynamic arrays inside functions")
    let length = denseFill(g, t, v, following)
    if length > 0:
      g.tables[tab].mode = tmFilling
      g.tables[tab].length = length
      g.sizes[tab] = int64(length)
      return
    g.tables[tab].mode = tmEmpty
    g.tables[tab].top = top
    declare(g, "len." & $tab, "0")
    # Sparse arrays reuse storage across iterations. The prepass identifies
    # their declarations, final capacities are known after lowering the body.
    if g.tables[tab].indexed and not top:
      line(g, "(call clear.0 used." & $tab & " (conv (i 32) 0) cap." & $tab & ")")
    return

  inc g.typeCount
  let typ = "Table." & $g.typeCount
  var field = n.a
  var count = 0
  if node(t, field).kind == nItem:
    # The same AST variable can be emitted for several argument signatures.
    # Infer the homogeneous element type afresh for each native procedure.
    g.tables[tab].item = tyUnknown
    g.tables[tab].mode = tmFixed
    # Count actual entries, since the parser cannot statically count a
    # trailing call. Every accepted expression produces exactly one value.
    while field != 0:
      let item = node(t, field)
      if item.kind != nItem: reject(g, item, "mixed table constructor")
      inc count
      field = item.next
    if count > 1024: reject(g, n, "fixed array is too large for the native stack")
    g.tables[tab].length = count
    line(g, "(var :" & name & " . " & typ & " .)")
    field = n.a
    for i in 0 ..< count:
      let item = node(t, field)
      let value = expression(g, t, item.a, 0)
      element(g, item, tab, value.kind)
      line(g, "(asgn (at " & name & " " & $i & ") " & value.code & ")")
      field = item.next
    g.globals.add " (type :" & typ & " . (array " & nativeType(g.tables[tab].item, -1) & " " & $count & "))\n"
  else:
    g.tables[tab].mode = tmRecord
    g.tables[tab].fields = @[]
    var fields = ""
    var values = ""
    while field != 0:
      let item = node(t, field)
      let key = node(t, item.a)
      if item.kind != nPair or key.kind != nString: reject(g, item, "expected a named field")
      let text = t.literals[int(key.a)].s.s
      for j in 0 ..< count:
        if g.tables[tab].fields[j].name == text: reject(g, item, "duplicate record field")
      let source = node(t, item.b)
      var member = Member(name: text, kind: tyUnknown, refId: -1)
      if source.kind == nLocal and g.tables[int(source.a)].mode != tmNone:
        # A reference to an existing local has a compile-time identity.
        # Resolve all accesses against that owner, never copy its contents.
        member.refId = int(source.a)
      else:
        let value = expression(g, t, item.b, 0)
        if value.kind notin {tyInt, tyFloat, tyString}: reject(g, item, "unsupported record field")
        member.kind = value.kind
        fields.add " (fld :slot." & $count & " . " & nativeType(value.kind, -1) & ")"
        values.add " (kv slot." & $count & " " & value.code & ")"
      g.tables[tab].fields.add member
      inc count
      field = item.next
    if fields.len > 0:
      g.globals.add " (type :" & typ & " . (object ." & fields & "))\n"
      line(g, "(var :" & name & " . " & typ & " (oconstr " & typ & values & "))")

proc tableLength(g: var Generator; t: Tree; n: SynNode): string {.raises.} =
  let tab = tableId(g, t, n.a)
  case g.tables[tab].mode
  of tmFixed, tmDense: result = $g.tables[tab].length
  of tmEmpty, tmVector:
    if g.tables[tab].indexed: reject(g, n, "length of a potentially sparse array")
    g.tables[tab].mode = tmVector
    result = "len." & $tab
  else: reject(g, n, "expected a dense array")

proc tableSlot(g: var Generator; t: Tree; n: SynNode): Operand {.raises.} =
  let tab = tableId(g, t, n.a)
  let name = local(int32(tab))
  case g.tables[tab].mode
  of tmRecord:
    let index = fieldIndex(g, t, tab, n.b)
    let member = g.tables[tab].fields[index]
    if member.refId >= 0: reject(g, n, "cannot copy or replace a table reference")
    result = scalar(member.kind, "(dot " & name & " slot." & $index & " 0)")
  of tmFixed, tmDense:
    let index = bounds(g, t, n.b)
    if not index.known or index.lo < 1 or index.hi > g.tables[tab].length:
      reject(g, n, "index outside proven array bounds")
    let key = integer(g, t, n.b)
    let op = if g.tables[tab].mode == tmFixed: "at" else: "pat"
    result = scalar(g.tables[tab].item, "(" & op & " " & name & " (sub (i 64) " & key & " 1))")
  of tmVector:
    let index = node(t, n.b)
    if index.kind != nLocal or g.vectorOwner[int(index.a)] != tab + 1 or g.tables[tab].item == tyUnknown:
      reject(g, n, "read a vector inside for i = 1, #v or use ipairs")
    result = scalar(g.tables[tab].item, "(pat " & name & " (sub (i 64) " & local(index.a) & " 1))")
  else: reject(g, n, "unproven array read, use ipairs or pairs")

proc traversal(g: Generator; t: Tree; n: SynNode; limit, incId: int32): int =
  result = -1
  let length = node(t, limit)
  if length.kind != nUnary or length.op != oLen or g.assigned[int(n.a) + 3]: return
  let tab = node(t, length.a)
  if tab.kind != nLocal or g.tables[int(tab.a)].mode != tmVector: return
  let start = bounds(g, t, n.b)
  let step = bounds(g, t, incId)
  if start.known and start.lo >= 1 and (incId == 0 or (step.known and step.lo > 0)):
    result = int(tab.a)


proc pushItem(g: var Generator; t: Tree; n: SynNode; tab: int; arg: int32) {.raises.} =
  if g.tables[tab].mode notin {tmEmpty, tmVector} or g.tables[tab].indexed or g.tables[tab].iterating:
    reject(g, n, "expected a growable array outside iteration")
  g.tables[tab].mode = tmVector
  let value = expression(g, t, arg, 0)
  element(g, n, tab, value.kind)
  let name = local(int32(tab))
  let size = "len." & $tab
  let cap = "cap." & $tab
  let typ = "(aptr " & nativeType(value.kind, -1) & ")"
  line(g, "(if (elif (eq " & size & " " & cap & ") (stmts")
  # All supported elements occupy eight bytes on this target. Keep the
  # doubled capacity in the positive range of a signed 64-bit byte count.
  line(g, "(if (elif (le 576460752303423488 " & cap & ") (stmts (call failed.0 \"not enough memory\"))))")
  line(g, "(asgn " & cap & " (mul (i 64) " & cap & " 2))")
  line(g, "(asgn " & name & " (cast " & typ & " (call grow.0 " & name & " (mul (i 64) " & cap & " 8))))")
  line(g, "(if (elif (eq " & name & " (nil)) (stmts (call failed.0 \"not enough memory\"))))")
  line(g, ")))")
  line(g, "(asgn (pat " & name & " " & size & ") " & value.code & ")")
  line(g, "(asgn " & size & " (add (i 64) " & size & " 1))")

proc popItem(g: var Generator; t: Tree; id: int32): Operand {.raises.} =
  let n = node(t, id)
  let tab = tableId(g, t, n.b)
  if node(t, n.b).next != 0 or g.tables[tab].mode != tmVector or
      g.tables[tab].item == tyUnknown or g.popTab != tab or g.tables[tab].iterating:
    reject(g, n, "table.remove needs a proven non-empty vector")
  g.popTab = -1
  let size = "len." & $tab
  line(g, "(asgn " & size & " (sub (i 64) " & size & " 1))")
  let item = scalar(g.tables[tab].item, "(pat " & local(int32(tab)) & " " & size & ")")
  let name = "pop." & $id
  typed(g, name, item)
  result = scalar(item.kind, name)

proc guardedVector(g: var Generator; t: Tree; id: int32): int =
  # Admit a single pop in the immediate body of while #a > 0.
  let test = node(t, id)
  if test.kind == nBinary and test.op in {oGt, oNe}:
    let length = node(t, test.a)
    let zero = node(t, test.b)
    if length.kind == nUnary and length.op == oLen and zero.kind == nNumber:
      let tab = node(t, length.a)
      let val = t.literals[int(zero.a)]
      if tab.kind == nLocal and val.kind == kInt and val.i == 0: return int(tab.a)
  result = -1

proc writeTable(g: var Generator; t: Tree; target: SynNode; arg: int32) {.raises.} =
  let rhs = node(t, arg)
  if target.next != 0 or rhs.next != 0: reject(g, target, "expected one table assignment")
  let tab = tableId(g, t, target.a)
  if g.tables[tab].iterating: reject(g, target, "mutation during table iteration")
  if g.tables[tab].mode == tmFilling:
    let key = integer(g, t, target.b)
    let value = expression(g, t, arg, 0)
    element(g, target, tab, value.kind)
    line(g, "(asgn (pat " & local(int32(tab)) & " (sub (i 64) " & key & " 1)) " & value.code & ")")
    g.tables[tab].mode = tmDense
  elif g.tables[tab].mode in {tmFixed, tmDense, tmRecord}:
    let slot = tableSlot(g, t, target)
    let value = expression(g, t, arg, 0)
    if value.kind != slot.kind: reject(g, rhs, "table slot changes type")
    line(g, "(asgn " & slot.code & " " & value.code & ")")
  elif appends(t, target):
    if g.popTab == tab: g.popTab = -1
    pushItem(g, t, target, tab, arg)
  elif rhs.kind in {nTrue, nFalse}:
    let slot = flagSlot(g, t, target)
    line(g, "(asgn " & slot & (if rhs.kind == nTrue: " 1)" else: " 0)"))
  else:
    if g.tables[tab].mode notin {tmEmpty, tmSparse} or not g.tables[tab].indexed:
      reject(g, target, "expected a bounded indexed array")
    let span = bounds(g, t, target.b)
    if not span.known or span.lo < 1 or span.hi > high(int32):
      reject(g, target, "cannot prove a bounded positive array index")
    g.tables[tab].mode = tmSparse
    let stride = g.tables[tab].stride
    if stride > 1 and keyStride(t, target.b) != stride:
      reject(g, target, "indirect write changes sparse index stride")
    g.sizes[tab] = max(g.sizes[tab], span.hi div stride)
    let index = integer(g, t, (if stride == 1: target.b else: node(t, target.b).a))
    let value = expression(g, t, arg, 0)
    element(g, rhs, tab, value.kind)
    let offset = "(sub (i 64) " & index & " 1)"
    line(g, "(asgn (pat " & local(int32(tab)) & " " & offset & ") " & value.code & ")")
    line(g, "(asgn (pat used." & $tab & " " & offset & ") 1)")

proc iterate(g: var Generator; t: Tree; n: SynNode; id: int32) {.raises.} =
  let call = node(t, n.b)
  if g.active >= 0 or call.kind != nCall or call.next != 0 or n.e > 2 or node(t, call.b).next != 0:
    reject(g, n, "expected pairs(array) or ipairs(array)")
  let sequential = builtin(t, call.a, "ipairs")
  if not sequential and not builtin(t, call.a, "pairs"): reject(g, n, "unsupported iterator")
  let tab = tableId(g, t, call.b)
  let mode = g.tables[tab].mode
  if mode notin {tmVector, tmSparse, tmFixed, tmDense} or g.tables[tab].item == tyUnknown:
    reject(g, n, "unknown array element type")
  let pos = "pos." & $id
  let done = endLabel(n.d)
  let stride = if mode == tmSparse: g.tables[tab].stride else: 1'i64
  let limit = if mode in {tmFixed, tmDense}: $g.tables[tab].length
              elif sequential and stride > 1: "0" # index 1 is absent
              elif mode == tmSparse: "cap." & $tab
              else: "len." & $tab
  declare(g, pos, "0")
  line(g, "(while (lt " & pos & " " & limit & ") (stmts")
  if mode == tmSparse:
    let present = "(pat used." & $tab & " " & pos & ")"
    if sequential: line(g, "(if (elif (eq " & present & " 0) (stmts (jmp " & done & "))))")
    else: line(g, "(if (elif (neq " & present & " 0) (stmts")
  let key = n.a + 4
  g.kinds[int(key)] = tyInt
  declare(g, local(key), "(mul (i 64) (add (i 64) " & pos & " 1) " & $stride & ")")
  if n.e == 2:
    let value = key + 1
    let kind = g.tables[tab].item
    g.kinds[int(value)] = kind
    let op = if mode == tmFixed: "at" else: "pat"
    typed(g, local(value), scalar(kind, "(" & op & " " & local(int32(tab)) & " " & pos & ")"))
  if mode == tmVector and not g.assigned[int(key)]: g.vectorOwner[int(key)] = tab + 1
  let outer = g.tables[tab].iterating
  g.tables[tab].iterating = true
  discard statements(g, t, n.c, false)
  g.tables[tab].iterating = outer
  g.vectorOwner[int(key)] = 0
  if mode == tmSparse and not sequential: line(g, ")))")
  line(g, "(asgn " & pos & " (add (i 64) " & pos & " 1)) ))")
  line(g, "(lab :" & done & ")")

proc storage(g: Generator; tab: int; init, cleanup: var string) =
  # The supported dynamic arrays live only in main. Reserve buffers once
  # per declaration, reset on each entry, and release at normal exit.
  let mode = g.tables[tab].mode
  if mode notin {tmSparse, tmVector, tmFlags, tmDense}: return
  let name = local(int32(tab))
  let cap = "cap." & $tab
  if mode in {tmFlags, tmSparse}:
    let bits = if mode == tmFlags: name else: "used." & $tab
    init.add "  (var :" & bits & " . (aptr (u 8)) (cast (aptr (u 8)) (call alloc.0 " & $g.sizes[tab] & " 1)))\n"
    init.add "  (if (elif (eq " & bits & " (nil)) (stmts (call failed.0 \"not enough memory\"))))\n"
    cleanup.add "  (call release.0 " & bits & ")\n"
  if mode == tmFlags or g.tables[tab].item == tyUnknown: return
  let typ = "(aptr " & nativeType(g.tables[tab].item, -1) & ")"
  let size = if mode == tmVector: "8" else: $g.sizes[tab]
  init.add "  (var :" & cap & " . (i 64) " & size & ")\n"
  init.add "  (var :" & name & " . " & typ & " (cast " & typ & " (call alloc.0 " & cap & " 8)))\n"
  init.add "  (if (elif (eq " & name & " (nil)) (stmts (call failed.0 \"not enough memory\"))))\n"
  cleanup.add "  (call release.0 " & name & ")\n"
