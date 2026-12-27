# Compiling Lua without the Nula runtime

The experimental Linux x86-64 compiler translates a subset
of plain Lua 5.4 to Leng. The executable contains no Nula interpreter, Lua
bytecode or Lua runtime library. No annotations are required. The general
path embeds its own native helpers for dynamic operations and allocation.
Both paths use libc. Tests currently target Linux x86-64 with glibc and GCC.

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
bin/lua compile tests/bench/closures.lua -o bin/closures
bin/closures
bin/lua compile tests/bench/inserts.lua -o bin/inserts
bin/inserts
bin/lua compile --emit-leng tests/bench/inserts.lua -o bin/inserts.c.nif
bin/lua compile tests/bench/coroutines.lua -o bin/coroutines
bin/coroutines
LUA_REFERENCE=/path/to/lua5.4 tests/compile.sh
```

With no `-o`, the compiler removes a final `.lua` suffix or adds `.out` for
other filenames. Emitting text Leng IR adds `.c.nif`. Choose a new output
path for each build. Existing files are never replaced. Use `bin/lua -- compile`
to run a script literally named `compile`.

Compilation skips `LUA_INIT` and never runs the source. The compiler first
tries to specialize the entire chunk. If specialization fails, it lowers
the chunk again using tagged values. `--static-only` stops after the first
attempt and reports why specialization failed. Both paths support
`--emit-leng`. Running `bin/lua program.lua` still uses the interpreter.

## General native code

The compiler emits one Leng procedure per Lua function. Branches, loops,
local variables, jumps and returns are represented directly in Leng.
Calls use a function pointer, a closure environment and an argument array.
The caller consumes extra results immediately, expanding the last argument
or adjusting the result count as required. Captured variables share heap
cells. The generated code has no interpreter dispatch loop.

The `native*.h` sources in `src` are embedded in the CLI at build time.
The general path includes them via a Leng `emit` statement. GCC compiles
the helpers in the same translation unit as the program. The helpers
implement tagged arithmetic, tables, memory management, library operations
and protected calls. No extra object files or project headers are needed to
compile the emitted IR with the matching C backend.

- Tables combine dense integer slots and a hash map. They support aliases,
  cycles, methods, several metatable operators and iteration. As in Lua,
  programs should avoid depending on the order of `pairs` or the length of
  a table with holes.
- Closures, variable arguments, multiple returns, higher-order calls,
  generic loops, `pcall`, `xpcall` and error objects can use tagged values.
- Simple coroutine bodies with direct yields at statement boundaries save
  their locals and resume at generated Leng labels. Other coroutines use
  glibc contexts with a 256 KiB stack per active coroutine.
- Small objects reuse size classes. Collection traces the outer chunk's
  locals, closures and tables on loop back edges. It defers reclamation
  while a reachable suspended coroutine may still hold references.
  Allocation-heavy code inside a long function can therefore use much
  more memory than the interpreter. All pages are freed on normal exit.

This is experimental support for a subset of Lua 5.4. The
[23 benchmarks](performance.md#native-compilation) exercise string and
table operations, UTF-8, patterns, file I/O and other library calls.
Passing the suite does not establish general Lua compatibility.

- Unsupported syntax and unknown globals can stop compilation. Dynamic
  library lookups, argument types and unsupported operations can also
  fail at execution time. The compiler assumes unmodified standard
  libraries and statically named library members.
- The general path supports integer numeric loops and integer remainder
  and floor division. Bitwise operations require specialization. The
  result area is limited to 65,536 values. Native recursion uses the C
  stack. Tail-call elimination is limited to the specialization described
  below.
- Pattern matching supports common byte classes, captures, anchors and
  repetition. Backreferences in patterns, balanced and frontier matches,
  position captures and empty iterator or substitution matches are outside
  the subset. Formatting supports `%s`, `%d`, `%i` and `%%`. Numeric file
  reads cover simple decimal data. UTF-8 support targets Unicode scalar
  values.
- Dynamic loading, modules, debug hooks, general environments, finalizers,
  to-be-closed locals and exact Lua diagnostics are outside the subset.
  Run trusted programs only. Native executables have the file access and
  resource limits of the calling process.

## Static specialization

The following sections describe the fast path selected when all the
required bounds and types are known at compile time.

- Initialized numeric locals with stable types, parallel assignment, integer
  arithmetic, floor division, remainder and bitwise operations. Floating-point
  addition, subtraction, multiplication and division use doubles.
- Comparisons between two integers or two floats, `if`, `elseif`, `while`, `repeat`, integer numeric
  `for` loops with either step direction, and `break`.
- Direct calls to top-level local functions with fixed argument counts.
  Parameters and single results can be integers, doubles or strings without
  embedded zero bytes. A function used as a statement may return nothing.
  Each specialization must have one consistent result type.
- Shared scalar locals captured by top-level functions. Direct tail recursion
  with a stable signature becomes a loop. Other recursion uses the native
  stack and has different limits. Recursive calls need a known result type
  or a homogeneous numeric signature whose inferred result is checked.
- Top-level `print` with numbers, string values and arbitrary string literals.

## Specialized tables

The compiler selects storage from a local constructor and its uses. Tables
must stay local and have a stable layout. Array elements must all have the
same type (integer, double or string). Named fields can have different types.

```lua
local points = {10, 20, 30}
local sample = {name = "test", scale = 0.5, data = points}
sample.data[2] = 24
print(sample.name, #points, points[2] * sample.scale)
```

Here the list becomes a fixed array and the record becomes a native struct.
The compiler resolves `sample.data` to the original array. Mutations are
visible through both paths. Replacing the reference or changing a field's
type is rejected.

| Lua idiom | Native storage and accepted operations |
| --- | --- |
| `local a = {x, y, z}` | Fixed array of up to 1024 elements, with compile-time bounds checks. |
| `local p = {x = 1, y = 2.5}` | Record with fixed string keys. Fields can refer to previously declared local tables. |
| `local a = {}` followed immediately by `for i = 1, n do a[i] = expr end` | Dense array when the loop has a known positive limit and a single unconditional store. |
| `a[#a + 1] = x`, `table.insert(a, x)` | Vector with doubling capacity. Read through iterators or an unchanged index in `for i = 1, #a do`. One final-element `table.remove(a)` is allowed in the first simple statement of `while #a > 0 do`. |
| Bounded positive integer writes to `{}` | Indexed array with separate presence bytes. A common positive literal multiplier in all keys, such as `a[i * 7]`, allows compressed storage. |
| Top-level `{}` used only for boolean writes and truth tests | One byte per possible positive index. Missing and false have the same truth value. |

The main chunk can iterate over scalar arrays using `pairs` and `ipairs`.
The generated loops visit keys in ascending order. Lua leaves the order of
`pairs` unspecified. `ipairs` stops at the first missing key. The compiler
rejects mutation of the iterated table and `#` on potentially sparse arrays.

Dynamically allocated arrays are restricted to the main chunk. Their buffers
are reused across loop iterations and released on normal exit. Sparse storage
scales with the largest index after compression. Fixed arrays and records
can also be local to specialized functions.

## Function specialization and closures

The compiler emits one Leng procedure per function and argument signature.
Repeated calls with the same types reuse it. For example, these three calls
produce two versions of `add`.

```lua
local function add(a, b) return a + b end
print(add(1, 2), add(10, 20), add(0.5, 1.5))
```

A factory can return one anonymous function capturing its own scalar locals.
The caller owns a record of the captured values and passes its address on
each direct call. This keeps independent instances separate without a heap
allocation. The record layout is part of the call signature.

```lua
local function counter(step)
  local n = 0
  return function() n = n + step return n end
end
local a, b = counter(1), counter(10)
print(a(), b(), a(), b())  -- 1  10  2  20
```

A returned closure must have a single local owner. Aliases, forwarding,
nested captures, general tables, dynamic calls, coroutines, metatables,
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
