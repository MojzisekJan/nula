# Runs every script with the original Lua and with this port, and compares the output, the message of an error and the
# exit code.
#
#   runner ORIGINAL PORT SCRATCHDIR SCRIPT...

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import std / [syncio, cmdline, os]

type Outcome = object
  output, message: string
  code: int

proc quoted(s: string): string = "'" & s & "'"

proc errorMessage(s: string): string =
  ## Without the name of the program and without the list of calls behind the message.
  var first = 0
  for i in 0 ..< s.len - 1:
    if s[i] == ':' and s[i + 1] == ' ':
      first = i + 2
      break
  result = ""
  var line = ""
  for i in first ..< s.len:
    if s[i] == '\n':
      if line == "stack traceback:": return
      result.add line & "\n"
      line = ""
    else: line.add s[i]
  result.add line

proc splitPath(s: string; dir, name: var string) =
  var at = s.len - 1
  while at >= 0 and s[at] != '/': dec at
  dir = if at > 0: substr(s, 0, at - 1) else: "."
  name = substr(s, at + 1)

proc run(program, script, scratch: string): Outcome {.raises.} =
  var dir = ""
  var name = ""
  splitPath(script, dir, name)
  let outFile = scratch & "/out"
  let errFile = scratch & "/err"
  let code = execShellCmd("cd " & quoted(dir) & " && timeout -k 5 60 " & quoted(program) & " " & quoted(name) &
    " >" & quoted(outFile) & " 2>" & quoted(errFile))
  result = Outcome(output: readFile(outFile), message: errorMessage(readFile(errFile)), code: code)

proc firstDifference(a, b: string): string =
  ## The first line that is not the same.
  var i = 0
  var line = 1
  var start = 0
  while i < a.len and i < b.len and a[i] == b[i]:
    if a[i] == '\n':
      inc line
      start = i + 1
    inc i
  var x = ""
  var y = ""
  var k = start
  while k < a.len and a[k] != '\n':
    x.add a[k]
    inc k
  k = start
  while k < b.len and b[k] != '\n':
    y.add b[k]
    inc k
  result = "    line " & $line & "\n      original: " & x & "\n      port:     " & y

proc hasRun(code: int): bool =
  ## Not when `timeout` has stopped the program or could not start it.
  code notin [124, 125, 126, 127, 137]

proc isUncaught(script: string): bool =
  ## May the script end with an error? Only the name says it, else an error by accident would look like a success.
  var dir = ""
  var name = ""
  splitPath(script, dir, name)
  result = substr(name, 0, 7) == "uncaught"

proc report(what, a, b: string): bool =
  result = a == b
  if not result: echo "  different " & what & "\n" & firstDifference(a, b)

proc main(): int {.raises.} =
  let args = commandLineParams()
  if args.len < 4:
    echo "usage: runner ORIGINAL PORT SCRATCHDIR SCRIPT..."
    return 2
  var failures = 0
  for i in 3 ..< args.len:
    if not fileExists(args[i]):
      echo "FAILED  " & args[i] & ": there is no such file"
      inc failures
      continue
    let expected = run(args[0], args[i], args[2])
    let got = run(args[1], args[i], args[2])
    var good = report("output", expected.output, got.output)
    if not report("message", expected.message, got.message): good = false
    if expected.code != got.code:
      echo "  exit code " & $expected.code & " and " & $got.code
      good = false
    if not hasRun(expected.code) or not hasRun(got.code):
      echo "  did not run to its end, exit codes " & $expected.code & " and " & $got.code
      good = false
    if expected.code == 1 and not isUncaught(args[i]):
      echo "  stopped with an error in both programs"
      good = false
    echo (if good: "ok      " else: "FAILED  ") & args[i]
    if not good: inc failures
  echo $(args.len - 3 - failures) & " passed, " & $failures & " failed"
  result = if failures > 0: 1 else: 0

var status = 2
try: status = main()
except: echo "cannot read the output of a program"
quit status
