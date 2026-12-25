---
name: Plunge
description: Small pixel-art games in a Tern pane; HUD and menus as small dark pills over a 320×180 canvas.
colors:
  pane-void: "#0b0b10"
  hud-ink: "rgb(10 8 16 / 55%)"
  hud-ink-logo: "rgb(10 8 16 / 72%)"
  hud-ink-hint: "rgb(10 8 16 / 78%)"
  hud-ink-panel: "rgb(10 8 16 / 82%)"
  panel-edge: "rgb(255 255 255 / 14%)"
  row-hover: "rgb(255 255 255 / 10%)"
  badge-off: "rgb(255 255 255 / 12%)"
  badge-hover: "rgb(255 255 255 / 22%)"
  hud-ink-press: "rgb(10 8 16 / 92%)"
  text-white: "#ffffff"
  menu-lavender: "#d8d4e8"
  coin-gold: "#f4d35e"
  selected-ink: "#1b1424"
  emboss-brown: "#5a3a14"
  heart-red: "#e4533d"
  toggle-green: "#3fa34d"
  replay-red: "#b3362b"
  replay-red-glass: "rgb(196 52 52 / 85%)"
  hint-lilac: "#d8c8e8"
  hint-pale: "#e8e4f0"
  dim-lilac: "#b8b0c8"
  loading-gray: "#8a8698"
  debug-mint: "#b8f5c0"
  debug-ink: "rgb(0 0 0 / 60%)"
  dungeon-void: "#472d3c"
  dungeon-title-clear: "#0b0810"
  platformer-sky: "#dff6f5"
typography:
  display:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "16px"
    fontWeight: 700
    lineHeight: 1.4
    letterSpacing: "1px"
  headline:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "14px"
    fontWeight: 700
    lineHeight: 1.4
    letterSpacing: "1px"
  title:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "10px"
    fontWeight: 700
    lineHeight: 1.4
  numeral:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "10px"
    fontWeight: 700
    lineHeight: 1
  body:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "8px"
    fontWeight: 700
    lineHeight: 1.4
  body-quiet:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "8px"
    fontWeight: 400
    lineHeight: 1.4
  label:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "6px"
    fontWeight: 700
    lineHeight: 1.4
  micro:
    fontFamily: "\"SF Mono\", Menlo, monospace"
    fontSize: "5px"
    fontWeight: 400
    lineHeight: 1.2
  loading:
    fontFamily: "Menlo, monospace"
    fontSize: "12px"
    fontWeight: 400
rounded:
  hair: "1px"
  row: "2px"
  pill: "3px"
  panel: "4px"
spacing:
  "1": "1px"
  "2": "2px"
  "3": "3px"
  "4": "4px"
  "5": "5px"
  "6": "6px"
