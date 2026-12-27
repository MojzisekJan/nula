local text = ("abc def, ghi\n"):rep(80000)
local result, count = text:gsub(".", function(c) return c end)
assert(result == text)
print(count)
