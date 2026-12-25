--!strict
-- Tests run without Tern: `plunge test` (or `luau tests/blank.test.luau` from the game folder) drives the
-- game step by step with plunge.headless and checks what happened. See docs/engine/loop.md.
local t = require("@plunge-test")
local plunge = require("@plunge")
local game = require("../main")
t.guard(game) -- print, os, setmetatable… are not available in Tern: make them fail here too

t.test("the alien starts on the crate", function()
	local run = plunge.headless(game)
	run:steps(1)
	local alien = run:scene().alien
	t.eq(alien.x, 160)
	t.eq(alien.y, 84)
	t.eq(alien.sprite.anim, "stand")
end)

t.test("holding → walks right at SPEED; letting go stands still", function()
	local run = plunge.headless(game)
	game:restart()
	run:steps(1)
	local alien = run:scene().alien
	run:press("right"):steps(60) -- one second
	t.near(alien.x, 160 + 90, 2)
	t.eq(alien.sprite.anim, "walk")
	run:release("right"):steps(2)
	t.eq(alien.sprite.anim, "stand")
end)

t.test("← faces left and the screen edge stops the alien", function()
	local run = plunge.headless(game)
	game:restart()
	run:press("left"):steps(300)
	local alien = run:scene().alien
	t.eq(alien.x, 24)
	t.eq(alien.sprite.flipX, true)
	run:release("left"):steps(1)
end)

t.test("a hot reload brings the alien back where it was", function()
	local run = plunge.headless(game)
	game:restart()
	run:press("down"):steps(20):release("down"):steps(1)
	local y = run:scene().alien.y
	game:restore(game:snapshot())
	t.eq(run:scene().alien.y, y)
end)

t.done()
