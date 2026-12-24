# Request: game controller input for plugins

Draft for Stencil (not sent; sending is the user's call). Tern 1.0.3, macOS arm64.

## What is missing

UI bundles receive keyboard, pointer, wheel and touch events only (`guides/blocks`, `PaneEvent` in the
type file). A search of every manual page for gamepad, joystick and controller finds no API on any surface.

## What Plunge does instead (works, with costs)

The same native helper that mixes audio (`helper/`, `docs/engine/helper.md`) reads controllers with
`gilrs` after `pads on`, filtered to Joystick / GamePad / MultiAxisController HID usages so no keyboard or
mouse is opened (no Input Monitoring prompt expected; unverified with real hardware). It prints
`pad <n> button <name> <0|1>` / `pad <n> axis <name> <v>` lines; the host half queues them in the
block model with sequence numbers, because model updates reach the bundle merged per drawn frame and a
press-and-release inside one frame would otherwise be lost (`longshot/spikes/bridge/FINDINGS.md` 1d:
a burst of 180 renders reached the bundle as 19 updates).

Costs:
- the controller is read on the machine running the host half, not on the viewer's machine;
- one more hop (helper → host → model → bundle) and a model queue every game must manage;
- a native binary per platform.

## Proposed API

Bundle events like the keyboard ones, delivered to the focused instance:

```luau
-- ui.bind(key, "gamepad")  → events:
{ ev = "padconnected", pad = 0, name = "Xbox Wireless Controller" }
{ ev = "paddown" | "padup", pad = 0, button = "a" | "b" | "x" | "y" | "lb" | "rb" | "lt" | "rt"
	| "back" | "start" | "ls" | "rs" | "up" | "down" | "left" | "right" }
{ ev = "padaxis", pad = 0, axis = "lx" | "ly" | "rx" | "ry" | "lt" | "rt", value = -1..1 }
{ ev = "paddisconnected", pad = 0 }
```

Edges delivered individually (never coalesced away), axes coalesced to the latest value per frame, and
the standard mapping (W3C Gamepad "standard" layout) so games need no per-device tables. Read on the
machine showing the window, like keys.
