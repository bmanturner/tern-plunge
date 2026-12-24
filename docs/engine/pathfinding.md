# Pathfinding (feature 21)

`engine/src/paths.luau` (feature `"paths"`, order 55). A* on a tile grid, spread over ticks: a scene
queues searches with `self.paths:find(…)`, and before each step the feature expands queued searches
within a shared per-tick node budget, so twenty enemies asking for a path at once cost a fixed slice of
every step instead of one long stall. `findNow` runs a search to the end at once (tests, small maps,
menus).

## Grids

A search runs on any object with the tile grid interface (see [collision](collision.md#tiles)):
`tileWidth`, `tileHeight`, `width`, `height` (in tiles), optional `x`, `y` (world position of tile
`(0, 0)`'s top-left corner, default `0, 0`) and the method `grid:solidAt(tx, ty)`. The default is
`scene.grids[1]`, which the [tilemap](tilemaps.md) feature fills (`self:tilemap("level1")`); pass
`grid = …` for another one. Searches never leave the grid's `width × height` cells.

## API

```luau
local req = self.paths:find(fromX, fromY, toX, toY, {   -- world px; every option is optional
	grid = self.map.grid,      -- default scene.grids[1]
	diagonal = false,          -- 8 directions instead of 4
	cornerCut = false,         -- with diagonal: may a diagonal step pass one blocked side cell
	maxNodes = 4000,           -- give up ("none") after expanding this many nodes
	budget = nil,              -- most nodes this request may expand per tick (default: no own cap)
	smooth = false,            -- drop points the previous point can see past (line of sight)
	cost = function(tx, ty) return 1 end,     -- cost of entering a cell; nil = blocked (default 1)
	blocked = function(tx, ty) return false end,  -- extra blocked cells (doors, hazards)
	blockers = true,           -- cells covered by `solid` entities are blocked; or a kind/tag name
	ignore = hero,             -- an entity that never blocks (with blockers)
	onDone = function(req) end,   -- called once with the request when it becomes "found" or "none"
})
local req = self.paths:findNow(fromX, fromY, toX, toY, opts)   -- same, finished on return

req.status     -- "pending" | "found" | "none" | "cancelled"
req.path       -- when found: { { x = wx, y = wy }, … } (keyed fields, read p.x and p.y) world-point cell centres after the start, ending at the goal's
req.cost       -- when found: the grid path's cost (sum of step length × entered cell's cost)
req.expanded   -- nodes expanded so far
req:cancel()   -- stop a pending search (no onDone); nothing for a finished one

self.paths.budget = 200            -- nodes expanded per tick across all of this scene's searches
self.paths:pending() -> number     -- searches still pending
self.paths:cancelAll()
self.paths:follow(e, req, speed) -> arrived   -- move e one step along req.path (below)
```

- The start and goal are the cells containing the two points. A goal outside the grid, or on a blocked
  cell, ends as `"none"` without expanding anything. A start on the goal gives `"found"` with an empty
  path. The start cell is never tested (an entity standing in a wall can walk out).
- Moves: 4 directions cost 1 × the entered cell's cost; diagonals √2 ×. Without `cornerCut` a diagonal
  step needs both side cells open (nothing clips a wall corner); with it, one is enough. Two blocked
  side cells always block the diagonal.
- A cell is blocked when `grid:solidAt` says solid, `blocked(tx, ty)` returns true, a blocker entity
  covers it, or `cost(tx, ty)` returns nil. `cost` is only asked about non-solid cells. Each cell is
  asked at most once per search.
- `cost` values should be at least 1: the heuristic (Manhattan, or octile with diagonals) assumes every
  step costs at least its length, which keeps paths optimal. Cheaper cells still give valid paths, not
  always the cheapest.
- `blockers` marks the cells an entity's hitbox covers (half-open, like [collision](collision.md#touching-is-not-overlapping);
  a circle as its bounding box), or the cell of its world position when it has no hitbox. `true`
  means every entity with `solid = true`; a string means entities of that kind or tag. The start and
  goal cells never count as blocked by entities (the mover; the target it chases). Entities are read
  when the search starts.

## Ticks and budget

`find` queues the request; the feature's `prestep` hook (order 55: after tilemaps, physics and
collision, before the scene's `step`) expands queued searches, so a request made during step N is worked
on from step N+1's prestep, and a search that fits the budget is `"found"` before step N+1's `step`
runs. A request made in `enter()` is worked on in the same step's prestep (enter runs first).

Each tick `self.paths.budget` node expansions are shared round-robin by the pending requests: every
pending request gets an equal slice, the remainder goes one node at a time, and the next tick starts
with the request after the last one served, so no request starves. A request's own `budget` caps its
slice; what it leaves goes to the others. Only the top scene steps, so the searches of a scene under a
pushed one (a pause menu) wait with it. When a scene exits, its pending searches are cancelled.

Results do not depend on scheduling: a search spread over ten ticks returns the same path, cost and
`expanded` as `findNow`. If the grid changes while a search is spread over ticks, cells already asked
keep their first answer for that search; queue a new search after big changes.

Ties break deterministically: lowest `f = g + h` first, then the lowest `h` (closer to the goal), then the
node reached first. The same map and queries give the same paths on every run.

## Smoothing and following

With `smooth = true`, the path keeps only points the previous kept point cannot see past: line of sight
walks every cell the centre-to-centre segment passes (a supercover line; where it crosses a corner
exactly, the two side cells follow the corner rule above). The result is an any-angle path through cell
centres; `cost` still reports the grid path's cost. Line of sight checks blocked cells only, not costs.
Smoothing is for a point-sized mover: a wide hitbox can still scrape corners.

`self.paths:follow(e, req, speed)` moves `e` along `req.path` at `speed` px/s for one step (call it once
per step from `step`): it heads for point `req.index` (starts at 1), carries leftover distance on to the
next point, and returns true once the last point is reached. It returns false without moving while the
request is not `"found"`. It moves the entity's `x`, `y` by the world-space change (exact for an entity
without a parent or with a translation-only parent) and ignores collision; for collision, steer with
`self:moveAndCollide(e, dx, dy)` towards `req.path[req.index]` yourself.

## Example

```luau
function room.enter(self: plunge.Scene)
	self:tilemap("dungeon")
	self.bat = self:spawn("bat", { x = 40, y = 40, hitbox = { w = 10, h = 10 } })
	self.hero = self:named("hero")
	self.chase, self.next = nil, nil
end

function room.step(self: plunge.Scene, dt: number)
	local bat, hero = self.bat, self.hero
	-- Re-plan twice a second (the old path keeps being followed until the new one is found).
	if self.ticks % 30 == 0 then
		self.next = self.paths:find(bat.x, bat.y, hero.x, hero.y, { diagonal = true, smooth = true })
	end
	if self.next and self.next.status ~= "pending" then
		self.chase, self.next = self.next, nil
	end
	if self.chase and self.chase.status == "found" then
		self.paths:follow(bat, self.chase, 40)
	end
end
```

## Snapshot

`snapshot.features.paths = { pending = n }`: the pending searches of every scene on the stack. A request
stored in scene state snapshots as its plain fields (`status`, `path`, `cost`, `expanded`, `index`).

## Headless testing

`findNow` needs no stepping: give the scene an inline grid (`self.grids = { { tileWidth = 16, tileHeight =
16, width = …, height = …, solidAt = function(self, tx, ty) … end } }`) and assert on `req.status`,
`req.cost` and the path's cells. For spread searches, set `self.paths.budget`, queue with `find`, then
`game:step()` and watch `req.expanded` grow by the budget each step.

`engine/tests/paths.test.luau` covers straight paths, walls, no path (enclosed, solid and outside goals,
`maxNodes`), diagonals with and without corner cutting, cost weights and nil costs, `blocked`, blocker
entities, budgets spreading a search with the same result as `findNow`, round-robin fairness and
per-request caps, cancel and scene exit, determinism and optimality against a reference Dijkstra on
seeded random maps, workspace reuse (no growth across repeated searches), smoothing and `follow`.

## Tern side

Nothing: pathfinding is pure simulation and draws nothing. Inside the UI bundle every hook has 50 ms;
the budget bounds each step's share of search work (lower `self.paths.budget` if a step runs long).
Each concurrent search holds one workspace (eleven arrays of `width ×
height` numbers), reused by later searches; memory grows with the number of searches in flight at once,
not with the number of searches made.
