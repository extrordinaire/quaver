# Dynamic loading, keep rules, and the closure mode

A tree-shaker only sees literal `require("name")` edges. A module loaded by a
computed name (`require("app." .. name .. "_cmd")`), through an alias
(`local r = require`), or by a custom searcher is invisible to it: without
help it would be dropped from the output. Quaver never guesses. It finds every
such site, reports it with its file and line, and fails the build until a
*keep rule* says which modules the site can load.

## What the scanner reports

`quaver.loading.scan(source, id)` reads tokens only; nothing is evaluated.

| Found | Kind | Treated as |
| --- | --- | --- |
| `require "x"`, `require("x")` | literal edge | dependency |
| `pcall(require, "x")` | optional edge | kept when the module is in the inventory; may be absent at run time |
| `require(expr)` | `computed` site | needs a keep rule |
| `require` used as a value, `pcall(require, expr)` | `alias` site | needs a keep rule |
| `package.searchers`, `package.loaders`, `package[...]` | `package` site | needs a keep rule |
| `load`, `loadstring`, `loadfile`, `dofile` | `loader` site | needs a keep rule (closure mode only) |
| `_G`, `_ENV`, `getfenv`, `setfenv` | `environment` site | needs a keep rule (closure mode only) |
| `debug.*` other than the two below | `reflection` site | needs a keep rule (closure mode only) |
| `debug.traceback`, `debug.getinfo`, `_G.name` (a named global) | introspection | accepted by the closure mode, rejected by Strict |

`package.loaded` and `package.preload` are not sites: they read or register
modules but never make the loader search the inventory. Method calls and
fields named `require` (`host.require(...)`, `{require = ...}` keys) are
ordinary code.

For a computed site the scanner also suggests a glob from the literal parts of
the expression: `require("app." .. name .. "_cmd")` suggests `app.*_cmd`. The
suggestion is only printed; it never covers the site by itself.

Every report (text and `quaver-contract.lua`) lists the sites with their
status (`covered`, `uncovered`, `preserved` in Conservative mode, `rejected`
in Strict), what covers them, the introspection found, and the optional
dependencies with `retained`, `external` or `absent`.

## Keep rules

Module patterns are dotted ids with globs: `*` matches inside one segment,
`**` across segments (`app.*_cmd`, `clingy.**`).

```lua
keep = {
  -- An extra root: kept with its literal dependencies, covers no site.
  {pattern = 'node', reason = 'second entry, started by the native binary'},
  -- Modules app.cli loads by name: kept when app.cli is kept, and every
  -- dynamic site in app.cli counts as covered.
  {from = 'app.cli', pattern = 'app.*_cmd', reason = 'commands are loaded by name'},
  -- Restrict coverage to one line of the module.
  {from = 'app.plugins', line = 12, pattern = {'app.plugin.*'}},
  -- A site that loads nothing from this inventory (third-party plugins).
  {from = 'app.host', reason = 'plugins are installed separately'},
  -- Plain strings are extra roots too.
  'app.migrations.*',
}
```

| Field | Meaning |
| --- | --- |
| `pattern` | module id or glob, or an array of them; matching inventory modules are kept |
| `from` | module id or glob; the rule applies when that module is kept, and covers its dynamic sites |
| `line` | with `from`: cover only the site on that line |
| `reason` | recorded in the report; required for a rule without `pattern` |

Source annotations do the same from the code, on the site's line or on a
comment-only line directly above it:

```lua
--quaver:keep app.plugin.*
local ok, plugin = pcall(require, "app.plugin." .. name)

local mod = require(name) --quaver:dynamic third-party plugins, not in this artifact
```

`--quaver:keep <patterns>` keeps the matching modules and covers the site;
`--quaver:dynamic <reason>` only covers it.

Globs need the complete inventory (`modules`, Ballad source assets, or the
CLI's root scan). With only a lazy `load` callback, a glob fails with `QV203`;
exact ids still work. A pattern that matches nothing is a `QV112` warning; an
exact id that cannot be loaded is `QV103`.

## Policy

| Option | Default | Effect |
| --- | --- | --- |
| `dynamic_requires` | `'error'` | an uncovered site fails with `QV102`, naming `path:line`, the expression, and a suggested rule |
| | `'warn'` | an uncovered site is a `QV102` warning and the build continues; modules it would load may be missing |

Conservative mode keeps every module anyway: it reports sites as `preserved`
and never fails on them.

## Externals

`externals` names modules that are present at run time but not in the
inventory (dependencies from the Moonstone environment, C modules). It accepts
the old map form and globs, in either a map or an array:

```lua
externals = {'ffi', 'modman_native', 'clingy', 'clingy.**'}
externals = {['clingy.**'] = true}
```

An optional edge (`pcall(require, "x")`) to a module that is neither in the
inventory nor external is fine: it is reported as `absent`.

## Modes

| Mode | Removes modules | Removes exports | Minifies | Needs |
| --- | --- | --- | --- | --- |
| `conservative` (default) | no | no | no | complete inventory |
| `closure` | unreachable ones | no | yes | literal and optional edges, keep rules, every site covered |
| `strict` | unreachable ones | with facade profiles | yes | the above plus export and initializer proofs; no reflection |

`mode='closure'` proves reachability only. The retained set is the closure of
the entry, unscoped keep rules, and keep rules of retained modules, over
literal and optional edges. It performs no export or initializer proofs, so
it applies to ordinary applications that Strict's proof model rejects (for
modman, five modules fail Strict's export proof with `QV104`). It cannot take
facade profiles (`QV001`) and emits ordinary module files only: the private
bundle loader stays a Strict artifact (`QV110`). The CLI scans the `roots`
into a complete inventory for the closure mode or whenever `keep` is set,
selecting Moonstone flavor files (`name@luajit.lua`) for the target first;
without a target, tagged files are skipped and the base file is used.

Strict accepts covered `computed`, `alias` and `package` sites, and keeps
rejecting loaders, environment access and the debug library, because those
can undermine its proofs; the closure mode makes no such proofs.

Mangling still rejects reflective code with `QV111`, so a program that uses
`debug` or `package` can be minified with `safe` or `compact` but not
`mangle`.

## modman

The patterns found in modman's `src/` (December 2026) and how each is handled:

| Pattern | Where | Handling |
| --- | --- | --- |
| `pcall(require, "modman_native")`, `"clingy.context"`, `"ffi"`, `"socket"` | `modman.log`, `modman.config`, `topaz.clock` | optional edges; declared external |
| second entry `src/node.lua`, started by the native node binary | `build.zig` | `keep = {{pattern = 'node', reason = ...}}` |
| `debug.getinfo(1, "S")` to find `src/`, then `package.path` | `main.lua` | introspection; fine in the closure mode |
| `debug.traceback` | `topaz.errors` | introspection |
| `_G.arg` | `modman.config` | introspection |
| command modules (`modman.*_cmd`) | `modman.cli` | literal requires today; a future computed form needs `{from='modman.cli', pattern='modman.*_cmd'}` |
| flavor files such as `clingy/session_io@luajit.lua` | Clingy sources | chosen by Moonstone before analysis; the installed environment already holds one file |

modman has no computed `require` in its own sources today. Its dependencies
are external: Clingy's build tools (`clingy.build`) use `require(name)`, so
an inventory that includes Clingy's sources needs a keep rule for that site.
`scripts/e2e-modman.sh` checks all of this against a copy of modman's tree.
