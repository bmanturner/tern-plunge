# Physics (feature 20)

Simple bodies on top of [collision](collision.md): gravity, velocity, friction, drag, bounce, speed caps,
one-way platforms, pushing, and moving platforms that carry what stands on them. Module:
`engine/src/physics.luau` (feature `physics`, hook order 45: its `poststep` runs after the scene's
`step`, so the velocities the step sets move the body in the same step).

## Bodies

```luau
local game = plunge.game({ physics = { gravity = 900 } })   -- defaults for every body

self.hero = self:spawn("hero", { x = 40, y = 120, body = { w = 10, h = 14, friction = 900 } })
self:spawn("crate", { x = 90, y = 120, solid = true, body = { w = 16, h = 16, mass = 3 } })
self:spawn("ledge", { x = 160, y = 100, body = { w = 48, h = 8, static = true, oneWay = true } })
self:spawn("lift", { x = 240, y = 140, vx = 30, body = { w = 32, h = 8, kinematic = true } })
```

A body is the `body = { … }` spawn field. The entity gets its own copy (a spec table can be shared
between spawns), plus `vx`, `vy` (px/s, default 0) unless the spawn fields give them.

| Body field | Default | Meaning |
| --- | --- | --- |
| `w`, `h`, `ox`, `oy` | | make the hitbox `{ w, h, ox, oy }` if the entity has none (not kept in the body) |
| `gravity` | `config.physics.gravity` (0) | px/s² added to `vy` each step (negative pulls up) |
| `friction` | 0 | ground deceleration of `vx`, px/s², while grounded |
| `airFriction` | 0 | the same while not grounded |
| `drag` | 0 | linear damping of both axes, 1/s (`v *= 1 - drag·dt`) |
| `bounce` | 0 | 0..1: on a hit the velocity on that axis becomes `-v·bounce` |
| `maxFall` | none | cap on downward `vy`, px/s |
| `maxSpeed` | none | cap on `|vx|`, px/s |
| `maxStep` | none | cap on the distance moved per step on each axis, px |
| `mass` | 1 | push strength; 0 pushes nothing |
| `static` | false | never moved by physics (a tween or the scene may move it; it still carries riders) |
| `kinematic` | false | moves by `vx`, `vy` exactly: no gravity, friction or collisions (moving platforms) |
| `oneWay` | false | the entity becomes a one-way platform (`entity.oneWay = true`) |

Every number defaults to `config.physics` of the same name, then to the default above.
`config.physics` accepts `gravity`, `friction`, `airFriction`, `drag`, `bounce`, `maxFall`,
`maxSpeed`, `maxStep`, `mass`. Unknown keys, bad values (negative, `bounce > 1`), `w` without `h`
and `static` with `kinematic` are errors at `plunge.game` / spawn. Body fields can be changed at any time
(e.g. `hero.body.gravity = 300` in water) and take effect next step. Static and kinematic bodies are
`solid` unless the spawn says `solid = false` or the body is `oneWay`; dynamic bodies are solid only
when the spawn says so (a crate that others stop at and can push).

A body without a hitbox moves freely (no collisions, no contacts).

## Contacts (read them in the scene's step)

