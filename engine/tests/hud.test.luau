--!strict
local t = require("./testkit")
local hud = require("../src/hud")
local plunge = require("../src/plunge")
require("../src/menu")

-- A 64×32 sheet of 16×16 tiles (4 columns) plus a rectangle frame and an animation.
local function uiAtlas(): any
	return {
		format = "plunge-atlas",
		version = 1,
		image = "tiles",
		imageWidth = 64,
		imageHeight = 32,
		tileWidth = 16,
		tileHeight = 16,
		spacing = 0,
		margin = 0,
		columns = 4,
		count = 8,
		frames = { heart = 5, half = 6, empty = 7, coin = { x = 48, y = 16, w = 8, h = 8 } },
		animations = { spin = { frames = { "coin" }, fps = 4 } },
	}
end

-- The HUD nodes of a game whose only scene's hud() is `draw`, after one step; and the run.
local function hudOf(draw: (h: any) -> ()): (any, any)
	local game = plunge.game()
	game.assets:add("atlas", "ui", uiAtlas())
	local s: any = game:scene("s")
	s.hud = function(_self: any, h: any)
		draw(h)
	end
	local run = plunge.headless(game)
	run:steps(1)
	return run:frame().hud, run
end

local function framesOf(nodes: { any }): { any }
	local out = {}
	for _, n in nodes do
		table.insert(out, n.frame)
	end
	return out
end

t.test("text nodes carry kind, key, text and options", function()
	local h = hud.new()
	hud.reset(h)
	local node = h:text("coins", 12, { at = "top-left", x = 4, class = "big" })
	t.eq(node, { kind = "text", key = "coins", text = "12", at = "top-left", x = 4, class = "big" })
	t.eq(h.nodes, { node })
end)

