local seed = 7
local function r(n) seed = (seed * 1103515245 + 12345) % 2147483648 return seed % n end
for _, n in ipairs{0, 1, 2, 3, 4, 5, 10, 99, 100, 101, 1000, 5000} do
  for _, m in ipairs{3, 100, 1000000} do
    for kind = 1, 4 do
      local a = {}
      for i = 1, n do
        local x = r(m)
        a[i] = kind == 1 and x or kind == 2 and x / 7 or kind == 3 and (i % 2 == 0 and x or x + 0.5) or "k" .. x
      end
      table.sort(a)
      local h = 0
      for i = 1, n do if i > 1 then assert(a[i - 1] <= a[i]) end h = (h * 31 + #tostring(a[i])) % 1000003 end
      io.write(n, " ", m, " ", kind, " ", h, "\n")
    end
  end
end
-- NaN has no order
for n = 2, 60 do
  local a = {}
  for i = 1, n do a[i] = i % 3 == 0 and 0 / 0 or (i * 7) % 11 end
  local ok, e = pcall(table.sort, a)
  io.write(n, " ", tostring(ok), " ", ok and "" or e)
  for i = 1, n do io.write(" ", (tostring(a[i]):gsub("-?nan", "nan"))) end
  io.write("\n")
end
print(pcall(table.sort, {1, "2", 3}))
print(pcall(table.sort, {"a", 2, "b"}))
print(pcall(table.sort, {true, false}))
