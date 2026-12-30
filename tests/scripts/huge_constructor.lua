-- A constructor with more items than 65536 pieces of 50.
local n = 65536 * 50 + 60
local t = assert(load("return {" .. ("1,"):rep(n - 60) .. ("2,"):rep(60) .. "select(2, 3, 4, 5)}"))()
print(#t, t[1], t[60], t[65536 * 50], t[65536 * 50 + 1], t[n], t[n + 1], t[n + 2], t[n + 3])