components:
  hud-pill:
    backgroundColor: "{colors.hud-ink}"
    textColor: "{colors.text-white}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
    padding: "0 3px"
  hud-group:
    backgroundColor: "{colors.hud-ink}"
    rounded: "{rounded.pill}"
    padding: "0 2px"
  hud-counter:
    textColor: "{colors.text-white}"
    typography: "{typography.numeral}"
    padding: "0 2px 0 1px"
  hud-icon:
    size: "16px"
  meter:
    backgroundColor: "{colors.hud-ink}"
    rounded: "{rounded.row}"
    padding: "1px"
    height: "4px"
    width: "40px"
  meter-fill:
    backgroundColor: "{colors.heart-red}"
    rounded: "{rounded.hair}"
  menu-panel:
    backgroundColor: "{colors.hud-ink-panel}"
    rounded: "{rounded.panel}"
    padding: "5px 6px"
    width: "96px"
  panel-title:
    textColor: "{colors.coin-gold}"
    typography: "{typography.title}"
  menu-row:
    textColor: "{colors.menu-lavender}"
    typography: "{typography.body}"
    rounded: "{rounded.row}"
    padding: "0 4px"
  menu-row-hover:
    backgroundColor: "{colors.row-hover}"
    textColor: "{colors.menu-lavender}"
  menu-row-selected:
    backgroundColor: "{colors.coin-gold}"
    textColor: "{colors.selected-ink}"
  toggle-badge:
    backgroundColor: "{colors.badge-off}"
    typography: "{typography.label}"
    rounded: "{rounded.hair}"
    padding: "0 2px"
  toggle-badge-on:
    backgroundColor: "{colors.toggle-green}"
    textColor: "{colors.text-white}"
  slider-track:
    width: "56px"
  hint-pill:
    backgroundColor: "{colors.hud-ink-hint}"
    textColor: "{colors.coin-gold}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
  title-logo:
    backgroundColor: "{colors.hud-ink-logo}"
    textColor: "{colors.coin-gold}"
    typography: "{typography.display}"
    rounded: "{rounded.pill}"
    padding: "2px 7px"
  replay-banner:
    backgroundColor: "{colors.replay-red}"
    textColor: "{colors.text-white}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
  debug-pill:
    backgroundColor: "{colors.debug-ink}"
    textColor: "{colors.debug-mint}"
    typography: "{typography.micro}"
    rounded: "{rounded.row}"
    padding: "1px 2px"
  error-pill:
    backgroundColor: "{colors.replay-red}"
    textColor: "{colors.text-white}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
    padding: "0 3px"
    height: "11px"
  key-pill:
    backgroundColor: "{colors.hud-ink-hint}"
    textColor: "{colors.hint-pale}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
    padding: "0 3px"
    height: "11px"
  key-pill-hover:
    backgroundColor: "{colors.hud-ink-press}"
    textColor: "{colors.text-white}"
  folder-line:
    backgroundColor: "{colors.hud-ink}"
    textColor: "{colors.dim-lilac}"
    typography: "{typography.body}"
    rounded: "{rounded.pill}"
    padding: "0 3px"
    height: "11px"
  folder-line-hover:
    backgroundColor: "{colors.row-hover}"
  count-pill:
    backgroundColor: "{colors.badge-off}"
    textColor: "{colors.menu-lavender}"
    typography: "{typography.label}"
    rounded: "{rounded.hair}"
    padding: "0 2px 0 1px"
    height: "7px"
  count-pill-hover:
    backgroundColor: "{colors.badge-hover}"
---

# Design System: Plunge

