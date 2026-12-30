# Copying and searching of whole pieces of text.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

type Text* = ptr UncheckedArray[char]

# The C compiler takes the test of a kind for one that is mostly false. It would put the usual way of an instruction behind
# all the others, and then the code in use does not fit in the first cache.
when defined(lengi):
  template likely*(b: bool): bool = b
  template unlikely*(b: bool): bool = b
else:
  proc cExpect(value, usual: clong): clong {.importc: "__builtin_expect", nodecl.}
  template likely*(b: bool): bool = cExpect(clong(ord(b)), clong(1)) != clong(0)
  template unlikely*(b: bool): bool = cExpect(clong(ord(b)), clong(0)) != clong(0)

proc cMemchr(p: pointer; c: cint; n: csize_t): pointer {.importc: "memchr", header: "<string.h>".}
proc cMemcmp(a, b: pointer; n: csize_t): cint {.importc: "memcmp", header: "<string.h>".}

proc addBytes*(s: var string; p: Text; len: int) =
  ## `p` does not point into `s`.
  if len <= 0: return
  let old = s.len
  let place = beginStore(s, old + len, old)
  copyMem(place, p, len)
  endStore(s)

proc newText*(len: int): string {.inline.} =
  ## `beginStore` with this length then needs no other block. An empty string would get one of twice the length.
  newStringOfCap(len)

proc textFrom*(p: Text; len: int): string =
  result = newText(len)
  if len > 0:
    copyMem(beginStore(result, len), p, len)
    endStore(result)

proc indexOf*(p: Text; first, last: int; c: char): int =
  ## The place of `c` in first ..< last, or -1.
  if first >= last: return -1
  let found = cMemchr(addr p[first], cint(ord(c)), csize_t(last - first))
  result = if found == nil: -1 else: int(cast[uint](found) - cast[uint](p))

proc sameBytes*(a, b: Text; len: int): bool {.inline.} = len <= 0 or cMemcmp(a, b, csize_t(len)) == cint(0)

proc at*(p: Text; i: int): Text {.inline.} = cast[Text](addr p[i])

# ---- memory ----

const Reserve = 1 shl 26        ## bytes, more than what is allocated between two checks

proc cMalloc*(size: csize_t): pointer {.importc: "malloc", header: "<stdlib.h>".}
proc cRealloc*(p: pointer; size: csize_t): pointer {.importc: "realloc", header: "<stdlib.h>".}
proc cFree*(p: pointer) {.importc: "free", header: "<stdlib.h>".}

proc hasMemory*(size: int): bool =
  ## The allocator of Nimony ends the program if the system has no memory left, so what is large asks before.
  if size < 1 shl 20: return true
  if size > 1 shl 46: return false
  var p = cMalloc(csize_t(size + Reserve))
  if p == nil and getTotalMem() - getOccupiedMem() >= Reserve:
    # The allocator keeps what was freed. Most of the reserve is there, but nobody knows if in one piece.
    p = cMalloc(csize_t(size + Reserve div 4))
  result = p != nil
  cFree p
