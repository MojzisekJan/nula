-- Arithmetic with numbers in strings, with the metamethods in their place, replaced and exchanged.
local function show(f, ...) print(pcall(f, ...)) end
local operations = {
  function(a, b) return a + b end, function(a, b) return a - b end, function(a, b) return a * b end,
  function(a, b) return a / b end, function(a, b) return a // b end, function(a, b) return a % b end,
  function(a, b) return a ^ b end, function(a, b) return a | b end,
  function(a) return a + "1" end, function(a) return a // 0 end, function(a) return a % 0.0 end, function(a) return -a end}
local values = {"10", " 0x10 ", "1e1", "-3", "3.5", "0", "", "x", 7, 2.5, 0, "9223372036854775807"}
for _, f in ipairs(operations) do
  for _, a in ipairs(values) do
    show(f, a, "3") show(f, "3", a) show(f, a, 2) show(f, 2, a)
  end
end
show(function() return "1" + {} end)
show(function() return {} + "1" end)
show(function() return "1" + setmetatable({}, {__add = function(a, b) return "table", a end}) end)
local events = {}
debug.sethook(function(event) local name = debug.getinfo(2, "n").name if name then events[#events + 1] = event .. " " .. name end end, "cr")
local sum = "1" + "2"
debug.sethook()
print(sum, table.concat(events, ","))
local meta = getmetatable("")
local add, sub = meta.__add, meta.__sub
meta.__add = sub print("10" + "3", "10" - "3")
meta.__add = function(a, b) return a .. "&" .. b end print("10" + "3", "10" + 3, 10 + "3")
meta.__add = nil show(function() return "10" + "3" end)
meta.__add = add print("10" + "3", add("10", 3), pcall(add, "x", 1))
print(pcall(function() return "1" // "0" end)) print(pcall(function() return "1" % 0 end)) print(pcall(function() return "1" // {} end))
print("1" // 0.0, "7" % "4", -"3", -"0x10", "2" ^ "3", 1 / "2") print(pcall(function() return -"x" end)) print(pcall(function() return "x" .. 1 + "y" end))
local kinds = {} for name in pairs(getmetatable("")) do kinds[#kinds + 1] = name end table.sort(kinds) print(table.concat(kinds, " "))
print(pcall(function() return {[nil] = 1} end)) print(pcall(function() return {1,
  [0 / 0] = 2} end))