<!-- Provenance. Measured from CSS: engine/tern/pane.css, games/dungeon/dungeon.css, games/platformer/platformer.css,
games/gallery/gallery.css, longshot/approved/mock/pkg/pane.css. Read from code: scene clear colors
(games/dungeon/dg_game.luau, games/dungeon/scenes/dg_title.luau, games/platformer/scenes/pf_common.luau), the CRT
preset (engine/src/post.luau), HUD node kinds and placement (engine/src/hud.luau, engine/src/menu.luau,
engine/tern/ui_main.luau, games/*/scenes). Read from screenshots only: the native slider's look and its value text,
CRT curvature/scanline appearance, how pills sit on the art (longshot/approved/mock/shots/*.png, out/review/*.png).
The North Star name and prose voice were derived from that evidence, not confirmed by the user. -->

Every length below is in **virtual pixels**: the game box is 320×180 virtual px, and every CSS length is written
`calc(Npx * var(--s, 1))`, where `--s` is the whole-number pane scale. A token of `3px` means 3 virtual px (12 CSS px
at scale 4). The only unscaled values are the loading screen and the native slider's value text.

## Overview

**Creative North Star: "The Cabinet in the Pane"**

A whole-number-scaled pixel screen, letterboxed in near-black, with Kenney's "Tiny Dungeon" and "Pixel Platformer"
art filling it edge to edge. The art is the color; the interface stays out of its way. HUD and menus are Tern's
native UI elements laid over the canvas, not canvas drawing: small, see-through dark pills tucked into the corners,
and a centered dark panel when the game needs a choice. Text is bold system monospace, white with a one-pixel black
drop, so it reads over any tile.

The CRT filter is on by default in both shipped games and sits over everything, HUD included, so pills and panels
are curved and scanlined with the art. One warm gold carries every "this matters" signal: titles, the selected menu
row, the coin, the hint. Everything else is ink, white and lavender.

**Key Characteristics:**
- 320×180 virtual px at whole-number scale, letterboxed in pane void; pixels stay crisp (`image-rendering: pixelated`).
- HUD in nine anchors (corners, edges, center), padded 3×4 from the game edge; most content in the top corners.
- Small dark pills at 55% ink; one centered panel at 82% ink with a faint white edge.
- Gold selection fill as the single focus and cursor signal.
- CRT filter on by default over the whole game box.

## Colors

Dark translucent ink and white text over saturated pixel art, with one gold accent; the art's own palettes supply
the rest.

### Primary
- **Coin Gold** (#f4d35e): the accent. Panel titles, the selected menu row's fill, game logos, banners, hint text.
  It matches the Kenney coin.

### Neutral
- **Pane Void** (#0b0b10): letterbox around the game box and the loading screen.
- **HUD Ink** (rgb(10 8 16 / 55%)): every pill, group and meter track. Deeper steps of the same ink: logo pill
  (72%), hint pill (78%), menu panel (82%).
- **Panel Edge** (rgb(255 255 255 / 14%)): the panel's 1px border. **Row Hover** (10% white) and **Badge Off** (12%
  white) are the other white veils.
- **Text White** (#ffffff): pill text and counters. **Menu Lavender** (#d8d4e8): unselected menu rows.
- **Selected Ink** (#1b1424): text on the gold selection.
- **Quiet text**: Hint Lilac (#d8c8e8) for subtitles, Hint Pale (#e8e4f0) for platformer key hints, Dim Lilac
  (#b8b0c8) for the least important lines, Loading Gray (#8a8698) for the loading line.
- **Badge Hover** (rgb(255 255 255 / 22%)) and **Hud Ink Press** (rgb(10 8 16 / 92%)): the launcher's hovers, on its
  count pills and key pills.

### Signal
- **Heart Red** (#e4533d): meter fill.
- **Toggle Green** (#3fa34d): the toggle's ON badge.
- **Replay Red** (#b3362b, dungeon) and **Replay Red Glass** (rgb(196 52 52 / 85%), platformer): the REPLAY banner.
- **Emboss Brown** (#5a3a14): the 1px text drop under the platformer's gold title.
- **Debug Mint** on **Debug Ink** (#b8f5c0 on rgb(0 0 0 / 60%)): the debug counters pill only.

### Scene clears (from code)
- **Dungeon Void** (#472d3c): dungeon level background, matching Tiny Dungeon's dark tiles (also in the mock).
- **Dungeon Title Clear** (#0b0810): dungeon title and loading.
- **Platformer Sky** (#dff6f5): tile 0 of Pixel Platformer's backgrounds sheet, used for every platformer scene.

**The One Gold Rule.** Gold means "selected" or "title". New surfaces don't add a second accent hue for the same
job. The gallery's amber (#e8b04a with #1a1424 text) is an existing local variant, not a system color.

**The Art Owns Color Rule.** Interface surfaces are ink, white veils and text only; saturated color comes from the
sprites, the gold, and the three signal colors.

## Typography

**Font:** `"SF Mono", Menlo, monospace` throughout (system monospace; Tern bundles can't load web fonts). Bold by
default, so thin strokes don't vanish at small scale or under the CRT mask.

### Hierarchy
- **Display** (700, 16px, 1.4, +1px tracking): dungeon logo, in a 72% ink pill.
- **Headline** (700, 14px, 1.4, +1px tracking): platformer logo, gold with a 1px Emboss Brown drop.
- **Title** (700, 10px, 1.4): panel titles, gold, centered.
- **Numeral** (700, 10px, line-height 1): counters beside icons in a group ("×07").
- **Body** (700, 8px, 1.4): pill text, menu rows, banners. Everything defaults to this.
- **Body Quiet** (400, 8px, 1.4): subtitles, key hints, dim lines.
- **Label** (700, 6px): the toggle's ON/OFF badge.
- **Micro** (400, 5px, 1.2): debug counters.
- **Loading** (400, 12px CSS, unscaled Menlo): the staged-loading line before the engine mounts.

Ramp: 5 / 6 / 8 / 10 / 14 / 16 virtual px. UPPERCASE is for titles and banners (PAUSED, SETTINGS, REPLAY, logos);
menu rows and hints are sentence case.

**The Pixel Drop Rule.** Light text over the canvas carries a 1px solid drop (`0 1px 0 #000`) so it reads on any
tile. Text on a solid gold or red fill drops it (`text-shadow: none`).

## Layout

- **Game box**: `--vw × --vh` (320×180) virtual px at whole-number scale `--s`, placed by the adapter at `--ox, --oy`
  and centered in the pane; the rest is Pane Void. Canvases and HUD icons use `image-rendering: pixelated`.
- **HUD anchors**: nine positions (top-left, top, top-right, left, center, right, bottom-left, bottom, bottom-right).
  Each anchor is a flex column with 2px gap and 3px × 4px padding from the game edge. Nodes can nudge by `x`, `y`
  virtual px (dungeon logo `y = 10`, hint `y = -6`).
- **Shipped placement**: hearts top-left; timer top; coins and keys top-right; one hint or banner top or bottom;
  menus centered. Bottom-edge key hints stack as separate pills.
- **Spacing rhythm**: 1, 2, 3, 4, 5, 6 virtual px. Group gap 1; corner gap 2; pill padding 0 3; group padding 0 2;
  row padding 0 4 with a 6px gap between label and control; panel padding 5 × 6, gap 1, title margin-bottom 3,
  minimum width 96.
- No breakpoints: the layout scales by whole numbers only.

## Elevation & Depth

Flat. No `box-shadow` anywhere. Depth comes from translucent ink over the art (55% for pills, up to 82% for the
panel) and the panel's 1px 14% white edge. The only shadows are text drops: `0 1px 0 #000` on light text and
`0 1px 0 #5a3a14` under the platformer's gold title.

**The CRT Glass Rule.** The CRT filter is the one depth effect, and it covers the whole game box, HUD included:
`retro(1px·s 12 .3) crt(.25 .3 .3)` (grid 1 virtual px, 12 levels, .3 scanlines; curvature .25, mask .3, glow .3),
exactly `retro(4px 12 .3) crt(.25 .3 .3)` at scale 4. On by default (`crt = true` in both games' save defaults); a
Settings toggle turns it off.

## Shapes

Small, tight corners that scale with the pixels: 1px (meter fill, toggle badge), 2px (meter track, menu rows, debug
pill), 3px (pills, groups, logo, banners), 4px (panel). Borders exist only on the panel (1px, Panel Edge). Icons are
square atlas frames, 16×16 by default (18 in the approved mock).

## Components

All components are HUD nodes from `engine/src/hud.luau`, turned into elements by `engine/tern/ui_main.luau` and
styled by `engine/tern/pane.css`. Games add a class (`class = "pf-gold"`) for local color and keep the engine shape.

- **HUD Pill** (`hud:text`, `.pl-pill`): one line of Body text in HUD Ink, 3px radius, `white-space: pre`. The
  default for every free-standing text.
- **HUD Group** (`hud:group`, `.pl-group`): a row of icons and Numeral counters in one pill, gap 1. `bare = true`
  removes the pill. Counters inside lose their own pill and switch to Numeral.
- **Icon Bar** (`hud:bar` with `icons`): hearts as a group of atlas icons (full / half / empty frames).
- **Meter** (`hud:bar`, `.pl-bar`): 40 × 4 track in HUD Ink, 1px inset, filled with Heart Red to `--f`.
- **Menu Panel** (`hud:panel`, `scene:menu`, `.pl-panel`): centered column, 82% ink, 1px Panel Edge, 4px radius,
  padding 5 × 6, min-width 96. Optional gold Title as the first child. Text inside has no pill of its own.
- **Menu Row** (`.pl-button`, `.pl-toggle`, `.pl-slider`): bold Menu Lavender text with the 1px black drop, 2px radius,
  label left, control right.
  - Hover (pointer): 10% white veil.
  - Selected (`.pl-sel`): Coin Gold fill, Selected Ink text, no drop. This is the keyboard/pad cursor and the only
    focus treatment: the root and focus-relay spans set `outline: none`, and there is no `:focus-visible` style.
  - Disabled (`.pl-dis`): 45% opacity, default cursor (for example "Watch replay" with no run recorded).
- **Toggle** (`.pl-toggle`): row plus a 6px Label badge after the text: "OFF" on a 12% white veil, "ON" on Toggle
  Green with white text.
- **Slider** (`.pl-slider`, `.pl-track`): row plus Tern's native slider, a 56px track (plus 48px right padding for
  the native value). Screenshots show a gray track, white round thumb and an unscaled "70%" value in gray; none of
  that is styled by the bundle CSS.
- **Title Logo** (`.dg-logo`, `.pf-title`): game name in gold at the top of the title screen, in a pill.
- **Hint Pill** (`.dg-hint`, `.pf-hint`, `.dg-dim`): bottom-anchored key hints; dungeon's gameplay hint is gold on
  78% ink, title and settings hints are Body Quiet.
- **Replay Banner** (`.dg-replay`, `.pf-replay`): "REPLAY 0:01.5 / 0:03.5" in white on red, +1px tracking, no drop.
- **Debug Pill** (`.pl-debug`): Micro mint text on 60% black, only with debug tools on.

### Launcher components

The launcher (`launcher/ui.luau`, `launcher/pane.css`) is not an engine game; it builds its own elements with the
same tokens. Its list and preview are DESIGN.md's pills, rows and panel; these pieces are its own.

- **Key Pill** (`.lc-k`): an action or hint, "Enter play", "Esc close": the key cap in Coin Gold, the verb in Hint
  Pale, on 78% ink. Every one is clickable and does what its key does (`.lc-act`). Hover deepens the ink to 92%
  (Hud Ink Press) and turns the verb white; it never takes a white veil, because pills sit over art and the brick
  strip.
- **Pixel Key Cap** (`.lc-arw`): arrow keys are drawn as pixels in gold with the 1px black drop, never the font's
  thin glyphs: both arrows (11px slot) for "pick a game", one down arrow (`.lc-arw1`, 5px slot) for "↓ folder".
- **Row hover** (`.lc-r`): every clickable unselected row takes the 10% Row Hover veil; the gold selected row keeps
  its gold.
- **Error Pill** (`.lc-small.lc-bad`, `.lc-pill.lc-bad`): what went wrong, inline where it happened ("That folder
  exists.", "Type a folder first.", "The copy failed. Try again."): Replay Red, white text, no black drop (a drop
  on solid red muddies the letters). It names the problem and the recovery in one line.
- **Problem Line**: an Error Pill in the caption row for a problem outside the launcher, "Can't run plunge. Try
  plunge doctor"; the command is white like the rest, never gold on red.
- **Folder Line** (`.lc-small.lc-act`): the path a new game will get, Dim Lilac in a HUD Pill under the name field;
  a click (or Down) edits the games folder in the same field-row form, so settings never become a dialog. Hover:
  Row Hover veil.
- **Building Caption**: after New or Enter, while the CLI builds, the caption reads "Building moon-min" and its
  dots count up every 350 ms, padded to a fixed width so the pill does not jump. Nothing animates before the first
  action.
- **Count Pills** (`.lc-mores`, `.lc-more`, `.lc-tri`): when YOURS holds more games than fit, its group label carries
  "▲N more" and "▼N more" on the Badge Off veil (Badge Hover on hover), each with a 5×3 Menu Lavender pixel triangle;
  a click moves the focus to the next hidden game.
- **The YOURS window**: YOURS shows at most three own games around the focus, then "+ New game", so PLAY and LEARN
  stay on screen however many games there are. Rows keep their identity (the game's folder) as the list reorders,
  and the focus stays on its game.

## Do's and Don'ts

### Do:
- **Do** write every length as `calc(Npx * var(--s, 1))` in virtual px, and keep whole-number scaling.
- **Do** put free-standing text in a HUD Pill (rgb(10 8 16 / 55%), 3px radius, 0 3px padding) with a `0 1px 0 #000`
  drop.
- **Do** put choices in the Menu Panel (82% ink, 1px rgb(255 255 255 / 14%) edge, 4px radius) and mark the current
  row with the gold fill (#f4d35e on #1b1424).
- **Do** keep the CRT filter on by default (`retro(4px 12 .3) crt(.25 .3 .3)` at scale 4) with a Settings toggle.
- **Do** use bundled Kenney PNG art for imagery and `image-rendering: pixelated` for canvases and icons.

### Don't:
- **Don't** use inline `style` or `url()` in CSS; pass values through custom properties set with `ui.attr`.
- **Don't** add `box-shadow`, gradients, or extra accent hues; depth is translucent ink, color is the art.
- **Don't** use fractional scales or smooth image scaling; pixels stay crisp.
- **Don't** put large opaque surfaces over the play area; HUD lives in the anchors, and only menus take the center.
