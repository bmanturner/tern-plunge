# Building and testing

The project's own games live in `games/<name>/`; a user's game can live in any folder holding a
`game.json` (see [docs/design/tinkerers.md](../design/tinkerers.md)). `tools/build.py` turns a game,
together with the engine, into a Tern plugin folder that fits Tern's limits, and `tools/test.py` runs every
check in the project. Both are Python 3.9 standard library only.

```sh
python3 tools/build.py hello                        # build games/hello into dist/hello
python3 tools/build.py hello --out out/x            # elsewhere
python3 tools/build.py ~/Plunge/moon-miner --out OUT  # a game folder anywhere (absolute or relative path)
python3 tools/build.py ~/Plunge/moon-miner --out OUT --id plunge-dev-moon-miner --json
python3 tools/build.py --gen [hello]                # only regenerate the game's gen/ (data JSON, assets section)
python3 tools/test.py                               # everything
```

The game argument is a folder name under `games/` when `games/<name>/game.json` exists, else the path of a
folder holding a `game.json` (`--gen` takes the same). `--out` defaults to `dist/<name>` for a game inside the
project and `<game>/.plunge/build` for one outside it. `--id ID` replaces the manifest id (`game.json`'s own
`id` is then not checked); Tern names block kinds `<plugin id>.<block id>`, so the kinds follow.
`--no-strip` keeps comments and layout in the bundled modules (for reading runtime errors); `--quiet`
prints only warnings and errors. `--max-gain G` caps the helper's master gain at G (0..1) in this build:
every `--max-gain` in `helperArgs` above G is lowered and one is added when there is none; a game whose
helper has no host half is refused. `tools/live/live.py` builds its frozen copy with `--max-gain 0.2` for the
bench and `--max-gain 0` (silent) for the demos.

`--json` prints one JSON object and nothing else (warnings go into it):

```json
{"ok": true, "changed": true, "warnings": [], "out": "/abs/out"}
{"ok": false, "error": {"file": "main.luau", "line": 42, "message": "require(\"./enemy\"): no module at enemy.luau or enemy/init.luau"}}
```

The second form exits 1. `file` is relative to the game folder when the problem is in it (else to the
project, or absolute), `null` when the error is about no one file (limits, several problems at once);
`line` is `null` when unknown; `message` leaves the location out. Without `--json` an error prints as
`error: main.luau:42: message`.

From Python, `plunge_build.build_game(dir, out, id=None, quiet=True)` builds and returns a `Result` with
`changed` (whether the output folder changed), `warnings` and `report` (the report lines), printing them
unless `quiet`; it raises `BuildError` with `.file`, `.line` and `.message` as above.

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
	"host": true,
	"assets": {
		"atlases": { "hero": "assets/hero.atlas.json" },
		"maps": {
			"level1": {
				"tmx": "assets-src/kenney/tiny-dungeon/Tiled/sampleMap.tmx",
				"solid": ["1-12"], "collide": ["Dungeon"], "image": { "tilemap": "dungeon" }
			}
		},
		"sounds": { "jump": "assets-src/kenney/interface-sounds/Audio/click_001.ogg" },
		"data": { "waves": "assets/waves.json" }
	}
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
| `sounds`, `data`, `files` | `[]` | Copied into the package at the same relative path; a folder in `files` copies every file under it |
| `styles` | `[]` | Game CSS appended after the engine's `engine/tern/pane.css` into the package's one `pane.css` |
| `helper` | `false` | Copy `helper/target/release/plunge-helper` to `bin/plunge-helper` when it is built. When it is not, the package ships without it, silently: the host half spawns no missing helper and audio messages are dropped there |
| `helperArgs` | `[]` | Extra arguments the host half passes to the helper (e.g. `["--fake-pads", "fixtures/pads.txt"]`, paths relative to the package); needs `helper` and `host` |
| `host` | `true` | Ship the host half (`host.luau`, top-level `host` key) |
| `assets` | none | Named atlases, maps, sounds and data for the [assets feature](assets.md) (below) |
| `starter` | none | The starter a user's game was made from (`plunge new`); a string the build ignores |

All paths are relative to the game folder and must stay inside it (except in `assets`). Unknown keys are
errors.

### `assets`

