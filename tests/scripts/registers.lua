-- The number of registers of a function, and the place that the message names.
local function try(name, source)
  local f, e = load(source, "=c")
  if f then
    local r = table.pack(pcall(f))
    print(name, r[1], r.n, r[1] and r[2] or tostring(r[2]))
  else print(name, (e:gsub(" near .*", ""))) end
end
for n = 246, 257 do
  local list = ("x,"):rep(n - 1) .. "x"
  try("arguments " .. n, "return select('#', " .. list .. ")")
  try("results " .. n, "return " .. list)
  try("concat " .. n, "local a = 'b' return " .. ("a .. "):rep(n - 100) .. "a")
  try("varargs " .. n, "local function f(...) return " .. list .. ", ... end return select('#', f(1, 2, 3))")
  try("last call " .. n, "return " .. list .. ", select(2, 1, 2, 3)")
  try("method " .. n, "local t = {m = function(...) return select('#', ...) end} return t:m(" .. list .. ")")
  try("fields " .. n, "local a = " .. ("{"):rep(n - 70) .. ("}"):rep(n - 70) .. " return #a")
end
local names = {} for i = 1, 200 do names[i] = "a" .. i end
local locals = "local " .. table.concat(names, ",") .. " = 1\n"
for n = 40, 56 do
  try("locals and " .. n, locals .. "return a1" .. (", a1"):rep(n))
  try("call " .. n, locals .. "local t = setmetatable({}, {__index = function(t, k) return k end, __add = function() return 'sum' end})\nreturn 1")
  try("sum " .. n, locals .. "do local function id(...) return ... end return select('#', id(" .. ("a1,"):rep(n) .. "a1)) end")
end
try("line", "local x = 1\n\nlocal function f()\n  return g(" .. ("x,"):rep(260) .. "x)\nend")
try("metamethods at the last register", "local m = setmetatable({}, {__add = function() return 'sum' end, __index = function(t, k) return k end, __concat = function() return 'joined' end})\n"
  .. "return select(-3, " .. ("0,"):rep(247) .. "m + 1, m.key, m .. 1)")
-- each target after the first is a level of nesting, and so are the values
for n = 194, 199 do local f, e = load(("a,"):rep(n - 1) .. "a = 1", "=c") print(n, f and "compiled" or e:match("^[^\n]*")) end
