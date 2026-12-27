local hits, sum = 0, 0
debug.sethook(function() hits = hits + 1 end, "", 100)
for i = 1, 10000000 do sum = sum + i end
debug.sethook()
assert(hits > 0)
print(sum, hits)
