local i = 0
while i < 3 do i = i + 1 if i == 2 then goto continue end print("while", i) ::continue:: end
repeat local done = i >= 6; i = i + 1; print("repeat", i) until done
for i = 1, 3 do print(i) end
for i = 3, 1, -1 do print(i) end
for i = 1, 0 do print("never") end
for i = 1.0, 2, 0.5 do print(i) end
for i = 9223372036854775806, 9223372036854775807 do print(i) end
for i = -9223372036854775807, -9223372036854775807 - 1, -1 do print(i) end
for i = 1, 3.9 do print(i) end
for i = 3, 1.1, -1 do print(i) end
for i = 1, 1 / 0 do if i > 2 then break end print(i) end
for i = 1, -1 / 0 do print("never") end
for i = 1, 10 do for j = 1, 10 do if j == 2 then goto next end print(i, j) end ::next:: if i == 3 then break end end
do local x = 1; do local x = 2; print(x) end print(x) end
if false then elseif nil then else print("else") end
do
  local k = 0
  ::top:: k = k + 1
  if k < 3 then goto top end
  print(k)
end
local function f(n) while true do if n > 10 then return n end n = n * 2 end end
print(f(3))
for i = 1, 2 do local v; print(v); v = i end
while true do break end
repeat local a = 1 if a then break end until false
print(pcall(function() for i = 1, 10, 0 do end end))
print(pcall(function() for i = "a", 10 do end end))
print(pcall(function() for i = 1, {} do end end))
print(pcall(function() for i = 1, 2, "1" do end end))
