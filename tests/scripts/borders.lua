-- the length of tables that contain nil, after many changes
-- (without string keys, whose places the original chooses at random at every start)
local seed = 7
local function random(n) seed = (seed * 1103515245 + 12345) % 2147483648 return seed // 65536 % n end
local out = {}
for round = 1, 400 do
  local t
  local kind = random(5)
  if kind == 0 then t = {}
  elseif kind == 1 then t = {1, nil, 3, nil, 5}
  elseif kind == 2 then t = {nil, nil, 3}
  elseif kind == 3 then t = {nil, 2, nil, 4, nil, 6}
  else t = {select(random(6) + 1, 1, 2, nil, 4, nil, 6, nil)} end
  local s = {}
  for step = 1, random(40) do
    local op = random(6)
    if op <= 2 then t[random(40) + 1] = step
    elseif op == 3 then t[random(40) + 1] = nil
    elseif op == 4 then t[#t + 1] = step
    else t[#t] = nil end
    s[#s + 1] = #t
  end
  out[#out + 1] = table.concat(s, ",")
end
print(table.concat(out, "\n"))
local t = {}
for i = 1, 100 do t[i] = i end
for i = 100, 1, -3 do t[i] = nil; io.write(#t, " ") end
t = {[1] = 1, [2] = 2, [4] = 4, [1 << 62] = 1, [math.maxinteger] = 2}
print(#t)
