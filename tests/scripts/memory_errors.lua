-- Errors of the allocator. A second interpreter with little memory runs the texts.
local program, name = arg[-1], os.tmpname()
local function run(title, code, limit)
  local f = assert(io.open(name, "w")) f:write(code) f:close()
  f = io.popen(("ulimit -v %d; '%s' %s 2>&1"):format(limit, program, name))
  local out = f:read("a") f:close()
  print("--- " .. title)
  io.write((out:gsub(program:gsub("%p", "%%%0"), "PROGRAM"):gsub(name:gsub("%p", "%%%0"), "SCRIPT")))
end

-- no message handler is called
run("handler", [[
local function handled(m) return "handled " .. m end
local s = ("x"):rep(1 << 26)
print(xpcall(function() return s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s end, handled))
print(xpcall(string.rep, handled, s, 16))
print(xpcall(table.concat, handled, {s, s, s, s, s, s, s, s, s, s, s, s, s, s, s, s}))
print(xpcall(function() return s .. nil end, handled))
print(pcall(coroutine.wrap(function() return s:rep(16) end)))
return s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s .. s
]], 800000)

-- memory that is free again can be used
run("after an error", [[
local s = ("x"):rep(1 << 20)
for i = 1, 2 do
  local names = {}
  print(pcall(function() for i = 1, 1e9 do names["k" .. i] = i end end))
  names = nil
  collectgarbage()
  print(#(s .. s), #s:rep(8), #table.concat({s, s, s}), #s:upper())
end
]], 400000)

-- a table without a free node asks for memory before it grows
run("a full table", [[
local names, n = {}, 0
print(pcall(function() for i = 1, 1e9 do names["k" .. i] = i n = i end end))
print(n > 1000000)
]], 300000)

run("long constructor", [[
local n = 65536 * 50
local t = assert(load("return {" .. ("1,"):rep(n) .. "2}"))()
print(#t, t[1], t[n], t[n + 1])
]], 1000000)
os.remove(name)

-- the text makes the error, whoever raises it
local function handled(m) return "handled " .. tostring(m) end
print(xpcall(error, handled, "not enough memory", 0))
print(xpcall(error, handled, "not enough memory!", 0))
print(xpcall(function() error("not enough memory") end, handled))
print(pcall(coroutine.wrap(function() error("not enough memory", 0) end)))
print((xpcall(error, function() error("not enough memory", 0) end, "x")))
print(xpcall(function() pcall(error, "not enough memory", 0) error("next", 0) end, handled))
