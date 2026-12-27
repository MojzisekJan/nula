# Speed and memory

The main comparison uses the **optional Linux static PIE build of nula** and the standard dynamically linked
Lua 5.4.9 from [lua.org](https://www.lua.org). The [linkage comparison](#linkage-comparison) below includes
the default nula build and a statically linked Lua. Linking changes how many shared library pages count
towards peak resident memory, particularly in small programs.

## Speed

The static build used fewer user-mode cycles in 59 of 59 programs and less CPU time in 59 of 59.
Each ratio is nula divided by Lua before rounding. The median ratios were 0.73 for cycles and 0.75 for CPU time.
The highest ratios were 0.97 and 0.98, respectively. Using each program’s median
over five rounds instead of its minimum gave 59/59 for cycles and 59/59 for CPU time.

The tables report millions of user-mode cycles and instructions. CPU time includes work in the kernel.
The first 23 programs are in [tests/bench](../tests/bench).

| Program | Content | Lua cycles M | nula cycles M | Cycles ratio | CPU ratio | Lua instructions M | nula instructions M | Instructions ratio |
|---|---|---|---|---|---|---|---|---|
| `building` | text built with `string.format` and `table.concat` | 887 | 394 | 0.44 | 0.45 | 1655 | 1045 | 0.63 |
| `bytes` | `string.byte`, `string.char` and `string.sub` | 1389 | 1082 | 0.78 | 0.77 | 3918 | 3111 | 0.79 |
| `closures` | creating and calling closures | 803 | 732 | 0.91 | 0.91 | 2568 | 2121 | 0.83 |
| `coroutines` | switching between coroutines | 589 | 374 | 0.63 | 0.65 | 1224 | 1133 | 0.93 |
| `fib` | recursive calls | 637 | 573 | 0.90 | 0.90 | 1731 | 1414 | 0.82 |
| `fields` | counting words in a table | 1140 | 966 | 0.85 | 0.89 | 3247 | 2561 | 0.79 |
| `files` | writing and reading files | 978 | 816 | 0.83 | 0.82 | 2126 | 2096 | 0.99 |
| `float` | arithmetic with floats | 383 | 358 | 0.94 | 0.94 | 1466 | 1276 | 0.87 |
| `garbage` | many small tables that are dropped | 1160 | 820 | 0.71 | 0.74 | 1456 | 1159 | 0.80 |
| `inserts` | appending to tables | 1370 | 1148 | 0.84 | 0.84 | 3405 | 2601 | 0.76 |
| `integers` | integer and bit operations | 936 | 861 | 0.92 | 0.92 | 3302 | 2573 | 0.78 |
| `iterators` | iterators written in Lua, one around the other | 1258 | 1035 | 0.82 | 0.84 | 3888 | 2845 | 0.73 |
| `joining` | `table.concat` and `..` | 1426 | 650 | 0.46 | 0.46 | 3486 | 1831 | 0.53 |
| `metamethods` | operators defined by metatables | 1664 | 1616 | 0.97 | 0.98 | 4388 | 3962 | 0.90 |
| `methods` | method calls on objects | 1368 | 1188 | 0.87 | 0.87 | 4187 | 3398 | 0.81 |
| `patterns` | `gsub`, `gmatch` and `find` | 129 | 91 | 0.70 | 0.72 | 331 | 282 | 0.85 |
| `protected` | `pcall`, `error` and messages | 1491 | 1033 | 0.69 | 0.70 | 3562 | 2905 | 0.82 |
| `recursion` | deep recursion | 1153 | 1022 | 0.89 | 0.89 | 3399 | 3025 | 0.89 |
| `sieve` | reading and writing arrays | 553 | 443 | 0.80 | 0.81 | 916 | 676 | 0.74 |
| `sorting` | `table.sort` | 1628 | 1163 | 0.71 | 0.73 | 2701 | 1660 | 0.61 |
| `strings` | joining strings | 547 | 245 | 0.45 | 0.47 | 1167 | 534 | 0.46 |
| `unicode` | the library `utf8` | 1316 | 1136 | 0.86 | 0.85 | 3384 | 3034 | 0.90 |
| `varargs` | functions with `...` | 1308 | 1093 | 0.84 | 0.85 | 3561 | 3088 | 0.87 |

### Libraries

Each of the 30 libraries processed a large input. Their median cycle ratio was 0.67.

| Library | Content | Lua cycles M | nula cycles M | Cycles ratio | CPU ratio |
|---|---|---|---|---|---|
| [markdown](https://github.com/mpeterv/markdown) | Markdown to HTML | 2305 | 548 | 0.24 | 0.25 |
| [lua-yaml](https://github.com/exosite/lua-yaml) | YAML | 4916 | 1446 | 0.29 | 0.31 |
| [lua-xmlparser](https://github.com/jonathanpoelen/lua-xmlparser) | XML | 336 | 148 | 0.44 | 0.52 |
| [lua-csv](https://github.com/geoffleyland/lua-csv) | CSV | 344 | 178 | 0.52 | 0.58 |
| [LuaMinify](https://github.com/stravant/LuaMinify) | shortens Lua code | 3908 | 2077 | 0.53 | 0.56 |
| [lbase64](https://github.com/iskolbin/lbase64) | Base64 | 458 | 266 | 0.58 | 0.66 |
| [inifile](https://github.com/bartbes/inifile) | INI files | 597 | 354 | 0.59 | 0.65 |
| [lua-css-parser](https://github.com/michal-h21/lua-css-parser) | CSS | 163 | 97 | 0.59 | 0.63 |
| [jsmn.lua](https://github.com/zserge/jsmn.lua) | JSON | 642 | 394 | 0.61 | 0.68 |
| [msgpack](https://github.com/kieselsteini/msgpack) | MessagePack | 355 | 219 | 0.62 | 0.69 |
| [lua-htmlparser](https://github.com/msva/lua-htmlparser) | HTML | 2370 | 1479 | 0.62 | 0.64 |
| [SLAXML](https://github.com/Phrogz/SLAXML) | XML | 520 | 327 | 0.63 | 0.68 |
| [json.lua](https://github.com/rxi/json.lua) | JSON | 693 | 441 | 0.64 | 0.67 |
| [htmlparser-lua](https://github.com/thenumbernine/htmlparser-lua) | HTML | 555 | 360 | 0.65 | 0.68 |
| [ftcsv](https://github.com/FourierTransformer/ftcsv) | CSV | 409 | 268 | 0.66 | 0.72 |
| [lua-MessagePack](https://github.com/markstinson/lua-MessagePack) | MessagePack | 366 | 248 | 0.68 | 0.75 |
| [lualzw](https://github.com/Rochet2/lualzw) | LZW compression | 810 | 553 | 0.68 | 0.71 |
| [json.lua](https://github.com/actboy168/json.lua) | JSON | 504 | 349 | 0.69 | 0.73 |
| [dkjson](https://github.com/LuaDist/dkjson) | JSON | 754 | 536 | 0.71 | 0.73 |
| [Lua_INI_Parser](https://github.com/ncarrs/Lua_INI_Parser) | INI files | 710 | 516 | 0.73 | 0.83 |
| [basexx](https://github.com/aiq/basexx) | Base16, 32, 64 | 1083 | 790 | 0.73 | 0.76 |
| [xml2lua](https://github.com/manoelcampos/xml2lua) | XML | 635 | 466 | 0.73 | 0.77 |
| [djot.lua](https://github.com/jgm/djot.lua) | Djot to HTML | 381 | 280 | 0.73 | 0.76 |
| [lua-toml](https://github.com/jonstoler/lua-toml) | TOML | 1133 | 886 | 0.78 | 0.81 |
| [lunajson](https://github.com/grafi-tt/lunajson) | JSON | 388 | 305 | 0.78 | 0.83 |
| [LibDeflate](https://github.com/SafeteeWoW/LibDeflate) | Deflate compression | 2242 | 1847 | 0.82 | 0.84 |
| [pure_lua_SHA](https://github.com/Egor-Skriptunoff/pure_lua_SHA) | SHA-2 | 223 | 194 | 0.87 | 0.92 |
| [lua-tinyyaml](https://github.com/api7/lua-tinyyaml) | YAML | 905 | 805 | 0.89 | 0.91 |
| [lua-parser](https://github.com/thenumbernine/lua-parser) | parser for Lua | 1402 | 1271 | 0.91 | 0.92 |
| [graphql-lua](https://github.com/bjornbytes/graphql-lua) | GraphQL | 258 | 236 | 0.91 | 0.91 |

`markdown` spends much of its time in `gsub`. The pattern search can skip directly to the next possible match.
The Lua parser frequently appends to tables with metatables. When neither `__len` nor `__newindex` is present,
`table.insert` can append directly. Reusing an existing slot requires no memory growth check.

### Other programs

| Program | Lua cycles M | nula cycles M | Cycles ratio | CPU ratio |
|---|---|---|---|---|
| [LuLPeg](https://github.com/pygy/LuLPeg), tests of a library for grammars | 1889 | 1276 | 0.68 | 0.71 |
| [mal](https://github.com/kanaka/mal), an interpreter for Lisp | 2665 | 2005 | 0.75 | 0.74 |
| [actor_post_office](https://github.com/steveyen/actor_post_office), tests with very many coroutines | 2196 | 1499 | 0.68 | 0.73 |

### Single features

The scripts in [tests/features](../tests/features) sort 200,000 integers, replace 1,040,000 bytes with
a Lua function and count instructions at intervals of 100 in a loop of 10 million iterations.
Both interpreters called the hook 208,333 times.

| Program | Lua cycles M | nula cycles M | Cycles ratio | CPU ratio | Lua instructions M | nula instructions M | Instructions ratio |
|---|---|---|---|---|---|---|---|
| `table.sort` with an order function | 718 | 596 | 0.83 | 0.83 | 1876 | 1787 | 0.95 |
| `gsub` with a function | 263 | 224 | 0.85 | 0.85 | 695 | 697 | 1.00 |
| `debug.sethook` with a count | 456 | 343 | 0.75 | 0.76 | 1750 | 1108 | 0.63 |

## Native compilation

All 23 unmodified scripts in [tests/bench](../tests/bench) compiled through
[Leng and GCC](compile.md) and produced the same output as Lua 5.4.9.
The generated binaries used less median CPU time than Lua in 23 of 23
programs. The median of the 23 speedups was 2.63×. Native execution
used fewer median user-mode cycles on 23 of 23 programs. A ratio above
1 means the native executable finished faster. The Nula interpreter was
faster than the native executable on `fields` and `patterns`.

Times are medians in milliseconds over five rounds, rotating the order of
the three programs on CPU 3 of an AMD Ryzen 5 40 on 27 December 2026.
The Nula column uses the standard dynamically linked CLI built with Nimony.
The last two columns use the executable produced by `bin/lua compile` with GCC 13.3.0 at `-O3`.
Compilation time is excluded. `perf stat` measures task-clock including
process startup. Each run checks exit status, stdout and stderr. These
microbenchmarks can expose substantial constant folding and loop
optimizations. Results depend on the machine and system load.

All five rounds used the same compiler build. The only later changes to
the compiler concerned closing suspended coroutines and the depth limit
for close handlers. None of these benchmarks calls `coroutine.close` or
uses to-be-closed locals. Other test and build jobs ran on separate
logical CPUs during part of the measurement. The
[compatibility checks](compile.md#compatibility-checks-and-limitations)
use a separate, unoptimized build to reduce compilation time.

| Script | Lua ms | Nula ms | Native ms | Lua / native |
|---|---:|---:|---:|---:|
| `building` | 349.16 | 147.84 | 120.65 | 2.89× |
| `bytes` | 515.02 | 399.66 | 336.70 | 1.53× |
| `closures` | 234.59 | 234.78 | 1.12 | 209.54× |
| `coroutines` | 205.57 | 151.39 | 78.78 | 2.61× |
| `fib` | 212.40 | 181.42 | 7.65 | 27.75× |
| `fields` | 388.86 | 321.95 | 323.25 | 1.20× |
| `files` | 342.71 | 305.87 | 240.67 | 1.42× |
| `float` | 121.81 | 106.08 | 15.12 | 8.06× |
| `garbage` | 471.83 | 358.40 | 312.15 | 1.51× |
| `inserts` | 439.86 | 367.96 | 2.99 | 147.29× |
| `integers` | 306.05 | 257.22 | 24.91 | 12.29× |
| `iterators` | 391.92 | 307.77 | 142.08 | 2.76× |
| `joining` | 472.32 | 214.55 | 179.65 | 2.63× |
| `metamethods` | 509.58 | 490.51 | 313.94 | 1.62× |
| `methods` | 400.64 | 365.57 | 224.03 | 1.79× |
| `patterns` | 38.94 | 28.10 | 33.52 | 1.16× |
| `protected` | 891.14 | 321.34 | 134.41 | 6.63× |
| `recursion` | 347.85 | 326.07 | 6.52 | 53.32× |
| `sieve` | 206.23 | 164.69 | 6.16 | 33.46× |
| `sorting` | 568.96 | 399.20 | 206.87 | 2.75× |
| `strings` | 160.68 | 69.69 | 61.54 | 2.61× |
| `unicode` | 349.88 | 286.25 | 219.34 | 1.60× |
| `varargs` | 342.52 | 306.47 | 201.61 | 1.70× |

To reproduce the native measurements, run the following from the project root.
The CSV contains the individual rounds and user-mode cycle counts.

```sh
tools/build-compiler.sh
taskset -c 3 tests/bench-compile.sh /path/to/lua bin/lua > native.csv
```

## Memory

Peak resident memory (RSS) in MiB, measured with GNU time. The static build used less memory in
19 of 23 programs. Its median RSS ratio against standard Lua was 0.81.
The corresponding median for [57cbfc5](https://github.com/MojzisekJan/nula/blob/57cbfc5/doc/performance.md)
was 1.22 in the previous run. RSS includes executable code and shared pages as well as heap memory.

| Program | Lua | nula static PIE | Ratio |
|---|---|---|---|
| `building` | 5.32 | 3.51 | 0.66 |
| `bytes` | 3.07 | 2.48 | 0.81 |
| `closures` | 2.16 | 1.71 | 0.79 |
| `coroutines` | 2.12 | 1.73 | 0.82 |
| `fib` | 2.10 | 1.57 | 0.75 |
| `fields` | 2.50 | 2.11 | 0.84 |
| `files` | 12.40 | 5.01 | 0.40 |
| `float` | 2.22 | 1.75 | 0.79 |
| `garbage` | 24.59 | 31.10 | 1.26 |
| `inserts` | 4.32 | 4.85 | 1.12 |
| `integers` | 2.12 | 1.71 | 0.80 |
| `iterators` | 2.12 | 1.70 | 0.80 |
| `joining` | 4.50 | 3.86 | 0.86 |
| `metamethods` | 2.12 | 1.70 | 0.80 |
| `methods` | 2.19 | 1.71 | 0.78 |
| `patterns` | 2.18 | 1.82 | 0.84 |
| `protected` | 2.12 | 1.73 | 0.82 |
| `recursion` | 18.33 | 21.95 | 1.20 |
| `sieve` | 34.04 | 33.96 | 1.00 |
| `sorting` | 10.34 | 7.59 | 0.73 |
| `strings` | 5.32 | 5.46 | 1.03 |
| `unicode` | 2.84 | 2.20 | 0.77 |
| `varargs` | 2.12 | 1.76 | 0.83 |

### Linkage comparison

A separate run compared five builds on the same inputs. Each entry is peak RSS in MiB, using the
minimum across five rounds. The first three builds use dynamic linking. Static Lua uses the same
object files as the reference interpreter, relinked with GCC `-static-pie`.

| Comparison across 23 programs | Median RSS ratio | Lower RSS |
|---|---|---|
| 57cbfc5 / Lua | 1.22 | 2/23 |
| Default nula / Lua | 1.23 | 3/23 |
| Static nula / Lua | 0.81 | 18/23 |
| Static nula / static Lua | 1.37 | 3/23 |

The benefit of the static build over standard Lua comes largely from linking. With the same linkage
Lua still uses less memory in many small programs. The static executable takes more space on disk.
The difference between 18 and 19 RSS wins comes from `sieve`, which was very close in both runs.

The default nula build also ran the full speed suite against standard Lua. The minima gave
58/59 for cycles and 58/59 for CPU time. The medians gave 59/59 for cycles and 59/59 for CPU time.
The sole exception by minimum was `graphql.big` with ratios of 1.07 for cycles and 1.10 for CPU time.
A separate 21-round comparison gave 0.93 and 0.94 by minimum, and 0.92 and 0.95 by median.
Both runs are reported separately because processor load varied.

| Program | 57cbfc5 | Lua | nula | nula static | Lua static |
|---|---|---|---|---|---|
| `building` | 4.43 | 5.32 | 4.45 | 3.50 | 4.36 |
| `bytes` | 3.34 | 3.06 | 3.35 | 2.46 | 2.21 |
| `closures` | 2.60 | 2.12 | 2.66 | 1.70 | 1.09 |
| `coroutines` | 2.60 | 2.13 | 2.61 | 1.74 | 1.08 |
| `fib` | 2.59 | 2.12 | 2.59 | 1.61 | 1.12 |
| `fields` | 2.95 | 2.50 | 2.96 | 2.11 | 1.59 |
| `files` | 13.46 | 12.41 | 6.21 | 5.00 | 11.33 |
| `float` | 2.83 | 2.23 | 2.82 | 1.74 | 1.10 |
| `garbage` | 31.98 | 24.63 | 31.97 | 31.11 | 23.71 |
| `inserts` | 5.77 | 4.32 | 5.77 | 4.83 | 3.53 |
| `integers` | 2.59 | 2.12 | 2.64 | 1.70 | 1.16 |
| `iterators` | 2.72 | 2.19 | 2.71 | 1.76 | 1.24 |
| `joining` | 4.75 | 4.48 | 4.73 | 3.85 | 3.56 |
| `metamethods` | 2.61 | 2.12 | 2.61 | 1.74 | 1.09 |
| `methods` | 2.58 | 2.11 | 2.59 | 1.70 | 1.05 |
| `patterns` | 2.71 | 2.18 | 2.71 | 1.86 | 1.22 |
| `protected` | 2.55 | 2.11 | 2.60 | 1.74 | 1.05 |
| `recursion` | 22.86 | 18.37 | 22.84 | 21.96 | 17.57 |
| `sieve` | 34.89 | 34.00 | 34.85 | 34.00 | 33.21 |
| `sorting` | 8.52 | 10.38 | 8.48 | 7.61 | 9.66 |
| `strings` | 6.46 | 5.32 | 6.45 | 5.46 | 4.50 |
| `unicode` | 3.09 | 2.83 | 3.11 | 2.24 | 1.92 |
| `varargs` | 2.59 | 2.11 | 2.66 | 1.71 | 1.09 |

### Changes in the interpreter

- When reading the rest of a regular file, nula can reserve up to 16 MiB based on the file size and
  current stream position. It still reads to EOF. With dynamic linking, peak RSS for `files` fell
  from 13.46 to 6.21 MiB.
- Completed and explicitly closed coroutines release their call frames. After an unhandled error
  the frames remain available for debugging until the thread is closed.
- Resuming a plain `yield` with no results and no active hooks can pop the native frame directly.

A dedicated comparison with [57cbfc5](https://github.com/MojzisekJan/nula/commit/57cbfc5) used
the default dynamic build for both versions. These three [additional scripts](../tests/features) are
outside the 59-program suite. The table gives minima from a separate five-round run.

| Program | Work | Previous RSS MiB | New RSS MiB | Previous CPU ms | New CPU ms |
|---|---|---|---|---|---|
| `ended` | Keep 50,000 completed coroutines | 19.78 | 13.28 | 35.19 | 26.66 |
| `burst` | Resume 200,000 coroutines twice each | 2.61 | 2.59 | 86.05 | 84.32 |
| `wholefile` | Read most of a 4 MiB file 50 times | 17.36 | 6.84 | 196.18 | 109.62 |

In 21 additional pairs on `coroutines`, median CPU time was 106.12 ms for 57cbfc5 and
105.80 ms for the new static build. Median user-mode cycles rose from 388.2 to 391.5 million.

### Earlier object sizes

The earlier per-object measurements below show growth in bytes after a collection. They have not been repeated for this build.

| Object | Lua | nula |
|---|---|---|
| empty table | 64 | 64 |
| table with 2 fields | 128 | 129 |
| closure with one variable | 96 | 87 |
| joined text of 20 characters | 109 | 97 |
| joined text of 100 characters | 207 | 180 |
| coroutine that has not started | 959 | 1201 |

## Implementation

- Instructions have 8 bytes and work on registers. Each instruction jumps directly to the next one.
- Values have 16 bytes. Numbers and booleans are stored in the value and need no reference count.
- Memory is managed with reference counts. Garbage without cycles is freed at once. For the cycles a collector first marks what is in
  use, like the one of Lua, and then searches only in the rest.
- The program `lua` ends without freeing its memory. `close` of the module frees it.
- Calls between Lua functions, `pcall`, `pairs` and metamethods written in Lua stay in one interpreter loop.
- Constants and field names with the same text share one object, so most table lookups compare one address.
- An entry in the hash part of a table has 32 bytes, in Lua 24.
- A field lookup remembers the last hash slot in the instruction. It checks the bounds, key and type before
  using the slot. The cache is omitted from `string.dump`.
- A count hook switches the interpreter to a second jump table. The program counter stays in the original code.

## Measuring

The measurements were made on Linux x86-64 on an AMD Ryzen 5 40 with GCC 13.3. Lua used the default
`-O2` build and nula used Nimony 0.6.5 with `--mm:orc -d:release` (`-O3`).
Each group ran on the same logical CPU, reversing the order each round. The reported value for each metric
is its minimum over five rounds unless indicated otherwise. Every run had to exit successfully with matching
output and diagnostics. `perf stat` recorded `cycles:u`, `instructions:u` and `task-clock`. The last
includes kernel time and the cost of the measurement wrappers.

To reproduce the main comparison on Linux with static libc and libm available, run

```sh
mkdir -p bin
nimony c --mm:orc -d:release -d:nulaStatic -o:bin/lua-static src/lua.nim
tests/bench.sh /path/to/lua bin/lua-static
tests/bench.sh /path/to/lua bin/lua-static ../features/sortfn ../features/gsubfn ../features/hooks
```

To compare the two nula versions on the additional scripts, run

```sh
tests/bench.sh /path/to/previous/lua bin/lua ../features/ended ../features/burst ../features/wholefile
```

The columns labelled Lua then refer to the previous version.

The external inputs came from the local `lua-corpus` revision `a92369a71349`. They are outside this repository.
The 30 library cases have names ending in `.big` in `cases.tsv`. The other three are `lulpeg.lpeg-test`,
`mal.steps-long` and `actorpost.tests`. Both interpreters used the same working directories, module paths,
arguments and Bubblewrap environment for each case.
