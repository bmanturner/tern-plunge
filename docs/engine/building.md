# Building and testing

A Plunge game lives in `games/<name>/`. `tools/build.py` turns it, together with the engine, into a Tern
plugin folder (`dist/<name>/`) that fits Tern's limits, and `tools/test.py` runs every check in the
project. Both are Python 3.9 standard library only.

```sh
python3 tools/build.py hello              # build games/hello into dist/hello
python3 tools/build.py hello --out out/x  # elsewhere
python3 tools/build.py --gen [hello]      # only regenerate games/<name>/gen/*.luau from JSON
python3 tools/test.py                     # everything
```

`--no-strip` keeps comments and layout in the bundled modules (for reading runtime errors); `--quiet`
prints only warnings and errors.

## `game.json`

```json
{
	"id": "plunge-hello",
	"name": "Plunge Hello",
	"version": "0.1.0",
	"description": "One line.",
	"entry": "main.luau",
	"blocks": [{ "id": "hello", "title": "Plunge Hello", "kind": "hello" }],
	"images": ["assets/tiles.png"],
	"sounds": ["assets/jump.ogg"],
	"data": ["assets/level1.json"],
	"files": ["LICENSE.txt"],
	"styles": ["game.css"],
	"helper": false,
	"host": true
}
```

| Key | Default | Meaning |
| --- | --- | --- |
| `id` | required | Plugin id: a lowercase letter, then lowercase letters, digits or `-`, 1–32 long |
| `name` | required | Display name, 1–64 characters |
| `version` | required | Free-form |
| `description` | `""` | One line |
| `entry` | `main.luau` | The module that returns the Game |
| `blocks` | one block `game` titled `name` | Tern block types. `id` and `title` are required (the palette row is "New *title*"); `icon`, `palette`, `fullscreen` pass through to `plugin.toml`; `kind` (default: the id) reaches the UI bundle in the block's model |
| `images` | `[]` | PNG files declared in `[ui.main] images`; canvas items name them by file stem, so stems must be unique |
| `sounds`, `data`, `files` | `[]` | Copied into the package at the same relative path |
| `styles` | `[]` | Game CSS appended after the engine's `engine/tern/pane.css` into the package's one `pane.css` |
| `helper` | `false` | Copy `helper/target/release/plunge-helper` to `bin/plunge-helper` (a warning if it is not built) |
| `host` | `true` | Ship the host half (`host.luau`, top-level `host` key) |

All paths are relative to `games/<name>/` and must stay inside it. Unknown keys are errors.

## What a build does

1. **Data.** Every JSON file in `data` and every `*.json` under `games/<name>/assets/` becomes
   `games/<name>/gen/<stem>.luau`, a module returning the same table (keys sorted, so output is
   deterministic; `null` object fields are left out, `null` inside an array is an error). Game code
   requires it as `require("./gen/<stem>")`, which works the same under the `luau` CLI and in the bundle.
   Stale generated modules are removed. `gen/` is gitignored; `tools/test.py` regenerates it first.
2. **Bundle.** Starting from the UI adapter `engine/tern/ui_main.luau`, the build follows every
   `require("./…")`/`require("../…")` string literal, resolved like the `luau` CLI: against the
   requiring file's folder, trying `x.luau` then `x/init.luau` (inside `x/init.luau`, `./` is relative to
   the folder holding `x`, and `@self/` to `x` itself). Each module is collected once and wrapped in a
   function keyed by its canonical path (repo-relative, no extension, e.g. `engine/src/plunge`), and its
   requires are rewritten to those keys. The functions are packed into `plunge_b1.luau`, `plunge_b2.luau`, …
   (about 200 KiB each, at most 30), comments stripped. The generated entry `ui.luau` is a small loader:
   it maps each key to its module's stem, loads that module with Tern's stem `require` on first use, runs
   each module body once, on its first require, and caches the result (nil included).
   Modules required at load time come first, so modules only required inside functions sit in later
   bundle modules that load when first needed.
   Errors: a require that is not a single string literal, a non-relative path (Tern's stem lookup is
   never used from source), a missing or ambiguous module, a path leaving the project, and a cycle of
   requires that all run at load time (a cycle through a require inside a function is fine).
