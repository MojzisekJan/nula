-- pcall closes the variables of a function with an error: the results of __close go nowhere, whatever ran there before.
local log = {}
local function closing(name)
  return setmetatable({}, {__close = function(_, e) log[#log + 1] = name .. ':' .. tostring(e) return 'lost' end})
end

local indexed = setmetatable({}, {__index = function(_, k) return k .. '!' end})
local function deep(n) if n == 0 then return indexed.field .. #log end return (deep(n - 1)) end

local function fails()
  local a <close> = closing 'a'
  local b <close> = closing 'b'
  error('stop', 0)
end

for round = 1, 3 do
  print(deep(5), pcall(fails))            -- the frames of `deep` are used again by pcall
  print(select('#', pcall(fails)), table.concat(log, ' '))
end

local co = coroutine.wrap(function()
  local first = deep(3)
  local ok, message = pcall(function()
    local c <close> = setmetatable({}, {__close = function() coroutine.yield('closing') return indexed.x end})
    error('inside', 0)
  end)
  return first, ok, message
end)
print(co())
print(co())

local thread = coroutine.create(function() local d <close> = closing 'd' coroutine.yield(indexed.y) end)
print(coroutine.resume(thread))
print(coroutine.close(thread), log[#log])

-- instructions that call a metamethod and do more than write one register
local m = setmetatable({}, {
  __eq = function() return 1 end, __lt = function() return nil end, __le = function() return 'x' end,
  __concat = function(a, b) return (type(a) == 'string' and a or 'm') .. '+' .. (type(b) == 'string' and b or 'm') end,
  __len = function() return 'long' end, __unm = function() return 'minus' end, __bnot = function() return 'not' end,
  __shl = function() return 'shl' end, __pow = function() return 'pow' end, __call = function(_, x) return x end})
local n = setmetatable({}, getmetatable(m))
print(m == n, m ~= n, m < n, m <= n, m > n, not (m >= n), 'a' .. m .. 'b' .. 1, #m, -m, ~m, m << 1, 2 ^ m, m(7))

-- in a new coroutine, where no function ran at the depth of the pcall before
print(coroutine.wrap(function()
  return pcall(function()
    local e <close> = setmetatable({}, {__close = function() return 1 end})
    error('new', 0)
  end)
end)())
print(coroutine.wrap(function()
  local function read() return indexed.z end
  local z = read()
  local ok, message = pcall(function()
    local e <close> = setmetatable({}, {__close = function() return 1 end})
    error('used', 0)
  end)
  return z, ok, message
end)())
