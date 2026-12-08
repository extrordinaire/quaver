# Line maps and traceback mapping

A crash log from minified or bundled code names output files and lines. With
`maps=true` Quaver writes a line map beside the output, and
`quaver.linemap` rewrites any text holding `file:line` positions (error
messages, `debug.traceback` frames, `<file:line>` function locations) back to
the original files and lines.

## Emitting a map

```lua
maps = true
```

| Output | Map |
| --- | --- |
| CLI module directory | `<output>/quaver-map.lua` |
| CLI bundle | `<output>.map.lua` |
| Ballad (files or bundle) | `quaver-map.lua` asset |

The API exposes the same data: `require('quaver.maps').files(result)` after
`build`, or `.bundle(result, name)` after `bundle(result)`, and
`.render(data)` for the text.

Lines are tracked through every pass that changes text: flavor
specialization (removed branches), facade selection, mangling (which never
moves lines), minification, and bundle assembly. Verbatim source spans keep
their exact lines; generated glue inherits the line before it.

## Which level keeps tracebacks useful

| Level | Output lines | What a position maps to |
| --- | --- | --- |
| `none`, `safe` | one per source line | the exact original line |
| `compact` | one per module | a range, `path:first-last` (the whole module) |
| `mangle` bundle | one for the whole bundle | nothing: a line holding several modules is left as is |

`safe` is the level for debuggable artifacts. Lua reports lines, not
columns, so once code shares a line no map can tell which statement failed.
For modman's tree `compact` saves about 3% over `safe` (299,865 versus
309,105 bytes) and makes every frame point at line 1.

Module-file output at `safe` keeps line numbers identical; the map then
mostly turns output paths back into source paths. Bundles move every module:
there the map is what makes a trace readable. Errors raised while a bundled
module initializes cross the bundle loader's `pcall`, so their frames show the
loader (unmapped) rather than the module.

## Format

The map is plain Lua data, like `quaver-contract.lua`, so Lua code reads it
without a JSON parser:

```lua
return {
 ["compiler_version"]="0.2.0",
 ["entry"]="main",
 ["files"]={
  ["modman/log.lua"]={
   {1,12,1,712}
  },
  ["app.lua"]={
   {11,1,1,9},
   {22,2,1,1,40}
  }
 },
 ["format"]="quaver-line-map",
 ["minification"]="safe",
 ["mode"]="closure",
 ["schema_version"]=1,
 ["sources"]={
  {["module"]="modman.log",["path"]="src/modman/log.lua"}
 }
}
```

`files` is keyed by the output path relative to the output directory (the
bundle's file name for bundles). Each row is `{g, s, o, n}`: output lines `g`
to `g+n-1` come from lines `o` to `o+n-1` of `sources[s]`. A row
`{g, s, o, 1, last}` is one collapsed output line holding source lines `o` to
`last`. Lines without a row (bundle loader code) are not mapped. Rows are
sorted by `g`, so a lookup is a binary search.

Why not Source Map v3: its mappings are column-based segments in base64 VLQ,
designed for JavaScript stack traces that carry columns. Lua's carry only
`chunkname:line`, so columns would add a decoder and bytes for information no
Lua trace contains. A run-length line table is exact for what Lua reports,
small (one row per module at `safe`), and readable by a short function in any
Lua version.

## Mapping a traceback

```lua
local linemap = require('quaver.linemap')
local map = linemap.read('/opt/modman/quaver-map.lua')
local text = linemap.rewrite(map, traceback, {base = '/opt/modman'})
local where = linemap.lookup(map, '/opt/modman/modman/log.lua', 514, '/opt/modman')
-- {path='src/modman/log.lua', module='modman.log', line=514, last_line=514}
```

- `linemap.load(text_or_table)`, `linemap.read(path)`: decode a map. The text
  is evaluated with an empty environment; maps are trusted build artifacts.
- `linemap.lookup(map, chunk, line, base?)`: the original position, or `nil`.
- `linemap.rewrite(map, text, {base=, root=})`: the rewritten text and the
  number of positions changed. `root` prefixes the original paths.
- `linemap.file(map, chunk, base?)`: the map key a chunk name refers to.

Chunk names match a map key exactly, by a `/key` suffix, or by the tail of a
`...`-abbreviated name, which Lua and LuaJIT print for long paths. Pass
`base`, the directory the output runs from: without it, a dependency's own
`main.lua` or a directory named like a module prefix can be taken for an
output file. Positions the map does not know are left untouched.

`quaver.linemap` has no dependencies and runs on Lua 5.1 to 5.4 and LuaJIT,
so an application can ship it and map traces in its crash handler, or a tool
can map a saved log later:

```sh
lua src/main.lua map --base /opt/modman /opt/modman/quaver-map.lua crash.txt
some-command 2>&1 | lua src/main.lua map dist/quaver-map.lua
```

## In modman

modman logs crashes through topaz (`docs/LOGS.md`): the crash record's
`err.stack` holds the traceback. Two ways to use the map, neither requiring a
change to Quaver:

- offline: extract `err.stack` from the NDJSON record and run `quaver map`
  over it, as `scripts/e2e-modman.sh` does;
- at crash time: ship `quaver-map.lua` beside the artifact and, in the crash
  path, call `linemap.rewrite(linemap.read(map_path), stack, {base = dir})`
  when the map exists, keeping the raw stack too. `quaver/linemap.lua` can be
  vendored as one file.