3. **Adapters.** The build points the require on the line marked `-- plunge:game` in
   `engine/tern/ui_main.luau` at the game's `entry`, so the adapter gets the Game from
   `require(<game entry>)`. With `host`, it writes `engine/tern/host_main.luau` as `host.luau`, replacing
   the line marked `-- plunge:blocks` (`local NAME: TYPE = …`) with the game's blocks as
   `{ { id = "…", kind = "…" }, … }`. Each adapter must keep exactly one such marked line.
4. **Package.** `plugin.toml` (schema 1: identity, `host = "host.luau"`, `[ui.main]` with
   `entry = "ui.luau"`, `styles = ["pane.css"]`, `modules`, `images`, then `[[blocks]]`), the bundle,
   `pane.css`, images, copied files, the helper, and `games/<name>/tests/*.txt` scenarios into `tests/`.
   The output folder is replaced only if it is empty or was written by the build (its `plugin.toml`
   starts with `# Generated by tools/build.py`).
5. **Report.** Modules and bytes per bundle module, UI source total, bytes loaded at startup, images,
   styles and manifest size.

## Limits and how they are checked

Every check runs before anything is written; all failures are reported together.

| Limit | Check |
| --- | --- |
| ≤ 32 UI modules per entry | error (the bundler itself stops at 30) |
| ≤ 1,048,576 bytes of UI source (entry + modules, comments count) | error |
| Source loaded at startup counts against the 50 ms init budget (≈450 KiB works, 600 KiB faults) | warning above 400 KiB: the bytes of `ui.luau` plus every bundle module holding a module that runs at load time. Require big modules inside functions to defer them |
| ≤ 32 images, each ≤ 262,144 bytes, ≤ 1,048,576 in all, PNG content, unique stems | error |
| `plugin.toml` ≤ 64 KiB | error |
| Styles ≤ 256 KiB in all | error |
| No `url(` in bundle CSS (comments ignored) | error |
| Inline `style` attributes (refused by Tern at runtime) | not detectable at build time |

## Tests: `python3 tools/test.py`

Steps, each printed as PASS/FAIL/SKIP with its time, continuing past failures; a summary table at the
end; exit status 1 if any step failed.

| Step | What it runs |
| --- | --- |
| `gen` | data JSON → `gen/*.luau` for every game (runs whenever `luau`, `unit`, `build` or `tern` does) |
| `luau` | `luau-analyze` over `engine/src`, `engine/tern`, `engine/tests` and every game's Luau except `gen/`. The host adapter uses Tern's `tern` global, and `luau-analyze` cannot read Tern's type file (`tern plugin types`, luau-lsp syntax), so a copy of it is analyzed under `out/analyze/` beside a `.luaurc` declaring `tern` |
| `lint` | lexes every shipped Luau file (`engine/src`, `engine/tern` except `host_main.luau`, each game's sources outside `tests/` and `gen/`) and fails, with file:line, on any bare use of a global the Tern UI bundle lacks: `setmetatable getmetatable rawget rawset rawequal xpcall print unpack newproxy vector _G _VERSION getfenv setfenv loadstring collectgarbage os debug coroutine`. Fields and methods (`table.unpack`, `t:print()`), table keys, strings and comments are fine; a local with one of those names is reported too |
| `unit` | every `engine/tests/*.test.luau` and `games/*/tests/*.test.luau` under `luau`, from the repo root, in parallel |
| `tools` | `python3 -m unittest discover -s tools/tests` |
| `helper` | `cargo test` in `helper/` (SKIP without `helper/Cargo.toml`) |
| `build` | `tools/build.py` for every game with a `game.json` |
| `tern` | `tern plugin test dist/<game> --out out/tern/<game>` for every built game with scenarios, listing the shot PNGs |

Flags:

- `--only STEP[,STEP]` (repeatable): `luau`, `lint`, `unit`, `tools`, `helper`, `build`, `tern` (`tern` builds first).
- `--game NAME`: limit game-specific work (data, analysis, game unit tests, build, Tern) to one game;
  engine checks still run.
- `-k PATTERN`: run only the Luau unit test files whose path contains PATTERN (or matches it as a glob).
- `--quiet`: only step lines, failures and the summary.
