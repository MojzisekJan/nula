-- Errors of the allocator. A second interpreter with little memory runs the texts.
local program, name = arg[-1], os.tmpname()
local function run(title, code, limit)
  local f = assert(io.open(name, "w")) f:write(code) f:close()
  f = io.popen(("ulimit -v %d; '%s' %s 2>&1"):format(limit, program, name))
  local out = f:read("a") f:close()
  print("--- " .. title)
  io.write((out:gsub(program:gsub("%p", "%%%0"), "PROGRAM"):gsub(name:gsub("%p", "%%%0"), "SCRIPT")))
end

-- memory that is free again can be used
run("after an error", [[
local s = ("x"):rep(1 << 20)
for i = 1, 3 do
  local names = {}
  print(pcall(function() for i = 1, 1e9 do names["k" .. i] = i end end))
  names = nil
  collectgarbage()
  print(#(s .. s), #s:rep(8), #table.concat({s, s, s}), #s:upper())
end
]], 800000)

run("long constructor", [[
local n = 65536 * 50
local t = assert(load("return {" .. ("1,"):rep(n) .. "2}"))()
print(#t, t[1], t[n], t[n + 1])
]], 1000000)
os.remove(name)

