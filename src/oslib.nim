# The library `os`.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, numbers, tables, state, vm, args, files, bytes

type
  Tm {.importc: "struct tm", header: "<time.h>".} = object
    tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst: cint
    tm_gmtoff: int64
    tm_zone: pointer

var cClocksPerSec {.importc: "CLOCKS_PER_SEC", header: "<time.h>".}: int64
var lcAll {.importc: "LC_ALL", header: "<locale.h>".}: cint
var lcCollate {.importc: "LC_COLLATE", header: "<locale.h>".}: cint
var lcCtype {.importc: "LC_CTYPE", header: "<locale.h>".}: cint
var lcMonetary {.importc: "LC_MONETARY", header: "<locale.h>".}: cint
var lcNumeric {.importc: "LC_NUMERIC", header: "<locale.h>".}: cint
var lcTime {.importc: "LC_TIME", header: "<locale.h>".}: cint

proc cClock(): int64 {.importc: "clock", header: "<time.h>".}
proc cTime(t: ptr int64): int64 {.importc: "time", header: "<time.h>".}
proc cGmtime(t: ptr int64; r: ptr Tm): ptr Tm {.importc: "gmtime_r", header: "<time.h>".}
proc cLocaltime(t: ptr int64; r: ptr Tm): ptr Tm {.importc: "localtime_r", header: "<time.h>".}
proc cMktime(t: ptr Tm): int64 {.importc: "mktime", header: "<time.h>".}
proc cStrftime(s: ptr char; max: csize_t; format: cstring; t: ptr Tm): csize_t {.importc: "strftime",
  header: "<time.h>".}
proc cSetlocale(category: cint; name: cstring): cstring {.importc: "setlocale", header: "<locale.h>".}
proc cGetenv(name: cstring): cstring {.importc: "getenv", header: "<stdlib.h>".}
proc cSystem(command: cstring): cint {.importc: "system", header: "<stdlib.h>".}
proc cRemove(name: cstring): cint {.importc: "remove", header: "<stdio.h>".}
proc cRename(a, b: cstring): cint {.importc: "rename", header: "<stdio.h>".}
proc cMkstemp(template0: cstring): cint {.importc: "mkstemp", header: "<stdlib.h>".}
proc cClose(fd: cint): cint {.importc: "close", header: "<unistd.h>".}

# ---- the system ----

proc environment*(name: string; value: var string): bool =
  var n = name
  let p = cGetenv(toCString(n))
  result = p != nil
  if result: value = fromCString(p)

proc osGetenv(L: State; base, n: int): int {.nimcall, raises.} =
  var s = ""
  if environment(checkString(L, base, n, 1), s): push(L, vStr(s)) else: push(L, vNil())
  result = 1

proc osExecute(L: State; base, n: int): int {.nimcall, raises.} =
  if isAbsent(L, base, n, 1):
    push(L, vBool(int(cSystem(nil)) != 0))
    return 1
  var command = checkString(L, base, n, 1)
  clearErrno()
  result = pushExit(L, int(cSystem(toCString(command))))

proc osRemove(L: State; base, n: int): int {.nimcall, raises.} =
  let name = checkString(L, base, n, 1)
  var s = name
  clearErrno()
  let ok = cRemove(toCString(s)) == cint(0)
  result = pushOutcome(L, ok, name)

proc osRename(L: State; base, n: int): int {.nimcall, raises.} =
  var a = checkString(L, base, n, 1)
  var b = checkString(L, base, n, 2)
  clearErrno()
  let ok = cRename(toCString(a), toCString(b)) == cint(0)
  result = pushOutcome(L, ok, "")

proc osTmpname(L: State; base, n: int): int {.nimcall, raises.} =
  var name = "/tmp/lua_XXXXXX"
  let fd = cMkstemp(toCString(name))
  if int(fd) == -1: failNative(L, "unable to generate a unique filename")
  discard cClose(fd)
  push(L, vStr(name))
  result = 1

proc osExit(L: State; base, n: int): int {.nimcall, raises.} =
  let v = optional(L, base, n, 1)
  let code = if v.kind == kTrue: 0'i64 elif v.kind == kFalse: 1'i64 else: optionalInt(L, base, n, 1, 0)
  if truthy(optional(L, base, n, 2)):
    finishState(L)
    if openProcesses > 0: closeState(L)         # waits for them
  exitWith(int(code))
  result = 0

proc osSetlocale(L: State; base, n: int): int {.nimcall, raises.} =
  ## Only the decimal point of numbers in text depends on it.
  let isQuestion = isAbsent(L, base, n, 1)
  var name = if isQuestion: "" else: checkString(L, base, n, 1)
  let category = case checkOption(L, base, n, 2, "all", ["all", "collate", "ctype", "monetary", "numeric", "time"])
    of 0: lcAll
    of 1: lcCollate
    of 2: lcCtype
    of 3: lcMonetary
    of 4: lcNumeric
    else: lcTime
  when defined(lengi):          # it has only this locale
    discard category
    let r: cstring = if name == "" or name == "C": cstring("C") else: nil
  else:
    let r = if isQuestion: cSetlocale(category, nil) else: cSetlocale(category, toCString(name))
  push(L, (if r == nil: vNil() else: vStr(fromCString(r))))
  result = 1

# ---- time ----

proc osClock(L: State; base, n: int): int {.nimcall, raises.} =
  push(L, vFloat(float(cClock()) / float(cClocksPerSec)))
  result = 1

