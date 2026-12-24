--!strict
-- Entities: plain tables with fields. Methods (registry.entityMethods: the kernel's and those features
-- add) are copied onto each entity as function fields when it is created; there are no metatables
-- (the Tern UI bundle has none).
--
-- Kernel fields: id, kind, name?, x, y, rotation (radians), sx, sy (scale), layer, parent?,
-- children, tags (a set), alive, scene. Anything else passed to spawn is copied on as-is.
-- Fields starting with "_" are private (left out of snapshots); `_entity = true` marks an entity.

local registry = require("./registry")

export type Entity = {
	id: number,
	kind: string,
	x: number,
	y: number,
	rotation: number,
	sx: number,
	sy: number,
	layer: string,
	alive: boolean,
	tags: { [string]: boolean },
	children: { any },
	parent: any,
	scene: any,
	remove: (self: Entity) -> (),
	attach: (self: Entity, child: any, keepWorld: boolean?) -> any,
	detach: (self: Entity, keepWorld: boolean?) -> any,
	world: (self: Entity) -> (number, number, number, number, number),
	matrix: (self: Entity) -> (number, number, number, number, number, number),
	tag: (self: Entity, name: string) -> any,
	untag: (self: Entity, name: string) -> any,
	has: (self: Entity, name: string) -> boolean,
	[string]: any,
}

local entity = {}

local Methods = {}

function entity.is(v: any): boolean
	return type(v) == "table" and v._entity == true
end

-- Builds an entity from spawn fields (no scene, no parent yet).
function entity.new(kind: string, fields: { [string]: any }?): any
	local e: any = {}
	if fields then
		for k, v in fields do
			e[k] = v
		end
	end
	for k, fn in registry.entityMethods do
		e[k] = fn
	end
	e._entity = true
	e.kind = kind
	e.x = e.x or 0
	e.y = e.y or 0
	e.rotation = e.rotation or 0
	local scale = e.scale
	if scale ~= nil then
		e.sx, e.sy = scale, scale
		e.scale = nil
	end
	e.sx = e.sx or 1
	e.sy = e.sy or 1
	local tags = {}
	if type(e.tags) == "table" then
		for k, v in e.tags do
			if type(k) == "number" and type(v) == "string" then
				tags[v] = true -- a list of names
			elseif type(k) == "string" and v then
				tags[k] = true -- already a set
			end
		end
	end
	e.tags = tags
	e.parent = nil
	e.children = {}
	e.alive = true
	return e
end

-- The world transform as an affine matrix (a, b, c, d, e, f): x' = a·x + c·y + e, y' = b·x + d·y + f.
-- Local = translate(x, y) · rotate(rotation) · scale(sx, sy), composed through every parent.
local function matrixOf(self: any): (number, number, number, number, number, number)
	local r, sx, sy = self.rotation, self.sx, self.sy
	local cs, sn = 1, 0
	if r ~= 0 then
		cs, sn = math.cos(r), math.sin(r)
	end
	local a, b, c, d = cs * sx, sn * sx, -sn * sy, cs * sy
	local x, y = self.x, self.y
	local p = self.parent
	if p == nil then
		return a, b, c, d, x, y
	end
	local pa, pb, pc, pd, pe, pf = matrixOf(p)
	return pa * a + pc * b, pb * a + pd * b, pa * c + pc * d, pb * c + pd * d, pa * x + pc * y + pe, pb * x + pd * y + pf
end
entity.matrix = matrixOf

function Methods.matrix(self: any): (number, number, number, number, number, number)
	return matrixOf(self)
end

-- World position, rotation and scale: x, y, rotation, sx, sy.
-- (Rotation adds and scale multiplies through parents; exact for uniform scale.)
function Methods.world(self: any): (number, number, number, number, number)
	local _, _, _, _, x, y = matrixOf(self)
	local rot, sx, sy = 0, 1, 1
	local p = self
	while p ~= nil do
		rot += p.rotation
		sx *= p.sx
		sy *= p.sy
		p = p.parent
	end
	return x, y, rot, sx, sy
end

-- Sets local fields so the entity lands at the given world transform under its current parent.
local function setWorld(self: any, wx: number, wy: number, wrot: number, wsx: number, wsy: number)
	local p = self.parent
	if p == nil then
		self.x, self.y, self.rotation, self.sx, self.sy = wx, wy, wrot, wsx, wsy
		return
	end
	local a, b, c, d, e, f = matrixOf(p)
	local det = a * d - b * c
	if det == 0 then
		return -- a zero-scale parent has no inverse; keep the local fields
	end
	local dx, dy = wx - e, wy - f
	self.x = (d * dx - c * dy) / det
	self.y = (a * dy - b * dx) / det
	local _, _, prot, psx, psy = Methods.world(p)
	self.rotation = wrot - prot
	self.sx = if psx ~= 0 then wsx / psx else wsx
	self.sy = if psy ~= 0 then wsy / psy else wsy
end

local function unlink(child: any)
	local p = child.parent
	if p == nil then
		return
	end
	local i = table.find(p.children, child)
	if i then
		table.remove(p.children, i)
	end
	child.parent = nil
end
entity.unlink = unlink

-- Makes `child` a child of this entity. By default the child's x, y, rotation and scale stay as they
-- are and become relative to this entity; with `keepWorld` they are recomputed so it does not move.
-- Refuses cycles, self-attachment, removed entities and entities of another scene.
function Methods.attach(self: any, child: any, keepWorld: boolean?): any
	if not entity.is(child) then
		error("attach: child is not an entity", 2)
	end
	if child == self then
		error(`attach: cannot attach {self.kind} #{self.id} to itself`, 2)
	end
	if not self.alive or not child.alive then
		error("attach: cannot attach removed entities", 2)
	end
	if child.scene ~= self.scene then
		error("attach: entities belong to different scenes", 2)
	end
	local p = self.parent
	while p ~= nil do
		if p == child then
			error(`attach: {child.kind} #{child.id} is an ancestor of {self.kind} #{self.id} (cycle)`, 2)
		end
		p = p.parent
	end
	if child.parent == self then
		return child
	end
	local wx, wy, wrot, wsx, wsy = 0, 0, 0, 1, 1
	if keepWorld then
		wx, wy, wrot, wsx, wsy = Methods.world(child)
	end
	unlink(child)
	child.parent = self
	table.insert(self.children, child)
	if keepWorld then
		setWorld(child, wx, wy, wrot, wsx, wsy)
	end
	return child
end

-- Detaches this entity from its parent (local fields kept, or world kept with `keepWorld`).
function Methods.detach(self: any, keepWorld: boolean?): any
	if self.parent == nil then
		return self
	end
	if keepWorld then
		local wx, wy, wrot, wsx, wsy = Methods.world(self)
		unlink(self)
		setWorld(self, wx, wy, wrot, wsx, wsy)
	else
		unlink(self)
	end
	return self
end

-- Marks the entity (and its children) removed. Removed entities are skipped by queries and drawing at
-- once and dropped from the scene at the end of the step, so removing while iterating is safe.
function Methods.remove(self: any)
	if not self.alive then
		return
	end
	self.alive = false
	local scene = self.scene
	if scene ~= nil then
		scene._dead += 1
	end
	for _, c in self.children do
		Methods.remove(c)
	end
end

function Methods.tag(self: any, name: string): any
	self.tags[name] = true
	return self
end

function Methods.untag(self: any, name: string): any
	self.tags[name] = nil
	return self
end

function Methods.has(self: any, name: string): boolean
	return self.tags[name] == true
end

registry.define("entity", Methods)

return entity
