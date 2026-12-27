local t = {}
for i = 1, 200000 do t[i] = (i * 7919) % 200003 end
table.sort(t, function(a, b) return a > b end)
print(#t, t[1], t[#t])
