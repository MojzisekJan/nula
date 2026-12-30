for i = 1, 3 do for j = 1, 3 do if i * j == 4 then goto done end end end ::done::
do goto skip; print("skipped") ::skip:: end
do local i = 1 ::a:: if i > 3 then goto b end i = i + 1 goto a ::b:: print(i) end
local function f(x) if x == 1 then goto one elseif x == 2 then goto two else goto rest end
  ::one:: do return "one" end ::two:: do return "two" end ::rest:: return "rest" end
print(f(1), f(2), f(3))
while true do do goto out end end ::out::
do ::l:: end do ::l:: end print("ok")
for i = 1, 2 do goto continue ::continue:: end
print(load("goto\na")) print(load("do goto\n\na\n; local z ::a:: z = 1 end")) print(load("x = 1 break\n"))
