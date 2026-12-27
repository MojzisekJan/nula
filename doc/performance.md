# Speed and memory

nula is compared with the reference implementation, Lua 5.4.9 from [lua.org](https://www.lua.org). Each ratio is
nula divided by Lua, calculated before rounding. A ratio below 1 means nula needs less.

## Speed

In this run nula used fewer user-mode cycles in all 59 programs. The median ratio was 0.73 and the highest was
0.94. The median ratio for CPU time including kernel work was 0.75, with a maximum of 0.98. Small differences
can change with processor load. Comparing each program’s median over five rounds also gave lower cycle counts and
CPU times for nula in all 59 cases. Instructions and memory are reported separately.

The tables give millions of user-mode cycles and instructions. The first 23 programs are in [tests/bench](../tests/bench).

| Program | Content | Cycles, Lua | Cycles, nula | Ratio | Instructions, Lua | Instructions, nula | Ratio |
|---|---|---|---|---|---|---|---|
| `building` | text built with `string.format` and `table.concat` | 969 | 388 | 0.40 | 1655 | 1045 | 0.63 |
| `bytes` | `string.byte`, `string.char` and `string.sub` | 1433 | 1062 | 0.74 | 3917 | 3111 | 0.79 |
| `closures` | creating and calling closures | 813 | 743 | 0.91 | 2568 | 2121 | 0.83 |
| `coroutines` | switching between coroutines | 599 | 380 | 0.64 | 1224 | 1169 | 0.96 |
| `fib` | recursive calls | 661 | 595 | 0.90 | 1731 | 1414 | 0.82 |
| `fields` | counting words in a table | 1298 | 1060 | 0.82 | 3301 | 2561 | 0.78 |
| `files` | writing and reading files | 1057 | 899 | 0.85 | 2126 | 2107 | 0.99 |
| `float` | arithmetic with floats | 419 | 377 | 0.90 | 1466 | 1276 | 0.87 |
| `garbage` | many small tables that are dropped | 1136 | 1001 | 0.88 | 1456 | 1159 | 0.80 |
| `inserts` | appending to tables | 1440 | 1118 | 0.78 | 3405 | 2602 | 0.76 |
| `integers` | integer and bit operations | 941 | 860 | 0.91 | 3301 | 2573 | 0.78 |
| `iterators` | iterators written in Lua, one around the other | 1283 | 1028 | 0.80 | 3888 | 2846 | 0.73 |
| `joining` | `table.concat` and `..` | 1474 | 670 | 0.45 | 3486 | 1831 | 0.53 |
| `metamethods` | operators defined by metatables | 1661 | 1564 | 0.94 | 4390 | 3962 | 0.90 |
| `methods` | method calls on objects | 1334 | 1190 | 0.89 | 4160 | 3399 | 0.82 |
| `patterns` | `gsub`, `gmatch` and `find` | 130 | 95 | 0.73 | 331 | 282 | 0.85 |
| `protected` | `pcall`, `error` and messages | 1553 | 1014 | 0.65 | 3467 | 2899 | 0.84 |
| `recursion` | deep recursion | 1204 | 1032 | 0.86 | 3399 | 3025 | 0.89 |
| `sieve` | reading and writing arrays | 573 | 440 | 0.77 | 916 | 676 | 0.74 |
| `sorting` | `table.sort` | 1801 | 1219 | 0.68 | 2701 | 1660 | 0.61 |
| `strings` | joining strings | 960 | 341 | 0.36 | 1167 | 535 | 0.46 |
| `unicode` | the library `utf8` | 1774 | 1552 | 0.87 | 3384 | 3034 | 0.90 |
| `varargs` | functions with `...` | 1337 | 1096 | 0.82 | 3564 | 3088 | 0.87 |

### Libraries

Each of the 30 libraries processed a large input. Their median cycle ratio was 0.63.

| Library | Content | Cycles, Lua | Cycles, nula | Ratio |
|---|---|---|---|---|
| [markdown](https://github.com/mpeterv/markdown) | Markdown to HTML | 2312 | 551 | 0.24 |
| [lua-yaml](https://github.com/exosite/lua-yaml) | YAML | 6125 | 1601 | 0.26 |
| [lua-xmlparser](https://github.com/jonathanpoelen/lua-xmlparser) | XML | 379 | 149 | 0.39 |
| [lua-csv](https://github.com/geoffleyland/lua-csv) | CSV | 372 | 184 | 0.50 |
| [lua-css-parser](https://github.com/michal-h21/lua-css-parser) | CSS | 208 | 105 | 0.50 |
| [LuaMinify](https://github.com/stravant/LuaMinify) | shortens Lua code | 3677 | 1868 | 0.51 |
| [lbase64](https://github.com/iskolbin/lbase64) | Base64 | 485 | 246 | 0.51 |
| [inifile](https://github.com/bartbes/inifile) | INI files | 753 | 415 | 0.55 |
| [msgpack](https://github.com/kieselsteini/msgpack) | MessagePack | 447 | 249 | 0.56 |
| [ftcsv](https://github.com/FourierTransformer/ftcsv) | CSV | 480 | 274 | 0.57 |
| [jsmn.lua](https://github.com/zserge/jsmn.lua) | JSON | 675 | 404 | 0.60 |
| [lua-htmlparser](https://github.com/msva/lua-htmlparser) | HTML | 2500 | 1524 | 0.61 |
| [json.lua](https://github.com/rxi/json.lua) | JSON | 778 | 478 | 0.61 |
| [dkjson](https://github.com/LuaDist/dkjson) | JSON | 955 | 598 | 0.63 |
| [lua-MessagePack](https://github.com/markstinson/lua-MessagePack) | MessagePack | 361 | 226 | 0.63 |
| [SLAXML](https://github.com/Phrogz/SLAXML) | XML | 548 | 346 | 0.63 |
| [htmlparser-lua](https://github.com/thenumbernine/htmlparser-lua) | HTML | 573 | 363 | 0.63 |
| [json.lua](https://github.com/actboy168/json.lua) | JSON | 616 | 391 | 0.64 |
| [djot.lua](https://github.com/jgm/djot.lua) | Djot to HTML | 463 | 310 | 0.67 |
| [Lua_INI_Parser](https://github.com/ncarrs/Lua_INI_Parser) | INI files | 755 | 519 | 0.69 |
| [basexx](https://github.com/aiq/basexx) | Base16, 32, 64 | 1136 | 794 | 0.70 |
| [lualzw](https://github.com/Rochet2/lualzw) | LZW compression | 842 | 616 | 0.73 |
| [lua-toml](https://github.com/jonstoler/lua-toml) | TOML | 1193 | 910 | 0.76 |
| [xml2lua](https://github.com/manoelcampos/xml2lua) | XML | 712 | 552 | 0.77 |
| [lunajson](https://github.com/grafi-tt/lunajson) | JSON | 421 | 328 | 0.78 |
| [LibDeflate](https://github.com/SafeteeWoW/LibDeflate) | Deflate compression | 2280 | 1859 | 0.82 |
| [pure_lua_SHA](https://github.com/Egor-Skriptunoff/pure_lua_SHA) | SHA-2 | 211 | 179 | 0.85 |
| [lua-parser](https://github.com/thenumbernine/lua-parser) | parser for Lua | 1549 | 1321 | 0.85 |
| [lua-tinyyaml](https://github.com/api7/lua-tinyyaml) | YAML | 1034 | 886 | 0.86 |
| [graphql-lua](https://github.com/bjornbytes/graphql-lua) | GraphQL | 238 | 217 | 0.91 |

`markdown` spends much of its time in `gsub`. The pattern search can skip directly to the next possible match.
The Lua parser frequently appends to tables with metatables. When neither `__len` nor `__newindex` is present,
`table.insert` can append directly. Reusing an existing slot requires no memory growth check.

### Other programs

| Program | Cycles, Lua | Cycles, nula | Ratio |
|---|---|---|---|
| [LuLPeg](https://github.com/pygy/LuLPeg), tests of a library for grammars | 2056 | 1366 | 0.66 |
| [mal](https://github.com/kanaka/mal), an interpreter for Lisp | 2597 | 2028 | 0.78 |
| [actor_post_office](https://github.com/steveyen/actor_post_office), tests with very many coroutines | 2248 | 1547 | 0.69 |

### Single features

These runs use the new scripts in [tests/features](../tests/features). The earlier table did not specify the inputs.
The scripts sort 200,000 integers, replace 1,040,000 bytes with a Lua function, and count instructions at intervals
of 100 in a loop of 10 million iterations. Both interpreters called the hook 208,333 times.

| Program | Cycles, Lua | Cycles, nula | Ratio | Instructions, ratio |
|---|---|---|---|---|
| `table.sort` with an order function | 741 | 613 | 0.83 | 0.95 |
| `gsub` with a function | 268 | 236 | 0.88 | 1.00 |
| `debug.sethook` with a count | 471 | 347 | 0.74 | 0.63 |

### Comparison with the previous version

In a separate run, Lua, nula at `5d555a3` and the new build ran the same inputs five times each.
Both columns give cycles relative to Lua. The count hook here uses the corpus script
`cases/found/speed_count_hook.lua` with an interval of 1,000. All three builds called it 15,060 times.

| Program | Previous / Lua | New / Lua |
|---|---|---|
| `metamethods` | 1.16 | 0.94 |
| `luaparser.big` | 1.24 | 0.82 |
| `speed_count_hook` | 1.36 | 0.61 |

## Memory

Peak resident memory in MiB for the programs in `tests/bench`, measured with GNU time.
Peak memory was higher in 21 of the 23 programs, with a median nula/Lua ratio of 1.22 across the suite.

| Program | Lua | nula | Ratio |
|---|---|---|---|
| `building` | 5.3 | 4.4 | 0.83 |
| `bytes` | 3.1 | 3.4 | 1.09 |
| `closures` | 2.1 | 2.6 | 1.25 |
| `coroutines` | 2.1 | 2.6 | 1.22 |
| `fib` | 2.2 | 2.6 | 1.19 |
| `fields` | 2.5 | 2.9 | 1.16 |
| `files` | 12.4 | 16.4 | 1.33 |
| `float` | 2.2 | 2.8 | 1.27 |
| `garbage` | 24.6 | 32.0 | 1.30 |
| `inserts` | 4.3 | 5.8 | 1.33 |
| `integers` | 2.2 | 2.6 | 1.21 |
| `iterators` | 2.1 | 2.8 | 1.31 |
| `joining` | 4.5 | 4.7 | 1.05 |
| `metamethods` | 2.1 | 2.6 | 1.22 |
| `methods` | 2.1 | 2.6 | 1.24 |
| `patterns` | 2.2 | 2.7 | 1.25 |
| `protected` | 2.1 | 2.6 | 1.21 |
| `recursion` | 18.4 | 22.8 | 1.24 |
| `sieve` | 34.0 | 34.8 | 1.02 |
| `sorting` | 10.4 | 8.5 | 0.82 |
| `strings` | 5.3 | 6.5 | 1.22 |
| `unicode` | 2.8 | 3.1 | 1.09 |
| `varargs` | 2.1 | 2.6 | 1.22 |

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
Each pair ran on the same logical CPU, reversing the order each round. The reported value for each metric
is its minimum over five rounds. Every run had to exit successfully with matching output and diagnostics.
`perf stat` recorded `cycles:u`, `instructions:u` and `task-clock`. The last includes kernel time and the cost
of the measurement wrappers. The repository and external suites ran concurrently on separate physical cores.
CPU time can vary with clock frequency and other activity on the machine.

Run the repository benchmarks with the following commands. The script runs Lua first in every pair and reports
cycles, instructions and peak memory.

```sh
tests/bench.sh /path/to/lua bin/lua
tests/bench.sh /path/to/lua bin/lua ../features/sortfn ../features/gsubfn ../features/hooks
```

The external inputs came from the local `lua-corpus` revision `a92369a71349`. They are outside this repository.
The 30 library cases have names ending in `.big` in `cases.tsv`. The other three are `lulpeg.lpeg-test`,
`mal.steps-long` and `actorpost.tests`. Both interpreters used the same working directories, module paths,
arguments and Bubblewrap environment for each case.
