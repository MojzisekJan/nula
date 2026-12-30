# C files.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import bytes

type
  CFileObj {.importc: "FILE", header: "<stdio.h>".} = object
  CFile* = ptr CFileObj         ## `getc_unlocked` is a macro on macOS that reads the fields

  HandleKind* = enum
    hkClosed,
    hkFile,
    hkProcess,          ## made by `popen`
    hkStandard          ## stdin, stdout and stderr, which stay open

  FileHandle* = object
    ## Closes its file when it is not used any more.
    f*: CFile
    kind*: HandleKind

var cStdin* {.importc: "stdin", header: "<stdio.h>".}: CFile
var cStdout* {.importc: "stdout", header: "<stdio.h>".}: CFile
var cStderr* {.importc: "stderr", header: "<stdio.h>".}: CFile

proc cFopen(name, mode: cstring): CFile {.importc: "fopen", header: "<stdio.h>".}
proc cFclose(f: CFile): cint {.importc: "fclose", header: "<stdio.h>".}
proc cPopen(command, mode: cstring): CFile {.importc: "popen", header: "<stdio.h>".}
proc cPclose(f: CFile): cint {.importc: "pclose", header: "<stdio.h>".}
proc cFflush(f: CFile): cint {.importc: "fflush", header: "<stdio.h>".}
proc cStrerror(e: cint): cstring {.importc: "strerror", header: "<string.h>".}
proc cFread(p: pointer; size, n: csize_t; f: CFile): csize_t {.importc: "fread", header: "<stdio.h>".}
proc cFwrite(p: pointer; size, n: csize_t; f: CFile): csize_t {.importc: "fwrite", header: "<stdio.h>".}
proc cGetc(f: CFile): cint {.importc: "getc", header: "<stdio.h>".}
when defined(lengi):
  proc cGetcUnlocked(f: CFile): cint = cGetc(f)
else:
  proc cGetcUnlocked(f: CFile): cint {.importc: "getc_unlocked", header: "<stdio.h>".}      # there is one thread
proc cUngetc(c: cint; f: CFile): cint {.importc: "ungetc", header: "<stdio.h>".}
proc cFerror(f: CFile): cint {.importc: "ferror", header: "<stdio.h>".}
proc cClearerr(f: CFile) {.importc: "clearerr", header: "<stdio.h>".}

when defined(macosx):
  proc errnoPlace(): ptr cint {.importc: "__error", header: "<errno.h>".}
else:
  proc errnoPlace(): ptr cint {.importc: "__errno_location", header: "<errno.h>".}

proc clearErrno*() = errnoPlace()[] = cint(0)
proc errno*(): int = int(errnoPlace()[])
proc errorText*(e: int): string = fromCString(cStrerror(cint(e)))

var openProcesses* = 0  ## made by `openProcess` and not closed

proc close*(h: var FileHandle): int =
  ## The result of the C function.
  result = 0
  let f = h.f
  if h.kind == hkFile: result = int(cFclose(f))
  elif h.kind == hkProcess:
    dec openProcesses
    result = int(cPclose(f))
  h.kind = hkClosed
  h.f = nil

proc `=wasMoved`*(h: var FileHandle) {.inline.} =
  h.f = nil
  h.kind = hkClosed
proc `=destroy`*(h: FileHandle) =
  if h.kind == hkFile: discard cFclose(h.f)
  elif h.kind == hkProcess:
    dec openProcesses
    discard cPclose(h.f)
proc `=copy`*(d: var FileHandle; s: FileHandle) {.error.}
proc `=dup`*(s: FileHandle): FileHandle {.error.}

proc openFile*(name, mode: string): CFile =
  var n = name
  var m = mode
  result = cFopen(toCString(n), toCString(m))

proc openProcess*(command, mode: string): CFile =
  when defined(lengi): result = nil                 # it runs no other programs
  else:
    var c = command
    var m = mode
    discard cFflush(nil)
    result = cPopen(toCString(c), toCString(m))
    if result != nil: inc openProcesses

proc flush*(f: CFile): bool = cFflush(f) == cint(0)

proc writeText*(f: CFile; s: string): bool =
  if s.len == 0: return true
  result = int(cFwrite(readRawData(s), csize_t(1), csize_t(s.len), f)) == s.len

proc put*(s: string) = discard writeText(cStdout, s)

proc complain*(s: string) = discard writeText(cStderr, s)

proc readByte*(f: CFile): int {.inline.} = int(cGetc(f))            # -1 at the end
proc hasFailed*(f: CFile): bool = cFerror(f) != cint(0)
proc clearFailure*(f: CFile) =
  when not defined(lengi): cClearerr(f)

proc readInto(f: CFile; p: Text; count: int): int {.inline.} = int(cFread(p, csize_t(1), csize_t(count), f))

