-- Reading the rest of a regular file must respect buffered input and the current position.
local f = assert(io.tmpfile())
local data = ("abc\0\n"):rep(3500) .. "end"
assert(f:write(data))
for _, pos in ipairs {0, 3, 4095, 4096, #data - 4096, #data, #data + 1} do
  assert(f:seek("set", pos) == pos)
  assert(f:read("a") == data:sub(pos + 1))
  assert(f:read("a") == "")
end
assert(f:seek("set") == 0)
assert(f:read(7) == data:sub(1, 7))
assert(f:read("*a") == data:sub(8))
assert(f:close())
print("ok")
