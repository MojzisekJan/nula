-- numerals as text: short ones are converted without the C library and have to give the same number
local texts = {'12.5', '-12.5', '0.1', '.5', '5.', '-0.0', '0.000000000000001', '123456789012345', '123456789.012345',
  '999999999999999.0', '0.999999999999999', '1234567890123456.0', '0.1234567890123456', '9007199254740993.0', '3.14159265358979',
  ' 1.25 ', '1.25e2', '1e-3', '1.5E+10', '4.35', '0.30', '2.675', '1.005', '1e', '.', '-', '1.2.3', '1.5x', '', ' ', '0x1.8p1',
  '00000000000000000001.5', '1e400', '-1e400', '4.9e-324'}
for _, s in ipairs(texts) do
  local n = tonumber(s)
  print(s, n and string.format('%a', n), n and math.type(n), n and 1 / n)
end
local x = 1
for i = 1, 3000 do
  x = (x * 16807) % 2147483647
  local s = string.format('%d.%0' .. (i % 9 + 1) .. 'd', x % 100000, x % 10 ^ (i % 9 + 1))
  local n, m = tonumber(s), load('return ' .. s)()
  if n ~= m or string.format('%.' .. (i % 9 + 1) .. 'f', n) ~= s then print('other number', s, n, m) end
end
print(string.format('%q', 'a"b\\c\nd\0e\0001\r\127\200 end'), string.format('%q', ''), string.format('%q', '\n'))
print(('x(a(b)c)y(d)'):match('%b()'), ('x.a.b'):match('%b.b'), ('[a]'):match('%b[]'), ('(a'):find('%b()'),
  ('(a)(b)'):gsub('%b()', '<%0>'), (('((x)) y'):gsub('(%b())', '%1%1')), pcall(string.match, 'a', '%b('), ('x%a%'):match('%b%%'))
print(('abc'):gsub('%w', {a = 1, b = false, c = 'z'}),
  ('abc'):gsub('%w', setmetatable({a = 'q'}, {__index = function(_, k) return k .. k end})))
for a, b, c in function(s, c) if c < 3 then return c + 1, s end end, 'state', 0 do print(a, b, c) end
for a, b in setmetatable({}, {__call = function(_, s, c) if c < 2 then return c + 1 end end}), 0, 0 do print(a, b) end
for p, c in utf8.codes('a\u{20AC}b') do print(p, c) end