proc readBytes*(f: CFile; count: int; expected = 1 shl 16): string =
  ## `count` bytes, or fewer at the end of the file. If there are more than a few, the first block has `expected` bytes.
  const Piece = 4096
  var buffer {.noinit.}: array[Piece, char]
  let piece = cast[Text](addr buffer[0])
  let first = readInto(f, piece, min(count, Piece))
  if first < Piece or first == count: return textFrom(piece, first)
  var room = min(count, max(expected, 2 * Piece))
  result = newText(room)
  addBytes(result, piece, first)
  while result.len < count:
    let len = result.len
    var wanted = min(room - len, count - len)
    var n = 0
    if wanted > 0:
      n = readInto(f, beginStore(result, len + wanted, len), wanted)
      shrink(result, len + n)
    else:                       # there may be nothing more
      wanted = min(count - len, Piece)
      n = readInto(f, piece, wanted)
      if n > 0:
        room = min(count, len + len div 2 + Piece)
        var larger = newText(room)
        addBytes(larger, readRawData(result), len)
        addBytes(larger, piece, n)
        result = larger
    if n < wanted: break

proc readFile*(f: CFile): string = readBytes(f, high(int))

proc cFseek(f: CFile; offset: int64; whence: cint): cint {.importc: "fseek", header: "<stdio.h>".}
proc cFtell(f: CFile): int64 {.importc: "ftell", header: "<stdio.h>".}
proc cSetvbuf(f: CFile; buffer: pointer; mode: cint; size: csize_t): cint {.importc: "setvbuf", header: "<stdio.h>".}
proc cTmpfile(): CFile {.importc: "tmpfile", header: "<stdio.h>".}
var cUnbuffered {.importc: "_IONBF", header: "<stdio.h>".}: cint
var cFullyBuffered {.importc: "_IOFBF", header: "<stdio.h>".}: cint
var cLineBuffered {.importc: "_IOLBF", header: "<stdio.h>".}: cint
var cSeekSet {.importc: "SEEK_SET", header: "<stdio.h>".}: cint
var cSeekCur {.importc: "SEEK_CUR", header: "<stdio.h>".}: cint
var cSeekEnd {.importc: "SEEK_END", header: "<stdio.h>".}: cint

proc unreadByte*(f: CFile; c: int) =
  when defined(lengi): discard cFseek(f, -1, cSeekCur)
  else: discard cUngetc(cint(c), f)

proc openTemporary*(): CFile =
  when defined(lengi): openFile("/tmp/lua_temporary", "w+") else: cTmpfile()

proc seek*(f: CFile; offset: int64; whence: int): bool =
  ## `whence`: 0 from the start, 1 from the position, 2 from the end.
  cFseek(f, offset, (if whence == 0: cSeekSet elif whence == 1: cSeekCur else: cSeekEnd)) == cint(0)

proc position*(f: CFile): int64 = cFtell(f)

when defined(posix) and not defined(lengi):
  from std/posix/posix import Stat, fstat, S_ISREG
  proc descriptor(f: CFile): cint {.importc: "fileno", header: "<stdio.h>".}

proc readRemaining*(f: CFile): string =
  ## Use the size of a regular file as a hint for read("a"). The stream can still grow or shrink.
  var expected = 1 shl 16
  when defined(posix) and not defined(lengi):
    var st {.noinit.}: Stat
    if fstat(descriptor(f), st) == 0 and S_ISREG(st.st_mode) and int64(st.st_size) > 4096:
      let pos = position(f)
      if pos >= 0:
        # Limit the reservation for sparse files.
        let size = int(min(int64(st.st_size) - pos, 16'i64 shl 20))
        if size > 4096 and hasMemory(size): expected = size
    clearErrno()  # A failed size hint is not a read error.
  result = readBytes(f, high(int), expected)

proc setBuffer*(f: CFile; mode: int; size: int64): bool =
  ## `mode`: 0 none, 1 full, 2 lines.
  let m = if mode == 0: cUnbuffered elif mode == 1: cFullyBuffered else: cLineBuffered
  when defined(lengi): result = m == m
  else: result = cSetvbuf(f, nil, m, cast[csize_t](size)) == cint(0)

proc readLineOf*(f: CFile; s: var string; keepsEnd = false): bool =
  ## Reads a line into the empty `s`. False if the file ended before the end of the line.
  const Piece = 256
  var buffer {.noinit.}: array[Piece + 1, char]
  var n = 0
  var c = 0
  while true:
    c = int(cGetcUnlocked(f))
    if c < 0 or c == ord('\n'): break
    if n == Piece:
      addBytes(s, cast[Text](addr buffer[0]), n)
      n = 0
    buffer[n] = char(c)
    inc n
  if keepsEnd and c == ord('\n'):
    buffer[n] = '\n'
    inc n
  if s.len == 0: s = textFrom(cast[Text](addr buffer[0]), n) else: addBytes(s, cast[Text](addr buffer[0]), n)
  result = c >= 0

proc cExit(code: cint) {.importc: "exit", header: "<stdlib.h>".}

proc exitWith*(code: int) =
  ## C closes and flushes its files.
  cExit(cint(code))
