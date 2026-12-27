local file = assert(io.tmpfile())
local block = ("ABCD\0xyz"):rep(8192)
for i = 1, 64 do assert(file:write(block)) end
local total = 0
for pass = 1, 50 do
  assert(file:seek("set", pass))
  local data = assert(file:read("a"))
  assert(#data == 4194304 - pass and data:sub(-8) == "ABCD\0xyz")
  total = total + #data
end
assert(file:close())
print(total)