proc setField(L: State; t: Value; name: string; v: Value) {.raises.} =
  if t.t.meta == nil: setStr(t.t, name, v) else: setIndex(L, t, vStr(name), v)

proc setFields(L: State; t: Value; tm: Tm) {.raises.} =
  setField(L, t, "year", vInt(int64(tm.tm_year) + 1900))
  setField(L, t, "month", vInt(int64(tm.tm_mon) + 1))
  setField(L, t, "day", vInt(int64(tm.tm_mday)))
  setField(L, t, "hour", vInt(int64(tm.tm_hour)))
  setField(L, t, "min", vInt(int64(tm.tm_min)))
  setField(L, t, "sec", vInt(int64(tm.tm_sec)))
  setField(L, t, "yday", vInt(int64(tm.tm_yday) + 1))
  setField(L, t, "wday", vInt(int64(tm.tm_wday) + 1))
  if int(tm.tm_isdst) >= 0: setField(L, t, "isdst", vBool(int(tm.tm_isdst) != 0))

proc field(L: State; t: Value; name: string; default, delta: int64): cint {.raises.} =
  ## Without a default the field must be there.
  let v = getIndex(L, t, vStr(name))
  var i = 0'i64
  if not toInt(v, i):
    if v.kind != kNil: failNative(L, "field '" & name & "' is not an integer")
    if default < 0: failNative(L, "field '" & name & "' missing in date table")
    return cast[cint](default)
  let fits = if i >= 0: i - delta <= 0x7FFFFFFF'i64 else: delta - 0x80000000'i64 <= i
  if not fits: failNative(L, "field '" & name & "' is out-of-bound")
  result = cast[cint](i - delta)

proc osTime(L: State; base, n: int): int {.nimcall, raises.} =
  var t = 0'i64
  if isAbsent(L, base, n, 1): t = cTime(nil)
  else:
    checkTable(L, base, n, 1)
    let v = L.stack[base]
    var tm = default(Tm)
    tm.tm_year = field(L, v, "year", -1, 1900)
    tm.tm_mon = field(L, v, "month", -1, 1)
    tm.tm_mday = field(L, v, "day", -1, 0)
    tm.tm_hour = field(L, v, "hour", 12, 0)
    tm.tm_min = field(L, v, "min", 0, 0)
    tm.tm_sec = field(L, v, "sec", 0, 0)
    let dst = getIndex(L, v, vStr("isdst"))
    tm.tm_isdst = cint(if dst.kind == kNil: -1 elif truthy(dst): 1 else: 0)
    t = cMktime(addr tm)
    setFields(L, v, tm)
  if t == -1: failNative(L, "time result cannot be represented in this installation")
  push(L, vInt(t))
  result = 1

proc osDifftime(L: State; base, n: int): int {.nimcall, raises.} =
  let a = checkInt(L, base, n, 1)
  let b = checkInt(L, base, n, 2)
  push(L, vFloat(float(a) - float(b)))
  result = 1

proc conversionLength(s: string; at: int): int =
  ## The length of the conversion behind `%`, 0 if it is not valid.
  const single = "aAbBcCdDeFgGhHIjmMnprRStTuUVwWxXyYzZ%"
  const afterE = "cCxXyY"
  const afterO = "deHI" & "mMSuUVwWy"
  if at >= s.len: return 0
  for c in single:
    if c == s[at]: return 1
  if at + 1 < s.len:
    let list = if s[at] == 'E': afterE elif s[at] == 'O': afterO else: ""
    for c in list:
      if c == s[at + 1]: return 2
  result = 0

proc formatted(L: State; s: string; first: int; tm: var Tm): string {.raises.} =
  const Size = 250
  var buffer {.noinit.}: array[Size, char]
  result = ""
  var i = first
  while i < s.len:
    if s[i] != '%':
      result.add s[i]
      inc i
      continue
    let len = conversionLength(s, i + 1)
    if len == 0: argError(L, 1, "invalid conversion specifier '" & substr(s, i) & "'")
    var conversion = substr(s, i, i + len)
    let count = int(cStrftime(addr buffer[0], csize_t(Size), toCString(conversion), addr tm))
    addBytes(result, cast[Text](addr buffer[0]), count)
    i = i + len + 1

proc osDate(L: State; base, n: int): int {.nimcall, raises.} =
  let s = optionalString(L, base, n, 1, "%c")
  var t = if isAbsent(L, base, n, 2): cTime(nil) else: checkInt(L, base, n, 2)
  var tm = default(Tm)
  let isUtc = s.len > 0 and s[0] == '!'
  let r = if isUtc: cGmtime(addr t, addr tm) else: cLocaltime(addr t, addr tm)
  if r == nil: failNative(L, "date result cannot be represented in this installation")
  let first = if isUtc: 1 else: 0
  if substr(s, first) == "*t":
    let fields = vTable(newTable(0, 9))
    setFields(L, fields, tm)
    push(L, fields)
  else: push(L, vStr(formatted(L, s, first, tm)))
  result = 1

proc openOs*(L: State) =
  let t = library(L, "os")
  register(t, "clock", osClock)
  register(t, "date", osDate)
  register(t, "difftime", osDifftime)
  register(t, "execute", osExecute)
  register(t, "exit", osExit)
  register(t, "getenv", osGetenv)
  register(t, "remove", osRemove)
  register(t, "rename", osRename)
  register(t, "setlocale", osSetlocale)
  register(t, "time", osTime)
  register(t, "tmpname", osTmpname)