Each kind maps asset names (a letter or `_`, then letters, digits, `_` or `-`; at most 64) to source files.
Paths are relative to the game folder, or else (for a game inside the project) to the project root, so
`assets-src/…` works; they must exist and stay inside the project. A game outside the project resolves
them in its own folder only, and they must stay inside it.

| Kind | Entry | What the build does |
| --- | --- | --- |
| `atlases` | `"path.json"` or `{ "atlas": "path.json", "png": "sheet.png" }` | Checks the [atlas](atlas-format.md) (as `tools/atlas.py check`) against its sheet: `png`, else `<image>.png` beside the JSON, else the entry of `images` with that stem. Writes `gen/<name>.luau` |
| `maps` | `"map.tmx"` or `{ "tmx": "map.tmx", "solid": ["[TILESET:]IDS", …], "collide": ["layer", …], "image": { "old": "new" } }` | Converts with `tools/tmx2json.py` (`solid`, `collide`, `image` are its `--solid`, `--collide-layer`, `--image`) into `gen/<name>.json` and `gen/<name>.luau`; its warnings become build warnings |
| `sounds` | `"file.ogg"` or `{ "file": "file.ogg", other fields }` | `.ogg` or `.wav`. Copied to `sounds/<name>.<ext>` in the package, with the pack's license (the nearest `License.txt` in the file's folder or above, below the project root, or below the game folder for a game outside the project) as `sounds/LICENSE-<folder>.txt`. Other fields (strings, numbers, booleans) pass through to the manifest entry |
| `data` | `"file.json"` | `gen/<name>.luau` |

Every atlas sheet and every image a map draws (tileset sheets, image layers) joins `[ui.main] images` as
`images/<token>.png`, where the token is the name canvas items use (the atlas's `image`, the map's
tileset image stem after `image` renames). Each token is declared once: an asset sheet whose token is
already the stem of an `images` entry uses that entry, and one token for two different files is an error.

The build then writes `gen/assets.luau`, the manifest the game passes to `plunge.game` as
`config.assets` (or `config.manifest`):

```luau
return {
	atlases = { hero = function() return require("./hero") end },
	maps = { level1 = function() return require("./level1") end },
	sounds = { jump = { id = "jump", path = "sounds/jump.ogg" } },
	data = { waves = function() return require("./waves") end },
	images = { dungeon = { height = 186, path = "images/dungeon.png", width = 203 } },  -- every declared image
}
```

The requires sit inside functions, so the bundler keeps those modules out of startup and they load on first
`assets:get` (or `preload`). The names of atlases, maps and data share `gen/` and must differ, and none may
be `assets`.

## What a build does

1. **Data.** Every JSON file in `data` and every `*.json` under the game's `assets/` becomes
   `gen/<stem>.luau` in the game folder, a module returning the same table (keys sorted, so output is
   deterministic; `null` object fields are left out, `null` inside an array is an error). Game code
   requires it as `require("./gen/<stem>")`, which works the same under the `luau` CLI and in the bundle.
   JSON files the `assets` section names are converted under their asset names instead, along with its
   maps and the manifest `gen/assets.luau` (see above). Stale generated files are removed; unchanged ones
   are not rewritten. `gen/` is gitignored; `tools/test.py` regenerates it first (`--gen` does all of
   this, but copies nothing).
