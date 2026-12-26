print(0, 1, 007, 0xff, 0XA, 0x7fffffffffffffff, 0xffffffffffffffff, 0x1ffffffffffffffff)
print(9223372036854775807, 9223372036854775808, 1e3, 1E-2, .5, 3., 0x.8p1, 0xA.8, 0x1p-2, 0x1P+4)
print("a\tb\\\"\'\65\065\x41\u{48}\u{20AC}\z
       end", 'single "quotes"', "line\
break")
print([[long
string]], [==[
first newline dropped ]] ]=] ]==], #[[

]])
print("\0abc" == "\0abc", #"\0abc", "\u{7FFFFFFF}" ~= "")
--[[ long
comment ]] print("after comment") --[==[ another ]] ]==] print("again")
print(1//1, 1.0//1, -0.0, 0.0, 1e15, 1e16, 1e100, 123456789012345678)
