local sum, x = 0.0, 0.5
for i = 1, 5000000 do
  x = 3.7 * x * (1.0 - x)
  sum = sum + x / (i + 1.5)
end
print(sum)
