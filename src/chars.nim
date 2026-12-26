# Character classes, the same for every locale.

proc isDigit*(c: char): bool {.inline.} = c >= '0' and c <= '9'
proc isHexDigit*(c: char): bool {.inline.} =
  isDigit(c) or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')
proc isLetter*(c: char): bool {.inline.} =
  (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or c == '_'
proc isSpace*(c: char): bool {.inline.} = c == ' ' or (c >= '\t' and c <= '\r')
proc isPrintable*(c: char): bool {.inline.} = c >= ' ' and c <= '~'

proc hexValue*(c: char): int =
  if isDigit(c): ord(c) - ord('0')
  elif c >= 'a': ord(c) - ord('a') + 10
  else: ord(c) - ord('A') + 10
