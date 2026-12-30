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
-- blocks of all sizes around those of the buffer
do
  local name = os.tmpname()
  local parts = {} for i = 1, 40000 do parts[i] = i end
  local text = table.concat(parts, " ")
  for _, size in ipairs {0, 1, 4095, 4096, 4097, 8192, 65535, 65536, 65537, 98304, 102400, #text} do
    local f = io.open(name, "wb") f:write(text:sub(1, size)) f:close()
    f = io.open(name, "rb") print(size, f:read("a") == text:sub(1, size), f:read("a") == "", f:read(1), f:read(0)) f:close()
    for _, block in ipairs {1000, 4096, 5000, 65536, 70000, 1 << 30} do
      f = io.open(name, "rb")
      local all, count = {}, 0
      while true do
        local s = f:read(block)
        if not s then break end
        assert(#s == block or #s == size - count) count = count + #s
        all[#all + 1] = s
      end
      assert(table.concat(all) == text:sub(1, size) and f:seek() == size) f:close()
    end
    local p = io.popen("head -c " .. size .. " " .. name) assert(p:read("a") == text:sub(1, size)) p:close()
  end
  os.remove(name)
end