| Field | Meaning |
| --- | --- |
| `body.grounded` | stood on something at the end of the last step: hit it moving down, or (not moving up) a solid tile, solid entity or one-way top lies within 0.01 px below |
| `body.landed` | true on the step `grounded` became true (including a body's first step on the ground) |
| `body.groundedTicks` | steps grounded in a row (0 in the air) |
| `body.airTicks` | steps in the air in a row (0 on the ground) |
| `body.walkedOff` | in the air after leaving the ground without moving up (what `coyote` needs) |
| `body:coyote(seconds)` | grounded, or walked (not jumped or bounced) off the ground at most `seconds` ago |
| `body.onWall` | -1 / 0 / 1: blocked on x this step, or touching a solid tile or entity on the left / right |
| `body.onCeiling` | hit something moving up this step |
| `body.ground` | the entity it stands on (a solid or one-way entity), nil on tiles or in the air |

## One step

For each scene step, after the scene's `step(dt)`:

1. Kinematic bodies move by `vx·dt`, `vy·dt` (plain `x`/`y` writes). Static and kinematic bodies record
   how far they moved since the last step, however that happened (velocity, tween, scene code); if any
   moved, the collision grid is rebuilt.
2. Every dynamic body, in spawn order:
   - `vy += gravity·dt` (semi-implicit Euler: the new velocity moves the body), then the `maxSpeed` and
     `maxFall` caps, then `dx, dy = vx·dt, vy·dt` capped by `maxStep`;
   - riders: a body grounded on a static or kinematic body last step first moves by that body's motion
     (through `moveAndCollide`, so walls still stop it);
   - x: `scene:moveAndCollide(e, dx, 0)`. Blocked by a solid dynamic body (with `mass > 0` on the mover),
     the mover pushes it by `rest · m / (m + its mass)` and follows it; otherwise a hit, or a move that
     ends exactly against a wall, sets `onWall` and `vx = -vx·bounce`;
   - y: a downward move is first shortened to the nearest one-way top the body starts above, then
     `scene:moveAndCollide(e, 0, dy)`. Moving down and stopped (or ending exactly on something):
     grounded, `vy = -vy·bounce`, or 0 if that rebound is no faster than one step of gravity (so bouncing
     settles). Moving up and stopped: `onCeiling`, `vy = -vy·bounce`;
   - after the move, friction (`friction` when grounded, else `airFriction`) takes `f·dt` off `|vx|`
     without crossing 0, and `drag` scales both velocities. So a velocity the scene sets each step is used
     in full for that step's move.

x moves before y, as separate sweeps; nothing tunnels at any speed (see `moveAndCollide`). Only fixed steps
and spawn order matter, so runs replay exactly.

## Jumping, short hops, coyote time

```luau
function level.step(self: plunge.Scene, dt: number)
	local hero, input = self.hero, self.input
	hero.vx = input:axis("left", "right") * 90
	if input:pressed("jump") and hero.body:coyote(0.1) then
		hero.vy = -260
	end
	if input:released("jump") and hero.vy < 0 then
		hero.vy *= 0.4 -- a short hop when the key comes up early
	end
	if hero.body.landed then
		self.audio:play("land")
	end
end
```

With gravity `g` and a jump at `-v` (with `v` a multiple of `g·dt`), the arc is symmetric: after `k`
steps the body is `v·dt·k - g·dt²·k(k+1)/2` px up (semi-implicit Euler), so it peaks around step
`v / (g·dt)` and lands on step `2·v / (g·dt) - 1` (e.g. `v = 300`, `g = 900` at 60 steps/s: step 39).

## One-way platforms

Solid only from above: a body passes through moving up or sideways and lands when it was above the
platform's top at the start of the move. Two kinds:

- **Entities**: `body = { …, oneWay = true }` (usually with `static` or `kinematic`) or a plain
  `oneWay = true` field next to a `hitbox`. They must not be `solid` (that blocks from every side).
- **Tiles**: a grid in `scene.grids` may implement `grid:oneWayAt(tx, ty) -> boolean`; those tiles must
  not be `solidAt`. The tilemap feature does not provide `oneWayAt` yet: the format and converter carry
  only one solid flag per cell, so one-way tiles from Tiled (a `oneWay` tile property) are future work.
  Inline grids (tests, generated levels) can provide it today.

## Moving platforms

Give the platform a `kinematic` body and set its `vx`/`vy`, or a `static` body and move it any other way
(tweens, paths, the scene). A body grounded on it is carried by the platform's motion each step, before
its own move, so it walks on the platform normally. Platforms moving up lift riders (the rider overlaps
the platform for a moment and leaves it upwards). Entities without a body are not tracked as carriers.

## Headless testing

`engine/tests/physics.test.luau` drives a game through `game:step()` with an inline tile grid and checks
free fall at exact positions, landing (grounded, `landed` once), jump arc symmetry, the short hop, friction
stopping in `v / (friction·dt)` steps, air friction and drag, walls (`onWall` both sides), ceiling bonks,
bounce (rebound speed and settling), `maxFall`, `maxSpeed`, one-way entities and tiles, kinematic and static
bodies, carrying, coyote time, pushing by mass, removal and bad specs. In a game test, step a headless run
and assert on `hero.y`, `hero.vy` and `hero.body.grounded`; `run:snapshot()` holds each body's plain fields
(`grounded`, `onWall`, … ; `ground` as an entity id; the `coyote` method and `_` fields are left out).

## Snapshots and hot reload

The body is plain data on the entity, so `game:snapshot()` holds it (`ground` as an id, re-linked to the
entity by `game:restore`). The spawn hook accepts a saved body (its contact fields and the `coyote`
method or `_` fields of a live body are fine) and rebuilds the rest: a restored game steps exactly like
the original. Grids live in scene fields with methods, so a level sets `self.grids` again in
`restored()` (or loads its tilemap by asset name).

## Tern side

Nothing: physics is pure simulation. It sends no messages and draws nothing; the debug overlay can draw
hitboxes with `collide.debugItems`.
