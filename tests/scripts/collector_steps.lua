-- Steps of the collector end a collection at some time, and only that step gives true.
collectgarbage("incremental")
local finalized, weak = 0, setmetatable({}, {__mode = "k"})
local function garbage() local t = setmetatable({}, {__gc = function() finalized = finalized + 1 end}) weak[t] = true t[1] = t end
garbage()
repeat until collectgarbage("step")
repeat until collectgarbage("step")
print(finalized, next(weak))
local data = {}
for i = 1, 100000 do data[i] = {i} end
collectgarbage()
garbage()
print(collectgarbage("step"), collectgarbage("step", 1))
repeat until collectgarbage("step", 100)
repeat until collectgarbage("step", 100)
print(finalized, next(weak), #data)
print(collectgarbage("step", 100000))