2. **Bundle.** Starting from the UI adapter `engine/tern/ui_main.luau`, the build follows every
   `require("./…")`/`require("../…")` string literal, resolved like the `luau` CLI: against the
   requiring file's folder, trying `x.luau` then `x/init.luau` (inside `x/init.luau`, `./` is relative to
   the folder holding `x`, and `@self/` to `x` itself). Two aliases name the engine, as the `.luaurc` that
   `plunge` writes into a user's game folder does: `require("@plunge")` is `engine/src/plunge.luau` and
   `require("@plunge-test")` is `engine/tests/testkit.luau`; any other `@` alias is an error. Each module is
   collected once and wrapped in a function keyed by its canonical path (repo-relative, no extension, e.g.
   `engine/src/plunge`; for a game outside the project, `game/` and its path in the game folder, e.g.
   `game/main`, `game/enemies`), and its requires are rewritten to those keys. A module of a game outside
   the project may require only modules in its own folder and the two aliases. The functions are packed
   into `plunge_b1.luau`, `plunge_b2.luau`, …
   (at most 64 KiB each, in dependency order, at most 30), comments, indentation and blank lines stripped
   (strings and long strings are never touched). The generated entry `ui.luau` is a small loader: it maps
   each key to its module's stem, loads that module with Tern's stem `require` on first use, runs each
   module body once, on its first require, and caches the result (nil included). Modules required at load
   time come first, so modules only required inside functions sit in later bundle modules.

   **Staged loading.** Compiling the whole engine at once overruns the UI's 50 ms init budget
   ("UI initialization exceeded 50ms"), so `ui.luau` does almost nothing when Tern loads it: it returns a
   pane program whose `mount` shows a loading element (`.pl-loading`, `data-loading="i/N"`) and starts a
   16 ms `ui.every` timer (`ui.after(0)` never fires headless). Each callback compiles one bundle module;
   the next one runs the entry (every module that runs at load time, the game included); the one after
   removes the loading element and calls the adapter's `mount` with the latest model (`update`s that came
   meanwhile are kept, events are ignored). So each callback has its own 50 ms budget, and the largest
   bundle module sets the risk (real-window CPU is 3–6× headless). The adapter marks its stage
   `data-loaded="1"` once mounted.
   Errors: a require that is not a single string literal, a non-relative path other than the aliases
   (Tern's stem lookup is never used from source), a missing or ambiguous module, a path leaving the
   project (or, for a game outside it, the game folder), and a cycle of requires that all run at load time
   (a cycle through a require inside a function is fine). Each names the file and line.
3. **Adapters.** The build points the require on the line marked `-- plunge:game` in
   `engine/tern/ui_main.luau` at the game's `entry`, so the adapter gets the Game from
   `require(<game entry>)`. With `host`, it writes `engine/tern/host_main.luau` as `host.luau`, replacing
   the line marked `-- plunge:blocks` (`local NAME: TYPE = …`) with the game's blocks as
   `{ { id = "…", kind = "…" }, … }`. Each adapter must keep exactly one such marked line. The line marked
   `-- plunge:helper` (at most one, same form) becomes the game's `helperArgs` as a list of strings.
   Every `require("./name")` in the host adapter names `engine/tern/name.luau`, which is copied beside
   `host.luau` as `name.luau` (Tern resolves a host half's requires against the requiring file; today
   `codec.luau`). Other require paths, a missing module and a name clashing with a generated file
   (`host`, `ui`, `plunge_b<N>`) are errors. The `luau` test step analyzes those modules beside its copy
   of the host adapter.
4. **Package.** `plugin.toml` (schema 1: identity, `host = "host.luau"`, `[ui.main]` with
   `entry = "ui.luau"`, `styles = ["pane.css"]`, `modules`, `images`, then `[[blocks]]`), the bundle,
   `pane.css`, images (the game's, then asset sheets under `images/`), copied files, asset sounds and their
   licenses under `sounds/`, the helper (when built), and the game's `tests/*.txt` scenarios into
   `tests/`. Two files bound for the same package path are an error.
   The package is rendered into a temporary folder beside the output folder, which is then updated in
   place: only files whose bytes (or executable bits) differ are written, files no longer produced are
   deleted (and folders left empty), and `plugin.toml` goes last. A rebuild with no change touches no file,
   so it does not make Tern reload the package; the report says `(no change)`. The output folder is used
   only if it is missing, empty or was written by the build (its `plugin.toml` starts with
   `# Generated by tools/build.py`).
5. **Report.** The output folder (and `(no change)`), modules and bytes per bundle module, UI source total,
   the loading line (`ui.luau` bytes at init, the largest bundle module, modules that run before mount),
   images, styles, asset counts and manifest size.

## Limits and how they are checked

Every check runs before anything is written; all failures are reported together.

| Limit | Check |
| --- | --- |
| ≤ 32 UI modules per entry | error (the bundler itself stops at 30) |
| ≤ 1,048,576 bytes of UI source (entry + modules, comments count) | error |
| Each bundle module compiles in one 50 ms timer callback (staged loading) | warning above 96 KiB for the largest bundle module (only one source module that big can make one) |
| ≤ 32 images, each ≤ 262,144 bytes, ≤ 1,048,576 in all, PNG content, unique stems (asset sheets included) | error |
| `plugin.toml` ≤ 64 KiB | error |
| Styles ≤ 256 KiB in all | error |
| No `url(` in bundle CSS (comments ignored) | error |
| Inline `style` attributes (refused by Tern at runtime) | not detectable at build time |

## Tests: `python3 tools/test.py`

Steps, each printed as PASS/FAIL/SKIP with its time, continuing past failures; a summary table at the
end; exit status 1 if any step failed.

| Step | What it runs |
| --- | --- |
| `gen` | data JSON and the `assets` section → `gen/` for every game (runs whenever `luau`, `unit`, `build` or `tern` does) |
| `luau` | `luau-analyze` over `engine/src`, `engine/tern`, `engine/tests`, every game's Luau except `gen/`, and the launcher. Host halves use Tern's `tern` global, and `luau-analyze` cannot read Tern's type file (`tern plugin types`, luau-lsp syntax), so they are analyzed as copies under `out/analyze/` below a `.luaurc` declaring `tern`: the host adapter beside the modules it requires, and the launcher as `tools/launcher_build.py` builds it (its halves require the generated `settings.luau`; the UI bundle's bare `require("art")` reads `require("./art")` in the copy) |
| `lint` | lexes every shipped Luau file (`engine/src`, `engine/tern` except `host_main.luau`, each game's sources outside `tests/` and `gen/`, the launcher's UI bundle: `launcher/plugin.toml`'s `[ui.main]` entry and modules) and fails, with file:line, on any bare use of a global the Tern UI bundle lacks: `setmetatable getmetatable rawget rawset rawequal xpcall print unpack newproxy vector _G _VERSION getfenv setfenv loadstring collectgarbage os debug coroutine`. Fields and methods (`table.unpack`, `t:print()`), table keys, strings and comments are fine; a local with one of those names is reported too |
| `unit` | every `engine/tests/*.test.luau` and `games/*/tests/*.test.luau` under `luau`, from the repo root, in parallel |
| `tools` | `python3 -m unittest discover` in `tools/tests` (the `plunge` CLI's tests included) and `tools/live` |
| `helper` | `cargo test` in `helper/` (SKIP without `helper/Cargo.toml`) |
| `build` | `tools/build.py` for every game with a `game.json` |
| `tern` | `tern plugin test dist/<game> --out out/tern/<game>` for every built game with scenarios, listing the shot PNGs |
| `starters` | in one sandbox (`tools/sandbox.py`, root `out/starters`, kept for the shots): `bin/plunge new t-<starter> --starter <starter>` then `bin/plunge test` for each `starters/*/`, listing the shots; the `lint` check over each starter's shipped Luau; `luau-analyze` over the made copies (they need the `.luaurc` that `plunge new` writes). Fails if the user's own `tern plugin list` changed. SKIP without starters |
| `launcher` | `tools/launcher_build.py --out out/launcher/pkg`, then `launcher/tests/run.py`: the headless scenarios in its own sandbox, shots cropped into `out/launcher/shots/`. SKIP without `launcher/plugin.toml`, `tools/launcher_build.py` or `launcher/tests/run.py` |

Flags:

- `--only STEP[,STEP]` (repeatable): `luau`, `lint`, `unit`, `tools`, `helper`, `build`, `tern`, `starters`,
  `launcher` (`tern` builds first).
- `--game NAME`: limit game-specific work (data, analysis, game unit tests, build, Tern) to one game;
  engine checks still run.
- `-k PATTERN`: run only the Luau unit test files whose path contains PATTERN (or matches it as a glob).
- `--quiet`: only step lines, failures and the summary.

A fresh copy of the repo, as a newcomer gets it, is checked by `python3 tools/fresh_clone.py` (not part of
`tools/test.py`): it clones HEAD (`--worktree`: copies the working tree's tracked and untracked files, so
it runs before a commit) and, in a sandbox, runs `plunge doctor`, `setup`, `new` with each starter, `test`
on each, `play --detach` on one (status ok, linked in the sandbox's Tern), an edit while it plays (rebuilt),
and `stop` (unlinked). Once with cargo hidden (no helper; the games still build and test green) and once
with it (setup builds the copy's helper); `--cargo` / `--no-cargo` picks one. It prints a step table and
writes `out/fresh-clone/report.json`.