t.test("nodes are reused per key across frames and cleared of old fields", function()
	local h = hud.new()
	hud.reset(h)
	local a = h:text("k", "one", { at = "top" })
	hud.reset(h)
	t.eq(#h.nodes, 0)
	local b = h:text("k", "two")
	t.eq(a, b)
	t.eq(b, { kind = "text", key = "k", text = "two" })
end)

t.test("a key used twice in one frame gets two nodes", function()
	local h = hud.new()
	hud.reset(h)
	local a = h:text("k", "one")
	local b = h:text("k", "two")
	t.truthy(a ~= b)
	t.eq(a.text, "one")
	t.eq(#h.nodes, 2)
end)

t.test("custom node kinds through node()", function()
	local h = hud.new()
	hud.reset(h)
	local n = h:node("bar", "hp", { value = 0.5 })
	t.eq(n, { kind = "bar", key = "hp", value = 0.5 })
	t.errors(function()
		h:text(3 :: any, "x")
	end, "string key")
end)

t.test("group nests the nodes its body adds, in order; only the group is anchored", function()
	local h = hud.new()
	hud.reset(h)
	h:text("a", "A")
	local g = h:group("purse", { at = "top-right" }, function(b: any)
		b:text("n", "x12")
		b:group("inner", { bare = true }, function(b2: any)
			b2:text("m", "m")
		end)
	end)
	h:text("b", "B")
	t.eq(#h.nodes, 3)
	t.truthy(h.nodes[2] == g)
	t.eq(g.kind, "group")
	t.eq(g.at, "top-right")
	t.eq(#g.children, 2)
	t.eq(g.children[1], { kind = "text", key = "n", text = "x12" })
	t.eq(g.children[2].bare, true)
	t.eq(g.children[2].children, { { kind = "text", key = "m", text = "m" } })
	t.eq(h.nodes[3].key, "b", "back at the top level after the body")
end)

t.test("a group's children list is reused and rebuilt each frame", function()
	local h = hud.new()
	hud.reset(h)
	local g1 = h:group("g", nil, function(b: any)
		b:text("x", 1)
		b:text("y", 2)
	end)
	local kids = g1.children
	hud.reset(h)
	local g2 = h:group("g", nil, function(b: any)
		b:text("y", 3)
	end)
	t.truthy(g1 == g2 and g2.children == kids)
	t.eq(kids, { { kind = "text", key = "y", text = "3" } })
end)

t.test("a group with a list body moves nodes already built into it", function()
	local h = hud.new()
	hud.reset(h)
	local a = h:text("a", "A")
	local b = h:text("b", "B")
	local g = h:group("g", { at = "bottom" }, { b, a })
	t.eq(#h.nodes, 1)
	t.truthy(h.nodes[1] == g)
	t.truthy(g.children[1] == b and g.children[2] == a)
	t.errors(function()
		h:group("bad", nil, 5 :: any)
	end, "function or a list")
end)

t.test("an error inside a body does not strand the next frame inside the container", function()
	local h = hud.new()
	hud.reset(h)
	local ok = pcall(function()
		h:group("g", nil, function(_b: any)
			error("boom")
		end)
	end)
	t.eq(ok, false)
	hud.reset(h)
	h:text("x", 1)
	t.eq(#h.nodes, 1)
	t.eq(h.nodes[1].key, "x")
end)

t.test("panel: a centered column with its title first", function()
	local h = hud.new()
	hud.reset(h)
	local p = h:panel("pause", { title = "Paused", class = "dlg" }, function(b: any)
		b:button("resume", "Resume")
	end)
	t.eq(p.at, "center")
	t.eq(p.title, nil)
	t.eq(p.class, "dlg")
	t.eq(p.children, {
		{ kind = "text", key = "pause/title", text = "Paused", class = "pl-title" },
		{ kind = "button", key = "resume", text = "Resume" },
	})
	local q = h:panel("corner", { at = "top-left" })
	t.eq(q.at, "top-left")
	t.eq(q.children, {})
end)

t.test("button, toggle and slider nodes", function()
	local h = hud.new()
	hud.reset(h)
	t.eq(h:button("go", "Go", { disabled = true }), { kind = "button", key = "go", text = "Go", disabled = true })
	t.eq(h:toggle("crt", "CRT", true, { selected = true }), {
		kind = "toggle",
		key = "crt",
		text = "CRT",
		on = true,
		selected = true,
	})
	t.eq(h:toggle("off", "Off", nil :: any).on, false)
	t.eq(h:slider("vol", "Volume", 1.4), { kind = "slider", key = "vol", text = "Volume", value = 1, steps = 20 })
	t.eq(h:slider("lo", "Low", -2).value, 0)
	t.eq(h:slider("ten", "Ten", 0.5, { steps = 10 }).steps, 10)
	t.errors(function()
		h:slider("bad", "Bad", 0.5, { steps = 0 })
	end, "steps")
end)

t.test("bar: a meter of value out of max", function()
	local h = hud.new()
	hud.reset(h)
	t.eq(h:bar("hp", 3, 5, { w = 30, at = "top-left" }), { kind = "bar", key = "hp", value = 3, max = 5, w = 30, at = "top-left" })
	t.errors(function()
		h:bar("bad", 1, 0)
	end, "max above 0")
end)

t.test("icon: one atlas frame as canvas items the size of the frame", function()
	local nodes, run = hudOf(function(h: any)
		h:icon("heart", "ui/heart", { at = "top-left" })
		h:icon("coin", "ui/coin")
		h:icon("six", "ui/6")
		h:icon("spin", "ui/spin")
	end)
	t.eq(nodes[1], {
		kind = "icon",
		key = "heart",
		at = "top-left",
		frame = "ui/heart",
		w = 16,
		h = 16,
		items = { { "clip", 0, 0, 16, 16, { { "image", 0, -16, 64, 32, "tiles" } } } },
	})
	t.eq(nodes[2].items, { { "clip", 0, 0, 8, 8, { { "image", -48, -16, 64, 32, "tiles" } } } })
	t.eq({ nodes[2].w, nodes[2].h }, { 8, 8 })
	t.eq(nodes[3].items, { { "clip", 0, 0, 16, 16, { { "image", -16, -16, 64, 32, "tiles" } } } })
	t.eq(nodes[4].items, nodes[2].items, "an animation shows its first frame")
	local items = nodes[1].items
	t.truthy(run:frame().hud[1].items == items, "the items table is reused across frames")
end)

t.test("icon errors: unknown frames, specs without an atlas, no assets service", function()
	t.errors(function()
		hudOf(function(h: any)
			h:icon("x", "ui/nope")
		end)
	end, "no frame or animation")
	t.errors(function()
		hudOf(function(h: any)
			h:icon("x", "heart")
		end)
	end, "<atlas>/<frame>")
	local h = hud.new()
	hud.reset(h)
	t.errors(function()
		h:icon("x", "ui/heart")
	end, "assets service")
end)

t.test("bar of icons: hearts with halves and empties", function()
	local nodes = hudOf(function(h: any)
		h:bar("hp", 2.5, 4, { at = "top-left", icons = { full = "ui/heart", half = "ui/half", empty = "ui/empty" } })
		h:bar("lives", 2.5, 4, { icons = { full = "ui/heart" } })
		h:bar("pairs", 3, 6, { per = 2, icons = { full = "ui/heart", empty = "ui/empty" } })
	end)
	local hp = nodes[1]
	t.eq(hp.kind, "bar")
	t.eq({ hp.value, hp.max, hp.icons, hp.at }, { 2.5, 4, nil, "top-left" })
	t.eq(framesOf(hp.children), { "ui/heart", "ui/heart", "ui/half", "ui/empty" })
	t.eq(hp.children[3].key, "hp/3")
	t.eq(framesOf(nodes[2].children), { "ui/heart", "ui/heart", "ui/heart" }, "no half: full from half a unit up")
	t.eq(framesOf(nodes[3].children), { "ui/heart", "ui/heart", "ui/empty" })
end)

t.done()
