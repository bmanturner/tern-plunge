--!strict
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local game = require("../main")

t.test("the box starts centered and moves right while → is held", function()
	local run = plunge.headless(game, { seed = 1 })
	run:steps(1)
	local box = run:scene().box
	t.eq(box.x, 160)
	run:press("right")
	run:steps(30)
	t.truthy(box.x > 160, "box moved right")
	t.near(box.x, 160 + 120 * 30 / 60, 2.5)
	t.eq(box.y, 90)
end)

t.test("the frame draws the box as a rect", function()
	local run = plunge.headless(game, { seed = 1 })
	run:steps(1)
	local found = false
	for _, layer in run:frame().layers do
		for _, item in layer.items do
			if item[1] == "rect" and item[4] == 32 and item[5] == 32 then
				found = true
			end
		end
	end
	t.truthy(found, "a 32x32 rect is drawn")
end)

t.test("S sends a save of x, L asks for it, and the loaded value shows in the HUD", function()
	local run = plunge.headless(game, { seed = 1 })
	run:release("right") -- the game object is shared: an earlier test may have left → held
	run:steps(1)
	game:drain()
	run:tap("save")
	run:steps(1)
	local x = math.floor(run:scene().box.x)
	t.eq(game:drain(), { { kind = "save", slot = "hello", data = { x = x } } })
	run:tap("load")
	run:steps(1)
	t.eq(game:drain(), { { kind = "load", slot = "hello" } })
	game:receive({ kind = "loaded", slot = "hello", data = { x = 123 } })
	local found = false
	for _, node in run:frame().hud do
		if node.key == "loaded" and node.text == "loaded=123" then
			found = true
		end
	end
	t.truthy(found, "the HUD shows loaded=123")
end)

t.done()
