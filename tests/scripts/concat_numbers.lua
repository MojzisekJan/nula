-- The length of the text of an integer is computed before the text is written.
local list = {0, -0, 1, -1, math.maxinteger, math.mininteger}
local p = 1
for _ = 1, 18 do
  p = p * 10
  for _, i in ipairs {p - 1, p, -p + 1, -p} do list[#list + 1] = i end
end
for _, i in ipairs(list) do
  local s = "<" .. i .. "|" .. i .. ">"
  assert(s == "<" .. tostring(i) .. "|" .. string.format("%d", i) .. ">", s)
  assert(tostring(i) == i .. "" and #(i .. "") == #tostring(i))
end
print(1 .. 2, -1 .. "", 1.5 .. 3, 2 .. 1e100, -0.0 .. 0)
print(pcall(function() return 1 .. {} end))
