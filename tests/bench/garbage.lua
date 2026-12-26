local function tree(depth)
  if depth == 0 then return {} end
  return {tree(depth - 1), tree(depth - 1)}
end
local function check(t) if t[1] then return 1 + check(t[1]) + check(t[2]) end return 1 end
local total = 0
local long = tree(16)
for i = 1, 40 do total = total + check(tree(12)) end
for i = 1, 200000 do
  local a = {value = i}
  local b = {other = a}
  a.other = b                       -- a cycle
  total = total + b.other.value % 3
end
print(total + check(long))
