---
version: 1
slug: "games-launcher"
primary_target: "games/launcher"
related_targets: []
---

# Surface: Plunge launcher

Scope: the launcher block ("Plunge" in Tern's command palette): its first screen, the New game flow
(starter, name, go), returning-user state, the agent-prompt copy, and errors (a game that fails to build).
Mode: operate. Audience and job: PRODUCT.md (newcomer reaches their own running game in ten minutes;
returning tinkerer reopens a game). Visual system: DESIGN.md, inherited unchanged.

Confirmed answers (2026-12-24): first screen shows everything at once, equally weighted (play, make, learn);
picking a game turns the launcher pane into the game, and for New/Edit the code opens in a pane beside it;
it must not feel like a settings dialog or file picker, and nothing slow may stand before the first action.
Layout chosen by the user from three sketches: "List and preview" (`.impeccable/mocks/decision/attract.png`).

Constraints: Tern UI bundle (no inline style, no url(), no runtime image loading: own games have no
screenshot, so their preview is their starter's art plus the name); keyboard first, mouse works too.

## Direction contract

THESIS: The launcher is the attract screen of an arcade you own: one list holding everything (play, yours,
learn) and one big screen showing exactly what Enter will start. It refuses the category default, a
settings-style project picker with a file list.

OWN-WORLD: DESIGN.md's system: `#0b0b10` letterbox, ink pills `rgb(10 8 16 / 55%)`, lavender group labels,
the one gold `#f4d35e` reserved for the focused row and key caps, Kenney pixel art inside the preview, bold
system monospace. CRT glass on the preview frame only; the menu itself renders crisp (the user's call on
reviewing the mock, 2026-12-24).

STORY: A newcomer sees every option at once with a demo already on the big screen; Enter plays it and the
pane becomes the game. N walks one decision at a time (starter, then name, then go) and opens the new game
in place with its code beside it. Returning users find their games under YOURS, most recently played first;
rows keep their identity as they reorder. Ask your agent copies a prompt and says so.

FIRST VIEWPORT: 320x180 stage. Left column, 124 px: PLUNGE logo pill, then PLAY / YOURS / LEARN labels with
entry pills; the focused entry is the gold row. Right: a 170x96 preview frame of the focused entry, under it
one line about it and the action pills (Enter play, E edit on own games, N new game, Esc close). Bottom:
brick strip with a hint pill. Signature move: the preview changes on every focus move with a one-frame CRT
channel-change blink, never a transition that delays input.

FORM: List and preview, position 3 of the ranked structural list; seed:5ca030b1d9314c8d.

FINISH: "unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance"

## Open decisions

- Thumbnail art per starter (fire authors it from Kenney tiles).
