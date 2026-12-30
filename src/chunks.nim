# Loading source texts and binary chunks from strings and files.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, state, codegen, dump, files, bytes

proc refusal(isBinary: bool; mode: string): string =
  ## Why the chunk may not be loaded, or empty.
  let kind = if isBinary: "binary" else: "text"
  for c in mode:
    if c == kind[0]: return ""
  result = "attempt to load a " & kind & " chunk (mode is '" & mode & "')"

proc shortName(source: string): string =
  if source.len > 0 and (source[0] == '@' or source[0] == '='): substr(source, 1)
  elif source.len > 0 and source[0] == '\27': "binary string"
  else: source

proc loadChunk*(L: State; src: sink string; name: string; env: Value; error: var string; mode = "bt"): Value =
  ## The function of the chunk, or nil and a message.
  let zero = indexOf(readRawData(name), 0, name.len, '\0')
  let source = if zero < 0: name else: substr(name, 0, zero - 1)          # a C string in the original
  let isBinary = src.len > 0 and src[0] == '\27'
  error = refusal(isBinary, mode)
  if error.len > 0: return vNil()
  var p: Proto = nil
  if isBinary: p = undump(src, shortName(source), error)
  else:
    try: p = compile(src, source, error)
    except: p = nil
  if p == nil: return vNil()
  let c = newClosure(p)
  for i in 0 ..< p.upvals.len: c.up.data[i] = Cell(v: (if i == 0: env else: vNil()))
  result = vClosure(c)

proc withoutFirstComment*(src: string): string =
  ## Removes the mark of UTF-8, and a first line with `#`, which is for the shell. The newline stays, so the numbers of
  ## the lines are right, but not before a binary chunk.
  var i = 0
  if src.len >= 3 and src[0] == '\xEF' and src[1] == '\xBB' and src[2] == '\xBF': i = 3
  if i < src.len and src[i] == '#':
    while i < src.len and src[i] != '\n': inc i
    if i + 1 < src.len and src[i + 1] == '\27': inc i
  result = if i == 0: src else: substr(src, i)

proc loadFile*(L: State; name: string; isStdin: bool; env: Value; error: var string; mode = "bt"): Value =
  ## A chunk from a file or from stdin.
  var f = cStdin
  if not isStdin:
    clearErrno()
    f = openFile(name, "r")
    if f == nil:
      error = "cannot open " & name & ": " & errorText(errno())
      return vNil()
  clearErrno()
  let src = readFile(f)
  let code = errno()
  let failed = hasFailed(f)
  if not isStdin:
    var h = FileHandle(f: f, kind: hkFile)
    discard close(h)
  if failed:
    error = "cannot read " & (if isStdin: "stdin" else: name) & ": " & errorText(code)
    return vNil()
  result = loadChunk(L, withoutFirstComment(src), (if isStdin: "=stdin" else: "@" & name), env, error, mode)
