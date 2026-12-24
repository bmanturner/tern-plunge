--!strict
local t = require("./testkit")
local plaindata = require("../src/plaindata")
local entity = require("../src/entity")

t.test("copies data, drops functions, private keys and cycles", function()
	local loop: any = { a = 1 }
	loop.self = loop
	local src = {
		n = 1,
		s = "x",
		b = false,
		list = { 1, 2, { 3 } },
		fn = function() end,
		_private = 5,
		loop = loop,
	}
	local out = plaindata.copy(src)
	t.eq(out, { n = 1, s = "x", b = false, list = { 1, 2, { 3 } }, loop = { a = 1 } })
	t.truthy(out.list ~= src.list, "a copy, not the live table")
	t.eq(plaindata.copy(math.floor), nil)
end)

t.test("shared (non-cyclic) tables are copied at each place", function()
	local shared = { v = 1 }
	t.eq(plaindata.copy({ a = shared, b = shared }), { a = { v = 1 }, b = { v = 1 } })
end)

t.test("entities become ids", function()
	local e = entity.new("hero", { x = 1 })
	e.id = 7
	t.eq(plaindata.copy({ target = e, list = { e } }), { target = 7, list = { 7 } })
end)

t.test("entity view: parent and children ids, sorted tags, scene name", function()
	local p = entity.new("p", { tags = { "b", "a" } })
	p.id = 1
	local c = entity.new("c", { body = { w = 2, owner = p } })
	c.id = 2
	p.scene = { name = "level" }
	c.scene = p.scene
	p:attach(c)
	local view = plaindata.entity(p)
	t.eq(view.children, { 2 })
	t.eq(view.tags, { "a", "b" })
	t.eq(view.scene, "level")
	local cv = plaindata.entity(c)
	t.eq(cv.parent, 1)
	t.eq(cv.body, { w = 2, owner = 1 })
end)

t.done()
