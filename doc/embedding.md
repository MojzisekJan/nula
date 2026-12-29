# Lua in a Nimony program

The module `src/nula.nim` is all that a program needs. Compile with `--mm:orc` and name the folder:

```
nimony c --mm:orc -d:release --path:/path/to/nula/src game.nim
```

## A complete example

```nim
import std/syncio
import nula

proc damage(L: State; base, n: int): int {.nimcall, raises.} =
  let power = intArg(L, base, n, 1)
  let armor = intArg(L, base, n, 2)
  push(L, toLua(max(power - armor, 0)))
  result = 1            # the number of results

const Script = """
config = { name = "marsh hen", hp = 30 }

function hit(power)
  config.hp = config.hp - damage(power, 4)
  return string.format("%s has %d hp", config.name, config.hp)
end
"""

var lua = newLua()
lua.put("damage", damage)
if not lua.run(Script, "game.lua"): echo lua.error
echo lua.call("hit", [toLua(10)]).toText        # marsh hen has 24 hp
echo lua["config"]["hp"].toInt                  # 24
lua.close()
```

`tests/module/game.nim` is a longer version.

## Start and end

| Call | Meaning |
|---|---|
| `newLua()` | an interpreter whose scripts have no access to files, other programs, `os`, `debug` and `require` |
| `newLua(accessAll)` | with all libraries |
| `lua.close()` | runs the finalizers that are left and frees the memory |

A program can have several interpreters. They share nothing, but all of them must be used from the same thread.

## Running code

`lua.run(code, name)` compiles and runs a text, `lua.runFile(path)` a file. Both return false if there is an error, and `lua.error`
has its message with file and line. `name` is the name of the script in messages. Global variables and functions stay until `close`.

`lua.call(name, arguments)` calls a global function and gives its first result, `lua.callAll(f, arguments)` gives all of them. If
there is an error, the result is `nil` or empty and `lua.error` is not. An error never ends the program, and the interpreter can be
used after it.

## Values

| To Lua | From Lua |
|---|---|
| `toLua(5)` | `v.toInt`, `v.toInt(-1)` with a value for the case that it is no integer |
| `toLua(0.5)` | `v.toFloat` |
| `toLua("text")` | `v.toText` |
| `toLua(true)` | `v.toBool`, false only for `nil` and `false` |
| `vNil()` | `v.isNil` |
| `lua.newTable()` | `v.isTable`, `v["key"]`, `v[1]`, `v.len` |

`t.put("key", v)` and `t.put(1, v)` change a table, `lua.put("name", v)` a global variable, `lua["name"]` reads one. These calls use
no metamethods. A missing entry is `nil`, so `lua["config"]["window"]["width"].toInt(800)` is safe even if there is no `config`.

Values count references like other objects of Nimony. The program can keep a table or a function as long as it wants, up to `close`.
There is one exception: a table with a finalizer, `__gc`, and entries of weak tables. A collection only sees what Lua itself can
reach, so put such a value in a global variable or a table as well.

## Procs for Lua

A proc that Lua can call has the form of `damage` above. `n` is the number of arguments. The proc pushes its results in their order
and returns how many there are.

`intArg`, `floatArg` and `textArg` read an argument, counted from 1. A wrong type is an error in the script, with the message that
the functions of Lua give: `game.lua:4: bad argument #1 to 'damage' (number expected, got string)`. `arg` gives any value, `nil` if
it is absent. `raiseError(L, message)` reports an error of your own. All of them need `raises` in the proc.

The proc can call Lua again. If it uses a global variable of the program, Nimony asks for a lock or for
`{.feature: "assumeSync".}` at the start of the file. The second is right as long as only one thread uses Lua.

## Scripts of other people

With `newLua()` a script cannot read or write files, start programs, load modules or run compiled code. It can still print, run
forever and use all the memory. Run scripts that you do not trust in a process with limits of its own.

## Memory of the program

While an interpreter exists, Nimony does not look for cycles by itself. Lua starts the search when the memory in use has doubled,
from 8 MB on. This also covers the objects of the program. A program that makes many cycles without running Lua can call
`GC_fullCollect()`. When the last interpreter is closed, Nimony looks for cycles by itself again. This also holds for a program that
had turned that off with `GC_disableOrc()`, which then has to do it again.
