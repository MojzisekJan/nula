-- Too much nesting in a source text is an error of the function that loads it, so the message handler sees it.
local function handled(m) return "handled " .. tostring(m) end
local deep = "return " .. ("("):rep(300) .. "1" .. (")"):rep(300)
local wrong = "return ("
local name = os.tmpname()
local f = io.open(name, "w") f:write(deep) f:close()

for _, code in ipairs {deep, wrong, ("{"):rep(300), "a" .. (",a"):rep(250) .. " = 1", ("do "):rep(300)} do
  print(load(code, "=code"))
  print(xpcall(load, handled, code, "=code"))
  print(xpcall(function() return load(code, "=code") end, handled))
  print(xpcall(function() return select(2, pcall(load, code, "=code")) end, handled))
  print(xpcall(function() return coroutine.wrap(load)(code, "=code") end, handled))
end
print(xpcall(loadfile, handled, name))
print(pcall(loadfile, name))
print(xpcall(dofile, handled, name))
print(pcall(dofile, name))
print(xpcall(load, function() return 7 end, deep))
print(xpcall(load, function(m) error(m .. "!", 0) end, deep))
print(xpcall(load, function() local x = nil + 1 end, deep))

package.path = name
local function hide(m) return (tostring(m):gsub(name:gsub("%p", "%%%0"), "FILE")) end
print(hide(select(2, xpcall(require, handled, "deep"))))
print(hide(select(2, pcall(require, "deep"))))
print(hide(select(2, xpcall(require, function() return {} end, "deep")))== "table")
os.remove(name)
print(load(deep, "=code"))
