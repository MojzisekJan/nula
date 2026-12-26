# The example of doc/embedding.md.
import std/syncio
import ../../src/nula

proc damage(L: State; base, n: int): int {.nimcall, raises.} =
  let power = intArg(L, base, n, 1)
  let armor = intArg(L, base, n, 2)
  push(L, toLua(max(power - armor, 0)))
  result = 1            # the number of results

const Script = """
config = { name = "marsh hen", hp = 30, food = { "seeds", "reed" } }

function hit(power)
  config.hp = config.hp - damage(power, 4)
  return string.format("%s has %d hp", config.name, config.hp), config.hp
end

function broken() return config.nothing.name end
"""

proc main =
  var lua = newLua()
  lua.put("damage", damage)
  if not lua.run(Script, "game.lua"):
    echo lua.error
    return
  echo lua.call("hit", [toLua(10)]).toText
  let config = lua["config"]
  echo config["hp"].toInt, " ", config["food"][2].toText, " ", config["food"].len
  config.put("hp", toLua(100))
  for v in lua.callAll(lua["hit"], [toLua(5)]): echo (if v.kind == kStr: v.toText else: $v.toInt)

  discard lua.call("broken")
  echo lua.error
  discard lua.call("hit", [toLua("much")])
  echo lua.error
  discard lua.call("missing")
  echo lua.error
  lua.close()

main()
