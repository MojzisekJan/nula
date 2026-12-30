# Compiling Lua without the Nula runtime

The experimental Linux x86-64 compiler translates a subset
of plain Lua 5.4 to Leng. The executable contains no Nula interpreter, Lua
bytecode or Lua runtime library. No annotations are required. The general
path embeds its own native helpers for dynamic operations and allocation.
Both paths use libc. The general path also uses libm. Tests target Linux
x86-64 with glibc and GCC.

## Build and run

Use Nimony and its matching `lengc`, together with GCC or a compatible C
compiler. Set `NIMONY` if needed. The build looks for `lengc` next to it.
Set `LENGC` and `CC` to override the compiler executables for the main
program. The build script creates the CLI (`bin/lua`) and a compiler worker
(`bin/nulac`). Default builds can run without either executable.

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
tests/native-compat.sh /path/to/lua5.4 bin/lua > native-compat.csv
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

### Modules and source strings

```sh
bin/lua compile -I lib app/main.lua -o bin/app
bin/app first second
bin/lua compile --fast-build app/main.lua -o bin/dev
```

The general path recognizes literal `require("a.b")` calls and searches for
`a/b.lua` or `a/b/init.lua` in each `-I` directory in order, then beside
the input script. The same search roots apply to transitive dependencies.
The compiler reads these sources during the build. Use trusted sources
and directories. Initialization runs on the first `require` in the
executable. Changes to bundled sources require a rebuild. Programs may
register additional Lua loaders in `package.preload` and
`package.searchers`. The interpreter's C module ABI is unavailable.

By default, literal relative `.lua` paths in `loadfile` and `dofile` can
also be bundled. For `load` the compiler discovers candidate source strings
including literals, concatenations and some finite sets of inputs.
Reader callbacks run inside the executable. The bytes they produce must
match a bundled chunk. Numeric return literals can also be bound to a
compiled closure. Other generated chunks can return `nil` and a diagnostic.
There is no fallback to an external compiler or interpreter.

The executable receives command-line arguments through `...` and `arg`.
`arg[0]` names the input script. The interpreter executable normally at
`arg[-1]` is absent.

### Compiling new source at run time

Use `--dynamic-load` for trusted Lua programs that generate code after
the executable has been built. For example, save this as `reader.lua`.

```lua
local fn = assert(load(io.read("a"), "=stdin", "t", {x = 40}))
print(fn())
```

```sh
bin/lua compile --dynamic-load reader.lua -o bin/reader
printf 'return x + 2\n' | bin/reader    # prints 42
LUA_REFERENCE=/path/to/lua5.4 tests/compile-load.sh bin/lua
LUA_REFERENCE=/path/to/lua5.4 tests/compile-dump.sh bin/lua
tests/native-compat.sh /path/to/lua5.4 bin/lua --dynamic-load > dynamic.csv
```

For new text from a string or reader function, the program starts
`nulac` in a private temporary directory. The worker parses Lua, emits
Leng and runs `lengc` and `cc` to build a shared object. The program
loads it with `dlopen` and removes the temporary files. Generated functions
share the host's tables, closures, protected calls and collector. Neither
the worker nor the loaded code runs a Lua interpreter.

- Each successful `load` returns a fresh function. The process reuses
  compiled code for the same source bytes and chunk name across different
  environments. Live closures retain the code they use, including functions
  returned by other loaded functions. After a full sweep the cache keeps
  at most 16 unused compiled units. Stopping collection can delay
  reclamation.
- After four consecutive text loads without executing the generated code,
  the worker can check syntax immediately and defer compilation until a
  function is called, dumped or inspected. Syntax errors still surface in
  `load`. A toolchain failure can surface later, on first use.
- `loadfile` and `dofile` read the current file or standard input. A
  missing file can still use a bundled copy. After checking preload and
  bundled modules, `require` searches for Lua sources using `package.path`.
- Use the matching worker from the same build. The CLI records its absolute
  path when compiling the main program. Set `NULAC` at that point to use
  a different location. The worker uses the `lengc` path recorded when
  building the worker and looks up `cc` on `PATH`. The process needs a
  writable `/tmp` that permits executable mappings. Trust all source
  files, module search paths and compiler tools.
- New chunks use `-O0` even when the main program uses `-O3`. Generating
  many distinct chunks adds compilation latency and increases memory
  use. The general path also keeps debug frames active in this mode.
  The option is incompatible with `--static-only`.

### Saving and reloading functions

With `--dynamic-load`, `string.dump` writes the private `Nula-Leng-1` format.
Pass it to `load` or `loadfile` with mode `"b"` or `"bt"` in an executable
built with the matching compiler. The worker parses and recompiles the
payload through Leng. It contains Lua source for the function (the whole
file for a main chunk), declarations for captures and any required lexical
constants. Mutable upvalue values are not serialized. As in Lua, an explicit
environment initializes the first upvalue, if present.

The source name may itself contain code for functions created with `load`.
The strip flag omits the name and suppresses debug information. The code
remains readable. Treat dumps as trusted source files. This format is
incompatible with both stock Lua bytecode and Nula interpreter dumps.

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

- Tables support cycles, metatables, weak keys and values, finalizers
  and iteration. Avoid relying on hash traversal order or which border
  the length operator selects in a sparse array.
- Functions support mutable captures, varargs, multiple returns, protected
  calls and to-be-closed locals. Tail calls without pending closers can
  reuse the caller's stack. The shared result area holds up to one million
  values. Deep non-tail recursion still consumes native stack space.
