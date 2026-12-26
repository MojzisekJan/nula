-- string.dump and load of binary chunks: all kinds of constants, functions inside functions, damaged data.
local write = print
local function print(...)
  local list = table.pack(...)
  for i = 1, list.n do list[i] = #tostring(list[i]) > 200 and "long text" or tostring(list[i]):gsub("0x%x+", "ADDRESS") end
  write(table.concat(list, "\t"))
end
local function outer(a, ...)
  local i, f, s, t, n, l = 1234567890123, 0.1, "text\0text", true, nil, ("a long text "):rep(5) .. "that is longer than the texts that are shared between chunks"
  local function inner(b)
    local function innermost() return a + b, i end
    return innermost
  end
  return inner(2), i, f, s, t, n, l, false, -7, 1e300, math.mininteger, ...
end
for _, strip in ipairs {false, true} do
  local code = string.dump(outer, strip)
  local copy = assert(load(code, "copy", "b"))
  local results = table.pack(copy(1, "more", "values"))
  print(results.n, results[1](), table.concat({results[2], results[3], results[4], #results[7], results[9], results[10], results[11], results[12]}, " "))
  print(pcall(copy, {}))
  print(select(2, pcall(results[1])))
  local info = debug.getinfo(copy, "SlLu")
  print(info.linedefined, info.lastlinedefined, info.short_src, info.nups, info.nparams, info.isvararg, info.activelines and next(info.activelines) ~= nil)
  print(debug.getlocal(copy, 1), debug.getupvalue(copy, 1))
  print(load(code, "copy", "t"))
  print(#string.dump(copy, strip) == #code)
end
local code = string.dump(function() return function() return 1, 2.5, "x" end end)
print(select("#", load(code)()()), load(code, "x", "bt", {})()())
for n = 1, #code - 1 do assert(not load(code:sub(1, n), "cut"), n) end
print(load("\27", "short")) print(load("\27Lua", "short")) print(load("\27Lux", "=other"))
print(load("\27Lua\x53\0\x19\x93\r\n\x1a\n", "=version")) print(load("\27Lua\x54\1\x19\x93\r\n\x1a\n", "=format"))
print(load("\27Lua\x54\0\x19\x93\r\n\x1a ", "=corrupted")) print(load("\27Lua\x54\0\x19\x93\r\n\x1a\n\5\8\8", "=sizes"))
print(pcall(string.dump, print)) print(pcall(string.dump, 1))
-- a file with a first line that is skipped
local name = os.tmpname()
local f = io.open(name, "wb") f:write("#!/usr/bin/lua\n", code) f:close()
print(loadfile(name)()()) print(select("#", loadfile(name, "t")))
f = io.open(name, "wb") f:write("# only a comment") f:close() print(loadfile(name)())
f = io.open(name, "wb") f:write("\xef\xbb\xbf# mark\nreturn ...") f:close() print(loadfile(name)(1, 2), pcall(dofile, name))
f = io.open(name, "wb") f:write("return x") f:close() print(loadfile(name, "t", {x = "from the environment"})())
os.remove(name)
local code = string.dump(function() end)
for _, at in ipairs {14, 15, 16, 24} do print(load(code:sub(1, at - 1) .. "x" .. code:sub(at + 1), "=damaged")) end
