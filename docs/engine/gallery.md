# Gallery (`games/gallery`)

A showcase game with one page per engine feature. Each page shows its feature at 320×180, mirrors the
values that prove it works into HUD `data-text` nodes, and has a headless Tern scenario that drives it and
takes a screenshot (`games/gallery/tests/<nn>-<feature>.txt`) plus a headless Luau test
(`games/gallery/tests/gallery.test.luau`). Block: **New Plunge Gallery**.

## Playing it

The menu lists the pages. A page opens by its key, which follows the feature's number in the brief
(`1`–`9`, then `a` = 10 … `p` = 25, so keys never move when pages are added), or with ↑/↓ and Enter.
Escape returns to the menu from any page, also while the game is paused. Every page has its caption
top-left (`#4 Camera`), its keys bottom-left and `Esc menu` bottom-right.

| Key | Page (feature) | What it shows | Keys |
| --- | --- | --- | --- |
| `1` | Game loop (1) | a step counter, a box moving 1 px per step, a square turning per step | P pause/resume, N one step while paused |
| `2` | Scene tree (2) | a turning, breathing hub with four attached moons (one carries a pebble) | D detach a moon, Space attach all |
| `3` | Sprites (3) | animated hero, flipped copy, red tint copy, walker and bat (2x), coins, flag, mimic | Space next animation |
| `4` | Camera (4) | a knight on the Tiny Dungeon sample map, camera following with lerp inside the map | arrows walk, Z zoom 1/2 |
| `5` | Input (5) | pressed/held/released counts per action, key caps, pointer square and dots | arrows, Space, X, click |
| `6` | Collision (6) | bouncing boxes and circles turning red on overlap, a probe stopped by walls, a coin | arrows move the probe |
| `7` | Assets (7) | the loading scene with a progress bar, then what loaded | — |
| `8` | Scenes (8) | title → level (pause overlay pushed on top) → game over, with enter/exit counts | Enter, P, Space |
| `9` | Tilemaps (9) | the sample map's layers, solid cells and tile ids | O objects, C carts, S solid overlay, arrows pan |
| `c` | Tweens and timers (12) | six eased tweens side by side, a repeating timer, a one-shot, a sequence | Space restart |

## Files

```
games/gallery/
  game.json            plugin config; the "assets" section (atlases, the sample map)
  main.luau            the block's game: require("./gallery").new()
  gallery.luau         gallery.new({ start = "<scene>"? }) and the PAGES list
  gallery.css          menu, caption and label classes
  atlases/*.json       plunge-atlas files over the Kenney sheets (chars, tiles, dungeon)
  assets/chars_red.png the red tint copy of the characters sheet (made by tools/atlas.py tint, below)
  licenses/            the Kenney packs' licences, shipped with the plugin
  scenes/g_kit.luau    the Page type, shared actions, colours, captions, the paused-key hook
  scenes/g_menu.luau   the menu
  scenes/g_<page>.luau one module per page
  tests/<nn>-<page>.txt  Tern scenarios (nn = the feature's number)
  tests/gallery.test.luau  headless tests of every page
```

Assets (`game.json`): atlases `chars` (Pixel Platformer characters, 24 px: `idle`, `run`, `jump`, `walk`,
`fly`; tint `red`), `tiles` (Pixel Platformer tiles, 18 px: `coin`, `flag`, ground frames) and `dungeon`
(Tiny Dungeon, 16 px, the spaced sheet the sample map uses: `knight`, `wizard`, `mimic`, …), and the map
`sample` (`assets-src/kenney/tiny-dungeon/Tiled/sampleMap.tmx`, tiles `1-36,40-41,44-48,55-132` solid,
collision from the `Dungeon` layer, its sheet renamed to the token `dungeon` so the map and the atlas share
one image). The tint copy is generated once and committed:

```sh
python3 tools/atlas.py tint assets-src/kenney/pixel-platformer/Tilemap/tilemap-characters_packed.png \
	--color '#ff4040' -o games/gallery/assets/chars_red.png
```

## Adding a page

1. **The module.** Write `games/gallery/scenes/g_<name>.luau` returning a `kit.Page`. Scene names are
   unique across the gallery; start them with `g_`. A minimal page:

   ```luau
   --!strict
   -- Feature 13, particles: …
   local plunge = require("../../../engine/src/plunge")
   local kit = require("./g_kit")

   local page: kit.Page = {
   	feature = 13,                 -- its number in the brief; also its menu key (13 -> "d")
   	title = "Particles",
   	scene = "g_particles",        -- what the menu opens
   	-- scenes = { "g_a", "g_b" }, -- when the page has several scenes that get the caption
   	hint = "Space burst",         -- the page's keys, bottom-left
   	define = function(game: plunge.Game)
   		local s = game:scene("g_particles")
   		function s.enter(self: plunge.Scene) … end
   		function s.step(self: plunge.Scene, dt: number) … end
   		function s.hud(self: plunge.Scene, hud: plunge.Hud)
   			hud:text("g-pt-alive", `alive={self.alive}`, kit.TOP_RIGHT) -- a value the scenario asserts
   		end
   	end,
   }

   return page
   ```

   - Use the shared actions in `kit.ACTIONS` (add one there if a page needs a new key; menu keys are read
     raw, so actions may reuse letters). Use the layers `bg`, `world`, `fg` (camera) and `ui` (screen).
   - Mirror every value that proves the feature into a HUD text node with a unique key; the Tern adapter
     copies the text into `data-text`, the only thing scenarios can read. Prefer values that do not depend
     on the exact number of steps the scenario's real-time waits produce (an end state, a count of
     discrete events, a position against a wall) and keep exact step-by-step values for the Luau test.
   - Keys that must work while the game is paused go in an `onPausedKey(self, key) -> boolean` field of
     the scene (see `g_loop.luau`); a paused game runs no steps, so actions see nothing.
   - Assets: declare new atlases, maps or sounds in `game.json`'s `assets` section and use them by name.
2. **List it** in `PAGES` in `games/gallery/gallery.luau` (order does not matter; the menu sorts by
   feature number). `kit.decorate` adds the caption, hint and `Esc menu` to every scene the page names.
3. **The scenario** `games/gallery/tests/<nn>-<name>.txt` (nn = the feature number, two digits): open the
   block, press the page's key, drive it, assert, shoot:

   ```
   # Particles (feature 13): Space bursts 40 particles; they are all gone after 2 s.
   size 1600 1000
   palette "New Plunge Gallery"
   key Enter
   expect-node "[data-text='PLUNGE GALLERY']"
   key d
   expect-node "[data-text='#13 Particles']"
   key Space
   wait 2500
   expect-node "[data-text='alive=0']"
   shot particles
   ```

   `size 1600 1000` puts the game box at scale 2. Leave `wait` between presses of the same key: two
   presses that land before one step count as one.
4. **The Luau test**: add a `t.test` to `games/gallery/tests/gallery.test.luau` that starts a fresh game
   on the page (`open("g_particles")`, i.e. `plunge.headless(gallery.new({ start = … }))`), drives it with
   `run:press`/`tap`/`steps` and asserts the same HUD values (`hud(run, key)`) and exact state.
5. **The table** above in this page.

Run `python3 tools/test.py --game gallery` (unit tests, build and `tern plugin test` of every scenario;
shots land in `out/tern/gallery/`).
