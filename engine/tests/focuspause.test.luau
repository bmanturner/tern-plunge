--!strict
-- Pause on focus loss (game:setFocus, run:blur/run:focus): an auto-pause ends when focus returns, a
-- pause the game made itself survives it, and config.pauseOnBlur = false turns it off.
local t = require("./testkit")
local plunge = require("../src/plunge")

local STEP = 1000 / 60

local function boxGame(config: { [string]: any }?): any
	local cfg: { [string]: any } = { actions = { right = { "ArrowRight" } } }
	for k, v in config or {} do
		cfg[k] = v
	end
	local game = plunge.game(cfg)
	local s = game:scene("s")
	function s.enter(self: any)
		self.x = 0
	end
	function s.step(self: any, _dt: number)
		if self.input:held("right") then
			self.x += 1
		end
	end
	return game
end

t.test("losing focus pauses and releases held keys; focus back resumes", function()
	local game = boxGame()
	local run = plunge.headless(game)
	run:press("right"):steps(2)
	t.eq(run:scene().x, 2)
	run:blur()
	t.eq(game.paused, true)
	t.eq(game.autoPaused, true)
	t.eq(game:advance(STEP * 10), 0, "no steps while auto-paused")
	run:focus()
	t.eq(game.paused, false)
	t.eq(game.autoPaused, false)
	t.eq(game:advance(STEP * 3), 3)
	t.eq(run:scene().x, 2, "the blur released ArrowRight")
end)

t.test("a pause the game made before the blur stays after focus returns", function()
	local game = boxGame()
	local run = plunge.headless(game):steps(1)
	game:pause()
	run:blur()
	t.eq(game.autoPaused, false, "already paused: no auto-pause")
	run:focus()
	t.eq(game.paused, true, "still the game's pause")
end)

t.test("a pause the game makes during an auto-pause takes it over", function()
	local game = boxGame()
	local run = plunge.headless(game):steps(1)
	run:blur()
	game:pause() -- e.g. a host message that opens a pause menu
	t.eq(game.autoPaused, false)
	run:focus()
	t.eq(game.paused, true)
	game:resume()
	t.eq(game.paused, false)
end)

t.test("pauseOnBlur = false keeps the game running without focus", function()
	local game = boxGame({ pauseOnBlur = false })
	local run = plunge.headless(game):steps(1)
	run:blur()
	t.eq(game.paused, false)
	t.eq(game:advance(STEP * 2), 2)
	run:focus()
	t.eq(game.paused, false)
end)

t.test("a restart without focus stays auto-paused until focus returns", function()
	local game = boxGame()
	local run = plunge.headless(game):steps(3)
	run:blur()
	game:restart()
	t.eq(game.tick, 0)
	t.eq(game.autoPaused, true)
	run:focus()
	t.eq(game.paused, false)
end)

t.test("an auto-pause survives a snapshot round trip and ends on focus; the game's pause does not end", function()
	local game = boxGame()
	local run = plunge.headless(game):steps(3)
	run:blur()
	local snap = game:snapshot()
	t.eq(snap.autoPaused, true)
	local fresh = boxGame()
	fresh:restore(snap)
	t.eq(fresh.paused, true)
	t.eq(fresh.autoPaused, true)
	fresh:setFocus(true)
	t.eq(fresh.paused, false)

	run:focus()
	game:pause()
	local snap2 = game:snapshot()
	t.eq(snap2.autoPaused, nil, "absent unless auto-paused")
	local other = boxGame()
	other:restore(snap2)
	other:setFocus(true)
	t.eq(other.paused, true)
end)

t.test("a running snapshot restored without focus auto-pauses", function()
	local game = boxGame()
	plunge.headless(game):steps(3)
	local snap = game:snapshot()
	local fresh = boxGame()
	fresh:setFocus(false)
	fresh:restore(snap)
	t.eq(fresh.autoPaused, true)
end)

t.done()
