-- Lists, constants, arguments and results in numbers that do not fit in an instruction or in the stack.

-- large lists, more constants than an instruction can hold, long names
local many = {}
for i = 1, 70000 do many[i] = i end
local function count(...) local t = {...} return #t, t[70000], select("#", ...) end
print(count(table.unpack(many)))
print(#{table.unpack(many)}, #{0, table.unpack(many)})
local code = {"local o, t = ..., {} local a = 1, o.x, #t "}
for i = 1, 70000 do code[#code + 1] = "t[" .. i .. "]=" .. i .. ".5 " end
code[#code + 1] = "o.last = o:method(1) o.global = undefined o.sum = o.last + 70001.5 o['x' .. 70002.5] = o.last == 70003.5 return t[70000], o.last, o:method(2), global"
local o = {method = function(self, n) return n + 0.25 end, x = 1}
global = "a global"
print(assert(load(table.concat(code)))(o), o.sum)
for k, v in pairs(o) do if type(k) == "string" and k:find("^x7") then print(k, v) end end

-- arguments and results that do not fit in the stack
local list = {}
for i = 1, 600000 do list[i] = 0 end
local co = coroutine.create(function(...) coroutine.yield(...) end)
print(coroutine.isyieldable(co), select("#", coroutine.resume(co, table.unpack(list))))
print((function(...) return coroutine.resume(coroutine.create(function() return table.unpack(list) end)) end)(table.unpack(list)))
co = coroutine.create(function(...) coroutine.yield() return select("#", ...) end)
print(coroutine.resume(co, table.unpack(list))) print(coroutine.resume(co, table.unpack(list))) print(coroutine.status(co))
print(pcall(table.unpack, list, 1, 1e7))
