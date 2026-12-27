# Compiling Lua without the Nula runtime

The experimental Linux x86-64 compiler translates a statically checked subset
of plain Lua 5.4 to Leng. The executable contains no Nula interpreter, Lua
bytecode or Lua runtime library. It can use the platform C library for
formatting, output and memory. No annotations are required.

## Build and run

Use Nimony and its matching `lengc`, together with GCC or a compatible C
compiler. Set `NIMONY` if needed. The build looks for `lengc` next to it.
Set `LENGC` and `CC` to override the compiler executables.

```sh
tools/build-compiler.sh
bin/lua compile tests/bench/fib.lua -o bin/fib
bin/fib
bin/lua compile tests/bench/sieve.lua -o bin/sieve
bin/sieve
bin/lua compile --emit-leng tests/bench/sieve.lua -o bin/sieve.c.nif
tests/compile.sh
```

With no `-o`, the compiler removes a final `.lua` suffix or adds `.out` for
other filenames. Emitting text Leng IR adds `.c.nif`. Choose a new output
path for each build. Existing files are never replaced. Use `bin/lua -- compile`
to run a script literally named `compile`.

Compilation skips `LUA_INIT` and never runs the source. Both output modes reject
unsupported constructs with a diagnostic. There is no interpreter fallback.
Running `bin/lua program.lua` still uses the ordinary interpreter.

## Supported code

- Initialized numeric locals with stable types, parallel assignment, integer
  arithmetic, floor division, remainder and bitwise operations. Floating-point
  addition, subtraction, multiplication and division use doubles.
- Integer comparisons, `if`, `elseif`, `while`, `repeat`, integer numeric
  `for` loops with either step direction, and `break`.
- Direct calls to top-level local functions with integer parameters and one
  integer result. Recursion uses the native stack and has different limits.
- Top-level `print` with numeric expressions and literal strings.
- Top-level local tables initialized with `{}` and used only as indexed flags.
  Writes must store literal booleans. Reads are restricted to truth tests,
  where absent entries and false entries have the same meaning. The compiler
  must prove a positive index range from constants or unchanged loop variables.
  It emits a zeroed byte array with `calloc` and releases it with `free`.
  No table representation or garbage collector is linked.

General tables, escaped closures, dynamic calls, coroutines, metatables,
`load` and most library functions are outside this subset. Supported code
does not reproduce Lua tracebacks. A zero integer divisor, a zero loop step
or an allocation failure exits with status 1.

## Inspecting a build

```sh
readelf -d bin/sieve | grep NEEDED
nm -u bin/sieve
```

The generated Leng calls C functions directly. The CLI runs `lengc c` and
compiles its C output with `-O3 -fwrapv -ffp-contract=off` to preserve signed
integer wraparound and separate floating-point operations.
