# Assets

The assets feature (`engine/src/assets.luau`, hook order 10) gives a game its atlases, maps, sounds, data
and images by name. Each one loads on first use and is cached for the life of the game, and loading can be
spread over steps with `preload`. A loading scene comes ready-made. The build (`game.json`'s `assets`
section, see [building](building.md)) converts the source files and generates the manifest
`games/<name>/gen/assets.luau`.

## The service

`game.assets` (also `scene.assets` in every scene):

```luau
assets:get(kind, name) -> table           -- kind: "atlas" | "map" | "sound" | "data" | "image"
assets:add(kind, name, tableOrLoader)     -- a table, or a function returning one (runs on first get)
assets:has(kind, name) -> boolean         -- known (in the manifest or added); need not be loaded
assets:loaded(kind, name) -> boolean      -- loaded yet (loader ran; a sound's `load` line sent); false if unknown
assets:names(kind) -> { string }          -- known names, sorted
assets:preload(list?, { perStep = n }?)   -- queue loading, n per step (default 1)
assets:progress() -> (loaded, total)      -- of the current preload batch
assets:ready() -> boolean                 -- everything preloaded is loaded (true when nothing was)
game:loadingScene({ next = "menu", … }) -> SceneDef
```

- **`get`** loads the asset if needed: a table is used as it is; a loader function is called once and its
  result (which must be a table) is cached. Another game made from the same manifest loads its own copy.
  An unknown name errors with the names it knows:
  `assets:get("map", "levl1"): no map named "levl1" (known: level1, level2)`.
- **`add`** with a name that exists replaces it; the next `get` loads the new one.
- **Sounds.** `get("sound", name)` returns `{ id, path, … }` (`id` defaults to the name; extra fields from
  `game.json` pass through). Loading a sound, by `get` or `preload`, sends one message
  `{ kind = "audio", line = "load <id> <path>" }` for the helper to decode it; it is sent once per game.
  `path` is relative to the plugin folder (the host half resolves it).
- **Images.** `get("image", token)` returns `{ path, width, height }` for every image the package
  declares (canvas `image` items name them by token, the PNG's file stem).
- **Atlases** follow [atlas-format](atlas-format.md) and **maps** [tilemap-format](tilemap-format.md).

### Preloading

In a build every loader is `function() return require("./hero") end`, and the bundler places modules that
are only required inside functions in bundle modules that load when first needed. Loading a big map or
atlas therefore costs a module load, which counts against the 50 ms hook budget. `preload` queues assets
and the feature's `prestep` hook loads `perStep` of them per step (assets already loaded are skipped
without using up the budget), so a long list spreads across frames.

`list` has the shape of the config's name lists: `{ atlases = { "hero" }, maps = { "level2" }, sounds = …,
data = … }`. Without a list, `preload` queues the names `config.assets` listed, or, when the config gave a
manifest rather than names, every atlas, map, sound and data entry (images need no loading). A
`preload` call after the previous batch is ready starts a new batch, so `progress` counts just that one.
Unknown names error when `preload` is called.

### Loading scene

```luau
game:loadingScene({ next = "menu" })   -- or require("…/engine/src/assets").loadingScene(game, opts)
```

Defines a scene (`opts.name`, default `"loading"`) that calls `assets:preload(opts.list, { perStep =
opts.perStep })` on enter, shows `Loading n/total` (a HUD text node keyed `loading`, `at = "center"`,
class `pl-loadtext`), and calls `game:go(opts.next, opts.params)` once `ready()`. It returns the scene
definition, so a game can replace `hud` with its own. Define it first (or set `config.start`) so the game
starts there. With 3 assets and `perStep = 1`: step 1 enters and loads one, steps 2 and 3 load the rest
and step 3 asks for the switch, step 4 runs `next`.

## Config

`plunge.game(config)` reads two keys:

| Key | Meaning |
| --- | --- |
| `assets` | The generated manifest (`require("./gen/assets")`), or name lists `{ atlases = { "hero" }, maps = { "level1" }, sounds = { "jump" } }` |
| `manifest` | A manifest to look names up in when `assets` gives name lists |

A manifest is `{ atlases = { [name] = tableOrLoader }, maps = …, sounds = …, data = …, images = … }`.
Names listed in `assets` must be in `manifest` or added with `add` before they are loaded or preloaded;
they are the default preload set. Unknown keys error at `plunge.game`.

```luau
local plunge = require("../../engine/src/plunge")
local manifest = require("./gen/assets")

local game = plunge.game({
	size = { 320, 180 },
	assets = { atlases = { "hero" }, maps = { "level1" }, sounds = { "jump" } },
	manifest = manifest,
})
game:loadingScene({ next = "level" })

local level = game:scene("level")
function level.enter(self: plunge.Scene)
	self.map = self.assets:get("map", "level1")
	self.jump = self.assets:get("sound", "jump") -- already loaded: no second "load" line
end
```

## Snapshot

`snapshot.features.assets = { loaded, total, ready, cached = { "atlas:hero", "map:level1", … } }`:
the current batch's progress and every loaded asset as `kind:name`, sorted by kind, then name.

## Testing without Tern

Add assets inline; no build is needed:

```luau
local t = require("./testkit")
require("../src/assets")
local plunge = require("../src/plunge")

local game = plunge.game()
game.assets:add("map", "room", { width = 4, height = 3, tileWidth = 16, tileHeight = 16, layers = {} })
game.assets:add("sound", "jump", { path = "sounds/jump.ogg" })
game.assets:get("sound", "jump")
t.eq(game:drain(), { { kind = "audio", line = "load jump sounds/jump.ogg" } })
```

Game tests can also load the generated manifest (`require("../gen/assets")`, after
`python3 tools/build.py --gen <game>`; `tools/test.py` runs that step first). The feature's own tests are
`engine/tests/assets.test.luau`; the build's are `tools/tests/test_assets_build.py`.
