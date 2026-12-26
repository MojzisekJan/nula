local function counter(step)
  local n = 0
  return function() n = n + step return n end
end
local total = 0
for i = 1, 300000 do
  local c = counter(i % 5)
  c() c()
  total = total + c()
end
local add = counter(1)
for i = 1, 5000000 do total = total + add() end
print(total)
