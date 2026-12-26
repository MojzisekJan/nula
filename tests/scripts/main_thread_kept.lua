-- The main thread refers to itself through its global variables, a table, a hook and a closure.
local co, isMain = coroutine.running()
print(isMain)
X, string.thread = co, co
kept = {[co] = {co}}
kept.f = function() return co end
debug.sethook(function() end, "l")
debug.sethook()
collectgarbage()
print(X == kept.f(), kept[co][1] == co)
