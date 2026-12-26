local name, total = os.tmpname(), 0
local f = assert(io.open(name, "w"))
for i = 1, 100000 do f:write("line ", i, " with some text ", i * 0.5, "\n") end
f:close()
for round = 1, 2 do for line in io.lines(name) do total = total + #line end end
for round = 1, 2 do
  f = io.open(name)
  while true do
    local line = f:read("L")
    if not line then break end
    total = total + #line
  end
  f:seek("set")
  for block in f:lines(4096) do total = total + #block end
  f:seek("set")
  total = total + #f:read("a")
  f:close()
end
f = io.open(name, "w")
for i = 1, 100000 do f:write(i, " ", i / 4, "\n") end
f:close()
f = io.open(name)
while true do
  local a, b = f:read("n", "n")
  if not a then break end
  total = total + a + b
end
f:close()
os.remove(name)
print(total)
