local total = 0
local function work(i) return i % 7 end
local function fail(i) if i % 2 == 0 then error("even", 0) end return i end
local function deeper(n) if n == 0 then error({code = 5}) end return deeper(n - 1) + 1 end
local function handler(e) return e end
for i = 1, 1500000 do
  local ok, v = pcall(work, i)
  total = total + v
end
for i = 1, 400000 do
  local ok, v = pcall(fail, i)
  if not ok then total = total + #v end
end
for i = 1, 100000 do
  local ok, e = pcall(deeper, 10)
  total = total + e.code
  ok, e = xpcall(work, handler, i)
  ok, e = pcall(string.rep)             -- an error of a library function
  total = total + #e
end
print(total)
