# HUD and menus (feature 11)

The HUD is built from Tern's native UI elements, not canvas: small dark pills in the corners, a panel in
the middle for menus and dialogs. A scene describes it each frame with the HUD builder; the Tern adapter
turns the nodes into elements, diffs them by key and reports clicks and slider changes back as input.

| Module | Holds |
| --- | --- |
| `engine/src/hud.luau` | the builder (`scene:hud(hud)`): node kinds, icon resolution |
| `engine/src/menu.luau` | feature `menu` (order 80): `scene:menu`, `scene:hudClicked`, `scene:hudChanged` |
| `engine/tern/ui_main.luau` | rendering the nodes, HUD input events |
| `engine/tern/pane.css` | the HUD look (section "HUD") |

## The builder

```luau
function level.hud(self: plunge.Scene, hud: plunge.Hud)
	hud:bar("hp", self.hp, 3, { at = "top-left",
		icons = { full = "ui/heart", half = "ui/heart-half", empty = "ui/heart-empty" } })
	hud:group("purse", { at = "top-right" }, function(g)
		g:icon("coin", "ui/coin")
		g:text("coins", `×{self.coins}`)
	end)
	if self.paused then
		hud:panel("pause", { title = "Paused" }, function(p)
			p:button("resume", "Resume")
			p:toggle("crt", "CRT", self.crt)
			p:slider("vol", "Volume", self.volume)
		end)
	end
end
```

Every method takes a **key** (unique in the frame; the element is `hud/<key>`) and returns the node, a
plain table. Options shared by all kinds:

| Option | Effect |
| --- | --- |
| `at` | corner of a top-level node: `top-left` (default), `top`, `top-right`, `left`, `center`, `right`, `bottom-left`, `bottom`, `bottom-right`. Ignored inside a container. |
| `x`, `y` | offset in virtual px |
| `class` | extra CSS classes for the game's own styles |
| `selected` | class `pl-sel` (the highlighted menu item) |
| `disabled` | class `pl-dis`; its clicks are dropped |
| `sel` | mirrored into `data-sel` (`true` → `"1"`) |
| `click = true` | makes any node clickable (buttons and toggles are) |

