-- Names with a zero byte in messages, the order of the checks of fmod, a module that is a function.
local t = {}
print(pcall(function() return t["a\0b"].x end))
print(pcall(function() t["a\0b"]() end))
print(pcall(function() t["a\0b"].x = 1 end))
print(pcall(function() return "a\0b" .. {} end))
print(pcall(function() return ("a\0b").x.y end))
print(pcall(function() _ENV["g\0h"]() end))
print(pcall(function() t:a() end))
print(pcall(math.fmod, 1)) print(pcall(math.fmod, "x", 2)) print(pcall(math.fmod, 3, 0)) print(pcall(math.fmod, 3.5, "1"))
package.loaded["a.module"] = function(text) print(debug.traceback(text)) return 1 end
local upvalue = package.loaded["a.module"]
local function call() upvalue("called") return 1 end
call()
