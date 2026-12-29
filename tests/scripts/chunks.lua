-- load, loadfile, dofile, string.dump, require
print(load("return 1 + 1")())
print(load("syntax error here"))
print(load("x =", "=name"), load("x =", "@file.lua"))
print(type(load("error('a')", "a long text\nwith lines")))
print(pcall(load("error('a')", "a long text\nwith lines")))
local parts = {"return ", "1", " + ", "41"}
local i = 0
print(load(function() i = i + 1; return parts[i] end)())
print(load(function() error("reader") end))
print(load(function() return {} end))
local env = {y = 5}
print(load("return y", "c", "t", env)(), load("y = 6; return _ENV", "c", "bt", env)() == env, env.y)
print(load("return 1", "c", "b"))
print(load(string.dump(function() return 1 end), "c", "t"))
print(pcall(load, "return 1", "c", "x"))
print(load("\27Lua"))

-- dump
local up = 3
local function f(a, ...) local t = {a, ..., k = "v", 2.5}; for i = 1, 2 do a = a + i end return a, #t, up == g, t.k end
local g = load(string.dump(f), "g", "b")
print(pcall(g, 1, 2))
debug.setupvalue(g, 1, 10)
debug.upvaluejoin(g, 1, f, 1)
print(pcall(g, 1, 2))
local s = load(string.dump(load("local x = ... ; return x.y.z", "@file.lua"), true))
print(pcall(s, {}))
print(pcall(load(string.dump(load("local x = ... ; return x.y.z", "@file.lua"))), {}))
print(pcall(string.dump, print))
print(#string.dump(f) > #string.dump(f, true))
local d = string.dump(f)
for n = 1, #d - 1, 7 do assert(not load(d:sub(1, n), "cut", "b")) end

-- files
local name = os.tmpname()
local function write(text) local h = io.open(name, "w"); h:write(text); h:close() end
local function show(ok, m) print(ok, (tostring(m):gsub(name:gsub("%p", "%%%0"), "FILE"))) end
write("#!first line\nreturn ..., 'x', _ENV.v")
print(loadfile(name)("arg"))
print(loadfile(name, "t", {v = "value"})("arg"))
print(dofile(name))
write("return 1 +")
show(loadfile(name))
show(pcall(dofile, name))
write("\nerror('inside')")
show(pcall(dofile, name))
show(loadfile("/does/not/exist"))
write("# comment\n" .. string.dump(function() return "binary" end))
print(loadfile(name)())
print(loadfile(name, "t") == nil)

-- require
package.path = name
write("local n, file = ...; loads = (loads or 0) + 1; return {name = n, same = file == package.path}")
local m, extra = require "some.module"
print(m.name, m.same, extra == name, require "some.module" == m, loads, package.loaded["some.module"] == m)
package.preload.other = function(...) print(...) end
print(require "other", package.loaded.other)
print(select("#", require "string"), require "string" == string)
package.path = "./?.none;/x/?/y.lua"
package.cpath = "./?.no"
print(pcall(require, "a.b"))
print(package.searchpath("a.b", "./?.x;/?/z", ".", "+"))
print(package.config)
print(#package.searchers, type(package.loadlib))
table.insert(package.searchers, 1, function(n) if n == "virtual" then return function(...) return n .. "!" end, "data" end
  return "\n\tno virtual" end)
print(require "virtual")
print(pcall(require, "b"))
package.searchers = nil
print(pcall(require, "b"))
os.remove(name)
-- a name ends at a zero byte
print(load("x =", "ab\0cd")) print(load("x =", "=ab\0cd")) print(load("x =\0", nil)) print(load("\0x")) print(debug.getinfo(load("", "@ab\0cd"), "S").source)