| Method | Node |
| --- | --- |
| `hud:text(key, text, opts)` | a line of text in a pill (no pill of its own inside a container) |
| `hud:icon(key, "atlas/frame", opts)` | one atlas frame (a name, a grid index, or an animation's first frame) in a tiny canvas the frame's size in virtual px, scaled with the game; fields `frame`, `w`, `h`, `items` |
| `hud:group(key, opts, body)` | a row in one small dark pill; `bare = true` drops the pill |
| `hud:panel(key, opts, body)` | a centered column box (`at` defaults to `center`); `title` adds a first text child `<key>/title` with class `pl-title` |
| `hud:bar(key, value, max, opts)` | a meter (`w` = length in virtual px, default 40), or with `icons = { full, half?, empty? }` a pill of icons keyed `<key>/1` …, one per `per` (default 1) units of `max`; a partial unit shows `half`, else `full` from half a unit up; without `empty` empty units are left out |
| `hud:button(key, text, opts)` | a clickable label |
| `hud:toggle(key, text, on, opts)` | a label with an ON/OFF tag; field `on` |
| `hud:slider(key, text, value, opts)` | a label and Tern's native slider over 0..1 in `steps` positions (default 20); fields `value`, `steps` |
| `hud:node(kind, key, fields)` | any other kind: an element with classes `pl-node pl-<kind>` |

`body` is a function that receives the builder (nodes it adds go into the container) or a list of nodes
already built this frame (they move into the container, in list order). Containers nest. Node tables
are reused across frames; they stay valid until the next `frame()`.

Icons read atlases from `game.assets` (the [assets](assets.md) service, through the `menu` feature);
the atlas image must be one of the UI entry's declared images like any canvas image
([atlas format](atlas-format.md)).

## HUD input

A click on a button (or any node with `click = true`) and a change of a toggle or slider arrive as input
events, applied at the next step like keys (and recorded with them):

```luau
{ type = "hud", key = "resume", action = "click" }
{ type = "hud", key = "crt", action = "change", value = false }   -- a toggle: the other state
{ type = "hud", key = "vol", action = "change", value = 0.25 }    -- a slider: 0..1
```

```luau
if self:hudClicked("resume") then self.game:pop() end
local v = self:hudChanged("vol")      -- nil when it did not change this step
if v ~= nil then self.volume = v end
```

The game decides: a toggle shows its new state only when the next frame says so. The HUD layer lets the
pointer through to the game except over clickable nodes, panels and sliders; a click on a HUD node also
reaches the game as `pointerdown`/`pointerup`, so do not bind pointer buttons to menu actions. Headless,
send the same events with `run:input{ type = "hud", … }`.

## Menus

```luau
function title.enter(self)
	self.main = self:menu("main", {
		title = "Plunge",
		items = {
			{ id = "start", text = "Start" },
			{ id = "cont", text = "Continue", disabled = true },
			{ id = "crt", text = "CRT", toggle = true, value = true },
			{ id = "vol", text = "Volume", slider = true, value = 0.6 },
		},
	})
end

function title.step(self)
	for _, id in self.main:chosen() do
		if id == "start" then self.game:go("level") end
	end
	if table.find(self.main:changed(), "crt") then self.crt = self.main:value("crt") end
end
```

`scene:menu(key, opts)` makes the scene's menu `key` (usually in `enter`); later calls with the same key
return it unchanged. While visible, the feature steps it before the scene's `step` (top scene only) and
draws it after the scene's `hud` (every scene on the stack) as a panel keyed `key` with one node per item
keyed `<key>/<id>`: a button, toggle or slider.

| Option | Default | Meaning |
| --- | --- | --- |
| `items` | `{}` | `{ id, text = id, toggle?, slider?, value?, disabled?, hidden?, class?, step? }` |
| `up`, `down` | `"up"`, `"down"` | actions that move the selection (repeat while held) |
| `left`, `right` | `"left"`, `"right"` | flip a toggle; move a slider by `step` (repeat while held) |
| `select` | `"confirm"` | chooses a plain item, flips a toggle |
| `back` | `"back"` | reported by `menu:back()` |
| `title`, `at`, `x`, `y`, `class` | nil, `"center"`, nil, nil, nil | the panel's (`x`/`y`: offset in virtual px; also fields on the menu) |
| `wrap` | `true` | the selection wraps around the ends |
| `delay`, `rate` | `0.4`, `0.1` | seconds held before repeating, then between repeats |
| `step` | `0.1` | slider change per left/right |
| `visible` | `true` | |

An action option left out is used only when the game defines an action of that name; `false` turns it
off; a name that is not an action is an error. Selection skips `disabled` and `hidden` items. A click on
an item selects it and acts like `select`; a slider or toggle change from the HUD sets its value.
Repeats count fixed steps (`dt`), so they replay exactly.

| Menu method | Returns / does |
| --- | --- |
| `chosen()` | ids of plain items chosen this step |
| `changed()` | ids of toggles and sliders the player changed this step |
| `back()` | the back action was pressed this step |
| `selected()` | the selected id |
| `select(id)`, `value(id)`, `set(id, v)` | move the selection; read or set a value (`set` is not a player change) |
| `item(id)` | the item table: set `disabled`, `hidden`, `text` on it directly |
| `setItems(list)` | new items, keeping the selection on the same id |
| `show()`, `hide()` | also the `visible` field |

The lists from `chosen()` and `changed()` are valid until the next step. All menu state is plain data:
`run:snapshot().features.menu[sceneName][key] = { selected, index, visible, values = { [id] = v }, … }`
(`values` for toggles and sliders; the other fields — items, options, actions, creation order and the
held-key repeat timers — are there for `game:restore`), and a menu kept in a scene field shows in
`snapshot.state` too. `game:restore(snap)` rebuilds every menu of every scene on the stack (matched by
scene name) and puts the live menu back into the scene fields that held it, so stepping on continues
exactly; `enter` does not run, so no menu is made twice.

## Rendering (Tern adapter)

- Top-level nodes go into the position containers `pl-hud-<at>`, children into their container's
  element. Elements are created, updated and removed by key (children before their parent), and
  re-inserted in frame order when the order changes. A change of kind, of parent or between a meter and
  a bar of icons re-creates the element.
- Classes: text `pl-pill`; other kinds `pl-node pl-<kind>`, plus `pl-box` (has children), `pl-click`,
  `pl-sel`, `pl-dis`, `pl-on` (toggle on), `pl-bare`, `pl-off` (has `x`/`y`) and the node's `class`.
  Inner elements: a meter's fill `hud/<key>/~f` (`pl-fill`, `--f` = fraction), a slider's label
  `hud/<key>/~l` (`pl-label`) and track `hud/<key>/~t` (`pl-track`, the native slider).
- Lengths are virtual px times the game scale: `--w`/`--h` (icon size, meter length) and `--hx`/`--hy`
  are unitless and used as `calc(var(--w) * 1px * var(--s))`. An icon draws
  `{ {"transform", {s,0,0,s,0,0}, items} }` and redraws when its items or the scale change.
- Clicks are bound on clickable nodes. A slider track (`ui.slider`) reports `step` and `change` by itself
  (`change` is not a bindable event; binding it faults the bundle); the adapter uses `change`, the step a
  press, drag or key ended on. A slider change keeps its step without restating it (restating the old
  step would move it back) and focuses the stage again, so the keys return to the game after a drag.
  Each HUD event also flushes the outbox, like any event.
- After a key, click, pointer press or wheel event the adapter draws again even without a step, so input
  the game answers at once (a debug key that pauses, a toggle) shows immediately.
- There is no text input: a focused text field would lose its caret to the outbox relay.

### Scenario hooks

| Attribute | On | Value |
| --- | --- | --- |
| `data-text` | text, button, toggle, slider, any node with text | the text |
| `data-sel` | a node with `sel` (a menu panel: the selected item id) | the id |
| `data-on` | toggles | `"1"` / `"0"` |
| `data-value` | sliders (two decimals, `"0.60"`), bars (the value) | |

```
expect-node "[data-sel='start']"
expect-node ".pl-sel[data-text='Start']"
expect-node "[data-text='CRT'][data-on='1']"
```

Clicks in scenarios: `click` with a selector, e.g. `.pl-button[data-text='Start']` (`tern help dev`).

## Styling

The engine sheet draws the approved look: pills `rgb(10 8 16 / 55%)` with a 3 px radius, 8 px bold mono
text (10 px next to icons), a dark panel with a yellow title, the selected item filled yellow. Games
restyle through `class` and their own sheet (appended after the engine's): for example
`.pl-panel.shop { min-width: calc(140px * var(--s)); }`. No inline `style` and no `url()`.

## Testing

`engine/tests/hud.test.luau` (builder), `engine/tests/menu.test.luau` (menus, HUD events, snapshot),
`engine/tests/tern_hud.test.luau` (the adapter's rendering and events with a fake `ui`).