- Both integer and floating-point numeric loops are supported. Helpers
  cover bit operations, arithmetic, conversions, Lua patterns, formatting,
  packing, UTF-8, math, file handles and OS operations.
- Simple coroutine bodies with direct yields at statement boundaries save
  locals and resume at generated Leng labels. Other coroutines use glibc
  contexts and demand-paged stacks. The main stack reserves up to 256 MiB
  of virtual address space, or 512 MiB for unoptimized or traced code.
  Allocation can fall back to smaller stacks. Only touched pages contribute
  to resident memory.
- Small objects reuse size classes. A collection can start in a loop,
  after a call statement and before a function creates a table or a
  closure. Between the statements of the outer chunk the roots are its
  locals. In a function, and for suspended coroutines, the collector
  treats each word on the native stacks as a possible reference. So an
  old value on a stack can keep an unused object, and its finalizer
  waits for a later collection.
- Debug information is generated when the compiler detects a need for
  it. Hook counts reflect native execution points. Local lifetimes,
  stack limits, tracebacks, error messages and finalization timing may
  differ from the interpreter. Native hooks approximate VM instruction counts.

### Compatibility checks and limitations

Run `tests/native-compat.sh` to check the unmodified regression scripts
and feature cases with `--fast-build`. The CSV separates compilation
from execution, compares the exit status and both output streams, and
flags the invalid syntax fixture. Three tests relaunch the interpreter
itself and are compile-only. The runner executes trusted scripts which
can create temporary files and run shell commands.

Both executables receive the same process name (`argv[0]` is `lua`) so
the diagnostic prefix is comparable. The runner compares raw output.
On Linux x86-64 with Lua 5.4.9 as reference, both modes linked all 80
valid scripts in `tests/scripts` and rejected the invalid source fixture.

| Mode | Independent scripts matching exactly | Feature tests matching exactly |
| --- | ---: | ---: |
| Default, no compiler needed at run time | 52/77 | 6/6 |
| `--dynamic-load` | 73/77 | 6/6 |

In the default mode ten scripts differed in exit status, eleven more in
stdout and four more only in stderr. Programs that create arbitrary new
source at run time need the compiler worker. With it four scripts
differ. `collector_steps` and `removed_keys` check what one call of
`collectgarbage` frees, but here it only requests a collection, and old
values on a stack can keep objects. `huge_constructor` compiles 3.2
million items at run time and needs more than the 1 GiB of address space
that the runner allows. `long_chains` compiles chains of 200000 links,
for which the C compiler needs minutes and more memory than that.

For a broader diagnostic, use a local copy of the official Lua 5.4.9
tests. The runner compiles trusted files individually, preserves line
numbers and sets `_port`, `_soft` and `_U` to true. It reports mismatches
in CSV and writes diagnostics to stderr. Set `LIMIT` in seconds to change
the per-execution timeout (default 150). Pass test names without the
extension to inspect individual cases.

```sh
tests/native-official.sh /path/to/lua-5.4.9-tests /path/to/lua5.4 bin/lua > official.csv
```

All 31 files linked in a separate isolated check with the same flags
during development. Four skip their main checks under these settings
(`api`, `big`, `code`, `main`) and two are helpers (`tracegc`, `bwcoercion`).
Of the remaining 25, 23 passed their assertions. Of those, 19 also
matched stdout. The others print timings, random values or recursion
counts (`sort`, `math`, `cstack`, `files`). This check is separate from the
interpreter's official suite.

- `db` failed where `debug.getlocal` looks at the value of a part of an
  expression in a function that is running. Native code keeps such values
  in registers of the processor. The rest of the file is unverified.
- `gc` failed where the memory has to be lower right after
  `collectgarbage("step")`. A native program collects at its next safe
  place. The rest of the file is unverified.
- `constructs` and `locals` generate and execute many distinct chunks and
  need several minutes, more than the usual limit.

A separate smoke test compiled 82 single-file library entry points from
a local Lua corpus with `--fast-build --dynamic-load`. Each ran in an
isolated directory with its module name as the first argument. All 60
that initialized successfully under Lua 5.4.9 also initialized natively
with identical stdout, including `lulpeg` and Teal (`tl.lua`). The other 22
failed on both sides, often due to missing dependencies. Diagnostics
can differ. This check covers initialization only. A separate Teal test
also type-checked a function, generated Lua and ran it via `load` to
produce 42. A string assigned to an integer produced the same type error
as in the reference run.

```sh
# Inspect a mismatch with the same relative source name in both runs.
cd tests/scripts
../../bin/lua compile --fast-build protected.lua -o /tmp/nula-protected
/path/to/lua5.4 -E protected.lua
/tmp/nula-protected
```

The [performance suite](performance.md#native-compilation) checks the
optimized build separately. Compiling a script does not ensure every
execution path will work. Both compilation modes share the same Lua
subset. Stock Lua binary chunks, external C modules and full parity with
the Lua debugger remain unsupported. Native code runs with the caller's
file and process permissions.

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
  A program with such functions raises the limit of its stack to 120 MiB
  and ends with a message when it reaches the end.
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
or an allocation failure prints a message and exits with status 1.

## Inspecting a build

```sh
readelf -d bin/sieve | grep NEEDED
nm -u bin/sieve
```

The generated Leng calls C functions directly. The CLI runs `lengc c` and
compiles its C output with `-O3 -fwrapv -ffp-contract=off` to preserve signed
integer wraparound and separate floating-point operations. Use
`--fast-build` for `-O0` on large inputs or while iterating. It does not
change the generated Leng IR.
