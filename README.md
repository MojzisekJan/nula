# nula

nula is an implementation of Lua 5.4 in [Nimony](https://github.com/nim-lang/nimony). It consists of the program `lua` and a module
for running Lua inside a Nimony program.

- the whole language: integers and floats, closures, metatables, coroutines, `goto`, `<const>` and `<close>`, finalizers, weak
  tables
- all standard libraries: basic, `coroutine`, `package`, `string`, `utf8`, `table`, `math`, `io`, `os`, `debug`
- the program `lua` with the options and the interactive mode of the reference implementation
- a [module for Nimony programs](doc/embedding.md), with or without access to files

It passes the official test suite of Lua 5.4.9, except for 11 lines of `gc.lua` that expect garbage to stay in memory.
Across 30 public libraries, the Linux static PIE build used a median of 67% of the reference interpreter’s
user-mode cycles. See [speed and memory](doc/performance.md) for both builds and the effect of linking.

## Example

```nim
import std/syncio
import nula

var lua = newLua()
if lua.run("function area(w, h) return w * h end"):
  echo lua.call("area", [toLua(6), toLua(7)]).toInt
else:
  echo lua.error
lua.close()
```

## Build

The build requires Nimony and a C compiler. Linux on x86-64 and macOS on ARM are tested.

```
nimony c --mm:orc -d:release -o:bin/lua src/lua.nim
bin/lua script.lua
```

On Linux with GCC and static libc and libm available, the optional static PIE build can reduce startup RSS.
It produces a larger executable. Rebuild it to pick up library fixes. This option applies only to the CLI.

```sh
nimony c --mm:orc -d:release -d:nulaStatic -o:bin/lua-static src/lua.nim
```

## Compile a Lua script

On Linux x86-64 the experimental [Lua compiler](doc/compile.md) translates a
subset of plain Lua through Leng. It produces native executables without the
Nula interpreter or a Lua library. All 23 [benchmark scripts](tests/bench)
compile without source changes. The compiler specializes stable types and
can emit native code with tagged values for more dynamic programs. It can
bundle local Lua modules referenced by name. For programs that generate
Lua source at run time, [`--dynamic-load`](doc/compile.md#compiling-new-source-at-run-time)
enables a separate compiler worker and requires a local toolchain. In this
mode the native executable can also save and reload functions in a
[private format](doc/compile.md#saving-and-reloading-functions). See the
[measurements](doc/performance.md#native-compilation) and
[limitations](doc/compile.md#general-native-code).

```sh
tools/build-compiler.sh
bin/lua compile tests/bench/sieve.lua -o bin/sieve
bin/sieve
```

## Differences from the reference implementation

- There is no C API, so libraries written in C cannot be loaded.
- Garbage is freed as soon as nothing refers to it. A collection only looks for cycles, so the modes and most parameters of
  `collectgarbage` have no effect.
- `string.dump` has its own format.
- With `os.setlocale` only the decimal point of numbers changes. Texts are compared by their bytes, and `string.upper`,
  `string.lower` and the classes of patterns know the letters of ASCII only.
- Very deep recursion stops at another depth or with another message, and a stack traceback can differ in details.

## Tests

The first command compares the output of each script with the reference implementation. The second one runs the official test suite,
which is not part of this repository. `checks.nim` tests the module, `units.nim` the lexer, the code generator, numbers, tables, patterns
and the collector on their own. The last command compares the speed and memory of the programs in `tests/bench` and needs `perf`.

```
nimony c -o:bin/runner tests/runner.nim && mkdir -p bin/scratch
bin/runner /path/to/lua $PWD/bin/lua $PWD/bin/scratch $PWD/tests/scripts/*.lua
tests/official.sh /path/to/lua-5.4.9-tests bin/lua
nimony c --mm:orc -r tests/module/checks.nim
nimony c --mm:orc -r tests/module/units.nim
tests/bench.sh /path/to/lua bin/lua
```

## License

MIT, see [license.txt](license.txt). Lua is designed and implemented by Lua.org, PUC-Rio.
