# Speed and memory

nula is compared with the reference implementation, Lua 5.4.9 from [lua.org](https://www.lua.org), called "Lua" in the tables. A
ratio below 1 means that nula needs less.

Both were measured on a laptop with an AMD processor, Linux and gcc 13.3. Lua is built with its default options (`-O2`), nula with
`-d:release` (`-O3`). The counts are for user mode, from `perf stat`, the best of five runs. Instructions repeat within 0.1 %,
cycles vary by up to 15 % between runs.

Lua built with `-O3` needs 0.94 to 1.07 of its cycles with `-O2` for the programs in `tests/bench`, 0.99 in the median. `protected` is left
out of this comparison, see below.

## Speed

The programs are in `tests/bench`. Cycles and instructions are in millions.

| Program | Content | Cycles, Lua | Cycles, nula | Ratio | Instructions, Lua | Instructions, nula | Ratio |
|---|---|---|---|---|---|---|---|
| `building` | text built with `string.format` and `table.concat` | 793 | 396 | 0.50 | 1658 | 1053 | 0.64 |
| `bytes` | `string.byte`, `string.char` and `string.sub` | 1415 | 1054 | 0.74 | 3918 | 3084 | 0.79 |
| `closures` | creating and calling closures | 775 | 748 | 0.97 | 2568 | 2222 | 0.87 |
| `coroutines` | switching between coroutines | 542 | 376 | 0.69 | 1222 | 1168 | 0.96 |
| `fib` | recursive calls | 623 | 570 | 0.91 | 1731 | 1457 | 0.84 |
| `fields` | counting words in a table | 1121 | 971 | 0.87 | 3302 | 2697 | 0.82 |
| `files` | writing and reading files | 925 | 829 | 0.90 | 2114 | 2094 | 0.99 |
| `float` | arithmetic with floats | 374 | 353 | 0.94 | 1466 | 1266 | 0.86 |
| `garbage` | many small tables that are dropped | 992 | 837 | 0.84 | 1455 | 1182 | 0.81 |
| `inserts` | appending to tables | 1319 | 1024 | 0.78 | 3405 | 2608 | 0.77 |
| `integers` | integer and bit operations | 912 | 819 | 0.90 | 3301 | 2567 | 0.78 |
| `iterators` | iterators written in Lua, one around the other | 1237 | 919 | 0.74 | 3888 | 2892 | 0.74 |
| `joining` | `table.concat` and `..` | 1376 | 636 | 0.46 | 3485 | 1832 | 0.53 |
| `metamethods` | operators defined by metatables | 1614 | 1834 | 1.14 | 4394 | 4723 | 1.07 |
| `methods` | method calls on objects | 1296 | 1250 | 0.96 | 4160 | 3652 | 0.88 |
| `patterns` | `gsub`, `gmatch` and `find` | 129 | 91 | 0.70 | 331 | 280 | 0.84 |
| `protected` | `pcall`, `error` and messages | 1545 | 981 | 0.63 | 3868 | 2864 | 0.74 |
| `recursion` | deep recursion | 1117 | 1086 | 0.97 | 3399 | 3243 | 0.95 |
| `sieve` | reading and writing arrays | 541 | 444 | 0.82 | 916 | 680 | 0.74 |
| `sorting` | `table.sort` | 1926 | 1254 | 0.65 | 2700 | 1683 | 0.62 |
| `strings` | joining strings | 547 | 235 | 0.43 | 1167 | 536 | 0.46 |
| `unicode` | the library `utf8` | 1317 | 1109 | 0.84 | 3384 | 3045 | 0.90 |
| `varargs` | functions with `...` | 1291 | 1062 | 0.82 | 3561 | 3119 | 0.88 |

The cost of `protected` in Lua varies from 1500 to 3000 million cycles between runs, in nula from 970 to 1080.

30 public libraries, each working on a larger input. The libraries are not part of this repository. Cycles are in millions, the best
of two runs. The median is 0.69, 29 of the 30 are faster in nula.

| Library | Content | Cycles, Lua | Cycles, nula | Ratio |
|---|---|---|---|---|
| [markdown](https://github.com/mpeterv/markdown) | Markdown to HTML | 2353 | 540 | 0.23 |
| [lua-yaml](https://github.com/exosite/lua-yaml) | YAML | 4538 | 1401 | 0.31 |
| [lbase64](https://github.com/iskolbin/lbase64) | Base64 | 516 | 248 | 0.48 |
| [lua-xmlparser](https://github.com/jonathanpoelen/lua-xmlparser) | XML | 293 | 144 | 0.49 |
| [lua-csv](https://github.com/geoffleyland/lua-csv) | CSV | 387 | 196 | 0.51 |
| [lua-css-parser](https://github.com/michal-h21/lua-css-parser) | CSS | 220 | 112 | 0.51 |
| [msgpack](https://github.com/kieselsteini/msgpack) | MessagePack | 412 | 213 | 0.52 |
| [LuaMinify](https://github.com/stravant/LuaMinify) | shortens Lua code | 3536 | 1856 | 0.52 |
| [ftcsv](https://github.com/FourierTransformer/ftcsv) | CSV | 484 | 277 | 0.57 |
| [inifile](https://github.com/bartbes/inifile) | INI files | 601 | 358 | 0.60 |
| [htmlparser-lua](https://github.com/thenumbernine/htmlparser-lua) | HTML | 549 | 363 | 0.66 |
| [basexx](https://github.com/aiq/basexx) | Base16, 32, 64 | 1138 | 775 | 0.68 |
| [json.lua](https://github.com/rxi/json.lua) | JSON | 692 | 472 | 0.68 |
| [djot.lua](https://github.com/jgm/djot.lua) | Djot to HTML | 435 | 299 | 0.69 |
| [jsmn.lua](https://github.com/zserge/jsmn.lua) | JSON | 689 | 478 | 0.69 |
| [lua-MessagePack](https://github.com/markstinson/lua-MessagePack) | MessagePack | 327 | 227 | 0.69 |
| [dkjson](https://github.com/LuaDist/dkjson) | JSON | 750 | 523 | 0.70 |
| [SLAXML](https://github.com/Phrogz/SLAXML) | XML | 460 | 326 | 0.71 |
| [Lua_INI_Parser](https://github.com/ncarrs/Lua_INI_Parser) | INI files | 728 | 530 | 0.73 |
| [json.lua](https://github.com/actboy168/json.lua) | JSON | 478 | 351 | 0.73 |
| [xml2lua](https://github.com/manoelcampos/xml2lua) | XML | 625 | 459 | 0.73 |
| [lualzw](https://github.com/Rochet2/lualzw) | LZW compression | 844 | 627 | 0.74 |
| [lunajson](https://github.com/grafi-tt/lunajson) | JSON | 376 | 298 | 0.79 |
| [lua-toml](https://github.com/jonstoler/lua-toml) | TOML | 1056 | 846 | 0.80 |
| [LibDeflate](https://github.com/SafeteeWoW/LibDeflate) | Deflate compression | 2232 | 1799 | 0.81 |
| [lua-tinyyaml](https://github.com/api7/lua-tinyyaml) | YAML | 832 | 758 | 0.91 |
| [pure_lua_SHA](https://github.com/Egor-Skriptunoff/pure_lua_SHA) | SHA-2 | 213 | 197 | 0.92 |
| [graphql-lua](https://github.com/bjornbytes/graphql-lua) | GraphQL | 228 | 211 | 0.93 |
| [lua-htmlparser](https://github.com/msva/lua-htmlparser) | HTML | 2230 | 2173 | 0.97 |
| [lua-parser](https://github.com/thenumbernine/lua-parser) | parser for Lua | 1685 | 1861 | 1.10 |

`markdown` is 4 times as fast because it replaces text with `gsub` most of the time. The pattern search of nula goes directly to the
next place where a match can begin.

`lua-parser` needs 0.95 of the instructions, but the processor waits more often: it predicts 2.3 times as many branches wrong, has
2.1 to 2.5 times as many misses in the first cache for code, and about 4 times as many in the first cache for data. Part of the
reason are the reference counts, which are read, tested and written with each copy of a table or a string. Its ratio varied from 1.10
to 1.31 between runs.

Three programs of another kind:

| Program | Cycles, Lua | Cycles, nula | Ratio |
|---|---|---|---|
| [LuLPeg](https://github.com/pygy/LuLPeg), tests of a library for grammars | 1701 | 1192 | 0.70 |
| [mal](https://github.com/kanaka/mal), an interpreter for Lisp | 2562 | 2052 | 0.80 |
| [actor_post_office](https://github.com/steveyen/actor_post_office), tests with very many coroutines | 2066 | 1416 | 0.69 |

Single features, each in a program that does nothing else:

| Program | Cycles, Lua | Cycles, nula | Ratio | Instructions, ratio |
|---|---|---|---|---|
| `table.sort` with an order function | 856 | 689 | 0.80 | 0.94 |
| `gsub` with a function | 201 | 170 | 0.85 | 0.89 |
| `debug.sethook` with a count | 342 | 516 | 1.51 | 0.93 |

Metamethods written in Lua are slower than in Lua, see `metamethods` in the first table.

## Memory

Peak memory of the process for the programs in `tests/bench`, in megabytes. An empty script needs about 2.0 MB in Lua and 2.7 MB in
nula.

| Program | Lua | nula | Ratio |
|---|---|---|---|
| `building` | 5.3 | 4.4 | 0.84 |
| `bytes` | 3.0 | 3.3 | 1.11 |
| `closures` | 2.2 | 2.6 | 1.20 |
| `coroutines` | 2.2 | 2.6 | 1.18 |
| `fib` | 2.1 | 2.6 | 1.25 |
| `fields` | 2.6 | 3.0 | 1.17 |
| `files` | 12.4 | 13.3 | 1.07 |
| `float` | 2.2 | 2.8 | 1.25 |
| `garbage` | 24.5 | 32.0 | 1.31 |
| `inserts` | 4.3 | 5.8 | 1.35 |
| `integers` | 2.1 | 2.6 | 1.25 |
| `iterators` | 2.2 | 2.8 | 1.28 |
| `joining` | 4.4 | 4.7 | 1.08 |
| `metamethods` | 2.1 | 2.6 | 1.22 |
| `methods` | 2.1 | 2.6 | 1.25 |
| `patterns` | 2.2 | 2.8 | 1.27 |
| `protected` | 2.2 | 2.6 | 1.20 |
| `recursion` | 18.3 | 22.8 | 1.25 |
| `sieve` | 33.9 | 34.9 | 1.03 |
| `sorting` | 10.4 | 8.5 | 0.82 |
| `strings` | 5.3 | 6.5 | 1.21 |
| `unicode` | 2.9 | 3.1 | 1.08 |
| `varargs` | 2.1 | 2.6 | 1.22 |

Growth of the process for each object after a collection, in bytes:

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

## Measuring

```
perf stat -e cycles:u,instructions:u bin/lua tests/bench/fib.lua
perf stat -e cycles:u,instructions:u /path/to/lua tests/bench/fib.lua
```
