-- The mode counts at the time of the collection, not when the metatable is set.
local meta = {}
local values, keys = setmetatable({}, meta), setmetatable({}, meta)
values[1] = {}
values.kept = meta
keys[{}] = 1
collectgarbage()
print(values[1] ~= nil, next(keys) ~= nil)
meta.__mode = "kv"
collectgarbage()
print(values[1], values.kept == meta, next(keys))
