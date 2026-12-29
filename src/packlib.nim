# The library `package` and the function `require`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, tables, state, vm, args, files, chunks, baselib, oslib

const
  DefaultPath = "/usr/local/share/lua/5.4/?.lua;/usr/local/share/lua/5.4/?/init.lua;" &
    "/usr/local/lib/lua/5.4/?.lua;/usr/local/lib/lua/5.4/?/init.lua;./?.lua;./?/init.lua"
  DefaultCPath = "/usr/local/lib/lua/5.4/?.so;/usr/local/lib/lua/5.4/loadall.so;./?.so"
  NoLibraries = "dynamic libraries not enabled; check your Lua installation"

proc findText(s, what: string; first = 0): int =
  for i in first .. s.len - what.len:
    var j = 0
    while j < what.len and s[i + j] == what[j]: inc j
    if j == what.len: return i
  result = -1

proc replaced(s, what, by: string): string =
  if what.len == 0: return s
  result = ""
  var i = 0
  while true:
    let at = findText(s, what, i)
    if at < 0: break
    result.add substr(s, i, at - 1)
    result.add by
    i = at + what.len
  result.add substr(s, i)

# ---- searching files ----

proc searchPath(name, path, separator, by: string; found: var string): bool =
  ## `found` is the name of a file, or the list of all that were tried.
  let list = replaced(path, "?", replaced(name, separator, by))
  var i = 0
  while i <= list.len:
    var e = findText(list, ";", i)
    if e < 0: e = list.len
    let file = substr(list, i, e - 1)
    if e > i:
      let f = openFile(file, "r")
      if f != nil:
        var h = FileHandle(f: f, kind: hkFile)
        discard close(h)
        found = file
        return true
    i = e + 1
  found = "no file '" & replaced(list, ";", "'\n\tno file '") & "'"
  result = false

proc luaSearchPath(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  let path = checkString(L, base, n, 2)
  let separator = optionalString(L, base, n, 3, ".")
  let by = optionalString(L, base, n, 4, "/")
  var found = ""
  let ok = searchPath(name, path, separator, by, found)
  if not ok: push(L, vNil())
  push(L, vStr(found))
  result = if ok: 1 else: 2

proc luaLoadLib(L: State; base, n: int): int {.nimcall, raises.} =
  ## Libraries in C need the C interface of the original.
  discard checkString(L, base, n, 1)
  discard checkString(L, base, n, 2)
  push(L, vNil())
  push(L, vStr(NoLibraries))
  push(L, vStr("absent"))
  result = 3

# ---- searchers ----

proc findModule(L: State; base: int; name, pathName: string; found: var string): bool {.raises.} =
  let path = getIndex(L, bound(L, base, 0), vStr(pathName))
  if path.kind != kStr: failNative(L, "'package." & pathName & "' must be a string")
  result = searchPath(name, path.s.s, ".", "/", found)

proc loadError(L: State; name, file, msg: string) {.raises, noreturn.} =
  failNative(L, "error loading module '" & name & "' from file '" & file & "':\n\t" & msg)

proc searchPreload(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  let v = getStr(getStr(L.g.registry, "_PRELOAD").t, name)
  result = 1
  if v.kind == kNil: push(L, vStr("no field package.preload['" & name & "']"))
  else:
    push(L, v)
    push(L, vStr(":preload:"))
    result = 2

proc searchLua(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  var found = ""
  if not findModule(L, base, name, "path", found):
    push(L, vStr(found))
    return 1
  var error = ""
  let f = loadFile(L, found, false, vTable(L.g.globals), error)
  if f.kind == kNil: loadError(L, name, found, error)
  push(L, f)
  push(L, vStr(found))
  result = 2

proc searchC(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  var found = ""
  if findModule(L, base, name, "cpath", found): loadError(L, name, found, NoLibraries)
  push(L, vStr(found))
  result = 1

proc searchCRoot(L: State; base, n: int): int {.nimcall, raises.} =
  ## The library of the first part of the name can hold the module.
  let name = checkString(L, base, n, 1)
  let dot = findText(name, ".")
  if dot < 0: return 0
  var found = ""
  if findModule(L, base, substr(name, 0, dot - 1), "cpath", found): loadError(L, name, found, NoLibraries)
  push(L, vStr(found))
  result = 1

# ---- require ----

proc findLoader(L: State; base: int; name: string) {.raises.} =
  ## Leaves the loader and its second argument at the top.
  let searchers = getIndex(L, bound(L, base, 0), vStr("searchers"))
  if searchers.kind != kTable: failNative(L, "'package.searchers' must be a table")
  var msg = ""
  var i = 1'i64
  while true:
    let searcher = getInt(searchers.t, i)
    if searcher.kind == kNil: failNative(L, "module '" & name & "' not found:" & msg)
    let fn = L.top
    push(L, searcher)
    push(L, vStr(name))
    call(L, fn, 1, 2)
    L.top = fn + 2
    let r = L.stack[fn]
    if r.kind == kClosure or r.kind == kNative: return
    if r.kind == kStr or isNumber(r): msg.add "\n\t" & toText(L, r)
    L.top = fn
    inc i

proc luaRequire(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  let key = vStr(name)
  let loaded = getStr(L.g.registry, "_LOADED")
  let known = getIndex(L, loaded, key)
  if truthy(known):
    push(L, known)
    return 1
  findLoader(L, base, name)
  let data = L.stack[L.top - 1]
  let fn = L.top - 2
  L.stack[fn + 1] = key
  push(L, data)
  call(L, fn, 2, 1)
  L.top = fn + 1
  if L.stack[fn].kind != kNil: setIndex(L, loaded, key, L.stack[fn])
  var module = getIndex(L, loaded, key)
  if module.kind == kNil:
    module = vBool(true)
    setIndex(L, loaded, key, module)
  L.top = fn
  push(L, module)
  push(L, data)
  result = 2

# ---- setup ----

proc initialPath(L: State; variable, default: string): string =
  var given = ""
  let isIgnored = truthy(getStr(L.g.registry, "LUA_NOENV"))
  if isIgnored or not (environment(variable & "_5_4", given) or environment(variable, given)): return default
  let at = findText(given, ";;")
  if at < 0: return given
  result = substr(given, 0, at - 1)
  if at > 0: result.add ";"
  result.add default
  if at + 2 < given.len: result.add ";" & substr(given, at + 2)

proc openPackage*(L: State) =
  let t = library(L, "package")
  let package = vTable(t)
  register(t, "loadlib", luaLoadLib)
  register(t, "searchpath", luaSearchPath)
  let searchers = newTable()
  setInt(searchers, 1, newNative("searcher_preload", searchPreload, @[package]))
  setInt(searchers, 2, newNative("searcher_Lua", searchLua, @[package]))
  setInt(searchers, 3, newNative("searcher_C", searchC, @[package]))
  setInt(searchers, 4, newNative("searcher_Croot", searchCRoot, @[package]))
  setStr(t, "searchers", vTable(searchers))
  setStr(t, "path", vStr(initialPath(L, "LUA_PATH", DefaultPath)))
  setStr(t, "cpath", vStr(initialPath(L, "LUA_CPATH", DefaultCPath)))
  setStr(t, "config", vStr("/\n;\n?\n!\n-\n"))
  setStr(t, "loaded", getStr(L.g.registry, "_LOADED"))
  let preload = vTable(newTable())
  setStr(L.g.registry, "_PRELOAD", preload)
  setStr(t, "preload", preload)
  setStr(L.g.globals, "require", newNative("require", luaRequire, @[package]))
