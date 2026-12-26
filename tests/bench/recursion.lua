local function depth(n) if n == 0 then return 0 end return 1 + depth(n - 1) end
local function ack(m, n)
  if m == 0 then return n + 1 end
  if n == 0 then return ack(m - 1, 1) end
  return ack(m - 1, ack(m, n - 1))
end
local function loop(n, s) if n == 0 then return s end return loop(n - 1, s + n % 3) end
local total = 0
for i = 1, 25 do total = total + depth(150000) end
total = total + ack(2, 700) + ack(3, 7)
total = total + loop(5000000, 0)
local moves = 0
local function hanoi(n, a, b, c) if n > 0 then hanoi(n - 1, a, c, b) moves = moves + 1 hanoi(n - 1, c, b, a) end end
hanoi(19, "a", "b", "c")
print(total, moves)
