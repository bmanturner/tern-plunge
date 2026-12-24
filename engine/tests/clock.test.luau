--!strict
local t = require("./testkit")
local clock = require("../src/clock")
local plunge = require("../src/plunge")

-- Feeds `seconds` of real time as callbacks at `rate` per second, the way an adapter would:
-- each callback passes the time since the previous one, from a running timestamp.
local function feed(advance: (number) -> number, rate: number, seconds: number): number
	local steps, last = 0, 0
	for k = 1, rate * seconds do
		local now = k * 1000 / rate
		steps += advance(now - last)
		last = now
	end
	return steps
end

t.test("40, 60 and 120 callbacks a second give the same simulated time and ticks", function()
	local counts = {}
	for _, rate in { 40, 60, 120 } do
		local c = clock.new(60, 5)
		counts[rate] = feed(function(ms: number): number
			return clock.advance(c, ms)
		end, rate, 10)
		t.eq(c.droppedSteps, 0)
	end
	t.eq(counts[40], 600)
	t.eq(counts[60], 600)
	t.eq(counts[120], 600)
end)

t.test("the same holds through game:advance (sim time = ticks / tick rate)", function()
	local ticks = {}
	for _, rate in { 40, 60, 120 } do
		local game = plunge.game({ tick = 60 })
		local seen = 0
		local s = game:scene("s")
		function s.step(_self: any, dt: number)
			t.eq(dt, 1 / 60)
			seen += 1
		end
		feed(function(ms: number): number
			return game:advance(ms)
		end, rate, 10)
		ticks[rate] = game.tick
		t.eq(seen, game.tick)
		t.near(game.tick * game.dt, 10, 1 / 60)
	end
	t.eq(ticks[40], ticks[60])
	t.eq(ticks[60], ticks[120])
end)

t.test("jittery callbacks over 10 s stay within one step", function()
	local r = plunge.rng.new(3)
	local c = clock.new(60, 5)
	local steps, last = 0, 0
	while last < 10000 do
		local now = math.min(10000, last + r:float(4, 30))
		steps += clock.advance(c, now - last)
		last = now
	end
	t.truthy(steps >= 599 and steps <= 600, `got {steps}`)
end)

t.test("other tick rates", function()
	local c = clock.new(30, 5)
	t.eq(feed(function(ms: number): number
		return clock.advance(c, ms)
	end, 60, 2), 60)
end)

t.test("catch-up limit drops the excess and counts it", function()
	local c = clock.new(60, 5)
	t.eq(clock.advance(c, 1000), 5)
	t.eq(c.droppedSteps, 55)
	t.near(c.droppedMs, 55 * 1000 / 60, 1e-6)
	t.eq(c.behind, 1)
	t.near(c.alpha, 0, 1e-9)
	t.eq(clock.advance(c, 1000 / 60), 1)
	t.eq(c.behind, 1)
end)

t.test("advance(0), negative, NaN and huge ms are clamped", function()
	local c = clock.new(60, 5)
	t.eq(clock.advance(c, 0), 0)
	t.eq(clock.advance(c, -50), 0)
	t.eq(clock.advance(c, 0 / 0), 0)
	t.eq(c.acc, 0)
	t.eq(clock.advance(c, math.huge), 5)
	t.truthy(c.acc >= 0 and c.acc < 1000, "accumulator stays finite")
	t.truthy(c.droppedMs < math.huge)
	t.eq(clock.advance(c, 1000 / 60), 1)
end)

t.test("alpha is the leftover fraction of a step", function()
	local game = plunge.game({ tick = 60 })
	t.eq(game:advance(1000 / 120), 0)
	t.near(game.alpha, 0.5, 1e-6)
	t.eq(game:advance(1000 / 120), 1)
	t.near(game.alpha, 0, 1e-6)
	t.near(game:frame().debug.alpha, 0, 1e-6)
end)

t.test("pause stops advance; step single-steps while paused; resume continues", function()
	local game = plunge.game({ tick = 60 })
	game:scene("s")
	game:advance(1000 / 60)
	t.eq(game.tick, 1)
	game:pause()
	t.eq(game.paused, true)
	t.eq(game:advance(500), 0)
	t.eq(game.tick, 1)
	game:step()
	game:step()
	t.eq(game.tick, 3)
	game:resume()
	t.eq(game.paused, false)
	t.eq(game:advance(1000 / 60), 1)
	t.eq(game.tick, 4)
	t.eq(game:frame().debug.tick, 4)
end)

t.test("bad config is refused", function()
	t.errors(function()
		plunge.game({ tick = 0 })
	end, "tick")
	t.errors(function()
		plunge.game({ maxCatchUp = 0 })
	end, "maxCatchUp")
end)

t.done()
