--!strict
local t = require("@plunge-test")
local plunge = require("@plunge")
local game = require("../main")

t.test("the box starts in the middle", function()
	local run = plunge.headless(game, { seed = 1 })
	run:steps(1)
	t.eq(run:scene().box.x, 160)
end)

t.done()
