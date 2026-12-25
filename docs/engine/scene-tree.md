# Scene tree (feature 2)

Entities are plain tables with fields, owned by a scene instance. Not an entity-component-system:
features add behavior through spawn fields (`body =`, `sprite =`) and methods.

## Fields

| Field | Meaning |
| --- | --- |
| `id` | unique per game, increasing in spawn order |
| `kind` | the first argument of `spawn` |
| `name` | optional label (`scene:named(name)`) |
| `x`, `y` | position relative to the parent (default 0) |
| `rotation` | radians, relative to the parent (default 0) |
| `sx`, `sy` | scale (default 1); `scale = n` at spawn sets both |
| `layer` | layer name (default `config.layer`, else `"world"`, else the first layer) |
| `parent`, `children` | the tree; set with `attach`/`detach` or `parent =` at spawn |
| `tags` | a set; `tags = { "a", "b" }` at spawn |
| `alive` | false once removed |
| `visible` | `false` hides it from drawing |
| `rect` | `{ w, h, fill?, stroke?, width?, radius? }`, drawn centered when there is no `draw` |
| `draw` | `function(entity, items)` appending canvas items to its layer |

Any other field passed to `spawn` is copied on. Fields starting with `_` are private (not in snapshots).

## API

```luau
local e = scene:spawn(kind, fields?)       -- appended in spawn order; feature spawn hooks run after
for _, e in scene:each(query?) do … end    -- live entities whose kind or tag is query (all with nil)
scene:first(query?)  scene:count(query?)  scene:named(name)
e:remove()                                 -- also removes children; dropped at the end of the step
parent:attach(child, keepWorld?)           -- re-parents; refuses cycles and self
child:detach(keepWorld?)
e:world() -> x, y, rotation, sx, sy        -- composed through parents
e:matrix() -> a, b, c, d, e, f             -- world affine matrix (x' = a·x + c·y + e, y' = b·x + d·y + f)
e:tag(name)  e:untag(name)  e:has(name)
```

- Local transform = translate(x, y) · rotate(rotation) · scale(sx, sy); the world matrix composes the
  parents'. `world()` reports rotation as the sum and scale as the product along the chain.
- `attach` keeps the child's local fields (it moves with the new parent); `keepWorld = true` recomputes
  them so the child stays where it is.
- Removal is deferred: a removed entity is skipped by queries and drawing at once and leaves the list
  after the step, so removing inside `each` is safe. Entities spawned inside `each` show up in the next
  query. Iteration and draw order is spawn order, always.
- Layers come from `config.layers` or a scene's `layers` field; spawning on an unknown layer errors with
  the list.

## Example

```luau
function level:enter()
	self.ship = self:spawn("ship", { x = 160, y = 90, rect = { w = 12, h = 12, fill = "#8cf" } })
	self:spawn("gun", { parent = self.ship, x = 8, rect = { w = 6, h = 2, fill = "#fff" } })
end

function level:step(dt: number)
	self.ship.rotation += dt
	for _, rock in self:each("rock") do
		if rock.x < -16 then
			rock:remove()
		end
	end
end
```

## Testing headless

`engine/tests/entity.test.luau` covers transforms, re-parenting, cycles, queries and deferred removal.
In a game test, read entities from `run:scene()` or `run:snapshot().entities` (parents and children as
ids).
