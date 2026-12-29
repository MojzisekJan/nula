# Included in lengout.nim. A direct call selects a native procedure by
# source function, environment layout and the types of its arguments.

proc typed(g: var Generator; name: string; v: Operand) =
  line(g, "(var :" & name & " . " & nativeType(v.kind, v.layout) & " " & v.code & ")")

proc location(g: var Generator; t: Tree; n: SynNode): Operand {.raises.} =
  var id = int(n.a)
  if n.kind == nUpval:
    if g.active < 0: reject(g, n, "unsupported global")
    let u = t.functions[g.instances[g.active].source].upvalues[id]
    if not u.fromLocal: reject(g, n, "indirect capture")
    let env = g.instances[g.active].environment
    if env >= 0:
      let field = g.instances[env].captures[id]
      return scalar(field, "(dot (deref env.0) field." & $id & " 0)")
    id = int(u.source)
    if not g.shared[id]: reject(g, n, "expected a shared scalar")
  elif n.kind != nLocal: reject(g, n, "expected a scalar variable")
  if g.kinds[id] notin {tyInt, tyFloat, tyString}: reject(g, n, "expected a scalar variable")
  result = scalar(g.kinds[id], local(int32(id)))

proc setReturn(g: var Generator; n: SynNode; kind: Shape) {.raises.} =
  let was = g.instances[g.active].returns
  if was != tyUnknown and was != kind: reject(g, n, "inconsistent return types")
  g.instances[g.active].returns = kind

proc makeClosure(g: var Generator; t: Tree; n: SynNode) {.raises.} =
  # The only escaping value is a single anonymous function. Its captured
  # scalar locals move into a caller-owned record, with no heap allocation.
  let index = g.active
  let child = int(n.a)
  if g.instances[index].environment >= 0 or g.instances[index].child != 0:
    reject(g, n, "expected a single closure return site")
  let f = t.functions[child]
  if f.isVararg or f.upvalues.len == 0: reject(g, n, "expected a closure over scalar locals")
  setReturn(g, n, tyClosure)
  g.instances[index].child = child
  let name = nativeType(tyClosure, index)
  var fields = ""
  var values = ""
  for j in 0 ..< f.upvalues.len:
    let u = f.upvalues[j]
    if not u.fromLocal: reject(g, n, "closure captures a non-local value")
    let kind = g.kinds[int(u.source)]
    if kind notin {tyInt, tyFloat, tyString}: reject(g, n, "closure captures a non-scalar")
    g.instances[index].captures.add kind
    fields.add " (fld :field." & $j & " . " & nativeType(kind, -1) & ")"
    values.add " (kv field." & $j & " " & local(u.source) & ")"
  g.globals.add " (type :" & name & " . (object ." & fields & "))\n"
  line(g, "(var :captured.0 . " & name & " (oconstr " & name & values & "))")
  line(g, "(ret captured.0)")

proc specialize(g: var Generator; t: Tree; n: SynNode; source, env: int; args: seq[Shape]): int {.raises.} =
  let f = t.functions[source]
  if f.isVararg or args.len != f.numParams: reject(g, n, "expected a fixed argument list")
  for i in 0 ..< g.instances.len:
    let inst = g.instances[i]
    if inst.source != source: continue
    if inst.environment == env and inst.params == args: return i
    if not inst.done: reject(g, n, "recursive call changes argument types")
  if g.instances.len >= 1024 or g.callDepth >= 100: reject(g, n, "specialization limit")
  result = g.instances.len
  g.instances.add Instance(source: source, environment: env, params: args,
    done: false, hasTailCall: false, returns: tyUnknown, captures: @[], child: 0)
  var params = ""
  if env >= 0: params.add " (param :env.0 . (ptr " & nativeType(tyClosure, env) & "))"
  for j in 0 ..< args.len:
    let v = f.firstParam + j
    g.kinds[v] = args[j]
    params.add " (param :" & local(int32(v)) & " . " & nativeType(args[j], -1) & ")"
  let saved = move g.code
  let parent = g.active
  g.code = ""
  g.active = result
  inc g.callDepth
  let complete = statements(g, t, f.body, false)
  if not complete: setReturn(g, n, tyVoid)
  let kind = g.instances[result].returns
  if kind == tyUnknown: reject(g, n, "recursive function needs a base case")
  let entry = if g.instances[result].hasTailCall: "  (lab :recur.0)\n" else: ""
  g.instances[result].done = true
  g.defs.add " (proc :" & fn(result) & " (params" & params & ") " & nativeType(kind, result) &
    " . (stmts\n" & entry & g.code & " ))\n"
  dec g.callDepth
  g.active = parent
  g.code = saved

proc invoke(g: var Generator; t: Tree; id: int32; depth: int; discardResult: bool; tail = false): Operand {.raises.} =
  let n = node(t, id)
  let target = node(t, n.a)
  var variable = -1
  if target.kind == nLocal: variable = int(target.a)
  elif target.kind == nUpval and g.active >= 0:
    let u = t.functions[g.instances[g.active].source].upvalues[int(target.a)]
    if u.fromLocal: variable = int(u.source)
  if variable < 0: reject(g, n, "expected a direct call to a local function")
  var source = g.funcs[variable]
  var env = -1
  var args = ""
  if g.kinds[variable] == tyClosure:
    if target.kind != nLocal: reject(g, n, "captured closure alias")
    env = g.layouts[variable]
    source = g.instances[env].child
    args.add " (addr " & local(int32(variable)) & ")"
  if source == 0: reject(g, n, "unknown call target")
  let loop = tail and g.active >= 0 and g.instances[g.active].source == source
  var kinds: seq[Shape] = @[]
  var arg = n.b
  while arg != 0:
    let v = expression(g, t, arg, depth + 1)
    if v.kind notin {tyInt, tyFloat, tyString}: reject(g, n, "expected scalar arguments")
    kinds.add v.kind
    if loop: typed(g, "arg." & $arg, v)
    else: args.add " " & v.code
    arg = node(t, arg).next
  let index = specialize(g, t, n, source, env, kinds)
  if not loop and not g.instances[index].done: g.recursive = true
  if loop:
    # Evaluate all arguments against the old parameters before rebinding.
    if index != g.active: reject(g, n, "tail call changes argument types")
    arg = n.b
    for j in 0 ..< kinds.len:
      line(g, "(asgn " & local(int32(t.functions[source].firstParam + j)) & " arg." & $arg & ")")
      arg = node(t, arg).next
    g.instances[index].hasTailCall = true
    line(g, "(jmp recur.0)")
    return scalar(tyVoid, "")
  let call = "(call " & fn(index) & args & ")"
  if discardResult:
    line(g, call)
    return scalar(tyVoid, "")
  if index == g.active and g.instances[index].returns == tyUnknown:
    # A non-tail recursive call can precede its base case. Use the
    # homogeneous numeric signature as a provisional result, checked
    # against every return by setReturn.
    if kinds.len == 0: reject(g, n, "recursive call needs a known result type")
    let guessed = kinds[0]
    for k in kinds:
      if k != guessed or k notin {tyInt, tyFloat}: reject(g, n, "ambiguous recursive result")
    setReturn(g, n, guessed)
  let kind = g.instances[index].returns
  if kind in {tyVoid, tyUnknown}: reject(g, n, "call needs a known return type")
  let name = "tmp." & $id
  typed(g, name, Operand(kind: kind, code: call, layout: index))
  result = Operand(kind: kind, code: name, layout: index)
