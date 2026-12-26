-- Structures that refer to themselves, which only the cycle collector can free.
local function build(n) local a = {} local b = {a} a[1] = b a.self = a
  local function f() return f, a end a.f = f return n end
for i = 1, 100 do build(i) end
collectgarbage() print("done")
