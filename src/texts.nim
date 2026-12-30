# Short texts that were made a short time ago.
#
# Programs cut the same names, digits and single characters out of their input again and again. A place in the list below
# depends only on the bytes, and it keeps the last text that was put there. If it has the same bytes, no memory and no copy is
# needed, and as the key of a table the object is found by its address.

{.feature: "lenientnils".}
{.feature: "assumeSync".}

import value, bytes

const
  Places = 512
  Short = 16

type Place = object
  first, last: uint64           ## the first and the last 8 bytes, they overlap in a text of less than 16
  len: int
  text: StrObj

var places: array[Places, Place]

proc load8(p: Text; i: int): uint64 {.inline.} =
  var u {.noinit.}: uint64
  copyMem(addr u, addr p[i], 8)
  result = u

proc load4(p: Text; i: int): uint64 {.inline.} =
  var u {.noinit.}: uint32
  copyMem(addr u, addr p[i], 4)
  result = uint64(u)

proc cutText*(p: Text; len: int): Value =
  ## The `len` characters at `p`.
  if len <= 0 or len > Short: return vStr(textFrom(p, len))
  var first = 0'u64
  var last = 0'u64
  if len >= 8:
    first = load8(p, 0)
    last = load8(p, len - 8)
  elif len >= 4:
    first = load4(p, 0)
    last = load4(p, len - 4)
  else:
    first = uint64(ord(p[0])) or (uint64(ord(p[len div 2])) shl 8)
    last = uint64(ord(p[len - 1]))
  let mixed = (first xor (last * 0x9E3779B97F4A7C15'u64) xor uint64(len)) * 0xD6E8FEB86659FD93'u64
  let place = addr places[int(mixed shr 55)]
  if place.first != first or place.last != last or place.len != len:
    place.first = first
    place.last = last
    place.len = len
    place.text = newStr(textFrom(p, len))
  result = vStr(place.text)

proc shortText*(s: string): Value =
  ## For fixed texts that a program asks for again and again.
  cutText(readRawData(s), s.len)

# ---- results of unknown length ----

const KeptScratch = 4096

var scratch: string

proc takeScratch*(): string =
  ## An empty string with room that an earlier result has left. `finished` gives the room back.
  result = move(scratch)
  shrink(result, 0)

proc finished*(s: sink string): Value =
  ## The text of `s` without unused room, except behind a long one.
  if s.len > KeptScratch: return vStr(s)
  result = vStr(textFrom(readRawData(s), s.len))
  scratch = s

proc dropCutTexts*() =
  scratch = ""
  for i in 0 ..< Places:
    places[i].text = nil
    places[i].len = 0
