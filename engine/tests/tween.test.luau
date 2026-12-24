--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
local tween = require("../src/tween")

-- A game whose first scene ("play") calls setup(scene) in enter and step(scene) in step; a second
-- scene "other" to switch to. The play scene enters at step 0, so its `ticks` equals game.tick.
local function make(setup: (any) -> (), tick: number?, step: ((any) -> ())?): any
	local game = plunge.game({ tick = tick or 60 })
	local s = game:scene("play")
	function s.enter(self: any)
		setup(self)
	end
	if step ~= nil then
		local stepFn: (any) -> () = step
		function s.step(self: any, _dt: number)
			stepFn(self)
		end
	end
	game:scene("other")
	return game
end

-- Runs steps until step n (0-based) has run.
local function upTo(game: any, n: number)
	while game.tick <= n do
		game:step()
	end
end

t.test("seconds round to whole ticks at tick 60 and tick 30", function()
	local g60 = plunge.game({ tick = 60 })
	t.eq(g60.tweens:ticks(1), 60)
	t.eq(g60.tweens:ticks(0.5), 30)
	t.eq(g60.tweens:ticks(0.1), 6)
	t.eq(g60.tweens:ticks(1 / 60), 1)
	t.eq(g60.tweens:ticks(0.025), 2) -- 1.5 rounds up
	t.eq(g60.tweens:ticks(0.02), 1) -- 1.2
	t.eq(g60.tweens:ticks(0.008), 0) -- 0.48
	t.eq(g60.timers:ticks({ ticks = 7 }), 7)
	local g30 = plunge.game({ tick = 30 })
	t.eq(g30.tweens:ticks(1), 30)
	t.eq(g30.tweens:ticks(0.5), 15)
	t.eq(g30.tweens:ticks(0.1), 3)
	t.eq(g30.tweens:ticks(1 / 60), 1) -- 0.5 rounds up
	t.eq(g30.timers:ticks(0.05), 2) -- 1.5 rounds up
	t.eq(g30.timers:ticks(0.01), 0) -- 0.3
	t.errors(function()
		g30.tweens:ticks(-1)
	end, "seconds")
	t.errors(function()
		g30.tweens:ticks({ ticks = 1.5 })
	end, "whole")
end)

t.test("at tick 30 a 0.5 s tween takes 15 steps and a 0.1 s timer 3", function()
	local box = { x = 0 }
	local fired = -1
	local h: any
	local game = make(function(sc: any)
		sc.timers:after(0.1, function()
			fired = sc.ticks
		end)
		h = sc.tweens:to(box, 0.5, { x = 30 })
	end, 30)
	upTo(game, 14)
	t.eq(h.done, false)
	t.near(box.x, 28)
	upTo(game, 15)
	t.eq(box.x, 30)
	t.eq(h.done, true)
	t.eq(fired, 3)
end)

t.test("linear: exact values at known ticks, endpoints exact", function()
	local box = { x = 0.1 }
	local whole = { x = 0 }
	local h: any
	local game = make(function(sc: any)
		h = sc.tweens:to(box, { ticks = 10 }, { x = 0.7 })
		sc.tweens:to(whole, { ticks = 10 }, { x = 100 })
	end)
	upTo(game, 0)
	t.eq(box.x, 0.1)
	t.eq(whole.x, 0)
	upTo(game, 3)
	t.near(whole.x, 30)
	upTo(game, 5)
	t.near(box.x, 0.4)
	upTo(game, 9)
	t.near(box.x, 0.64)
	t.eq(h.done, false)
	upTo(game, 10)
	t.eq(box.x, 0.7)
	t.eq(whole.x, 100)
	t.eq(h.done, true)
	t.eq(h.cancelled, false)
	upTo(game, 12)
	t.eq(box.x, 0.7)
	t.eq(game:current().tweens:count(), 0)
end)

t.test("eases: values at known ticks", function()
	local boxes: { [string]: { x: number } } = {}
	local names = { "outQuad", "inQuad", "inOutQuad", "inOutCubic", "outBounce", "inSine", "outExpo" }
	local game = make(function(sc: any)
		for _, name in names do
			local b = { x = 0 }
			boxes[name] = b
			sc.tweens:to(b, { ticks = 10 }, { x = 100 }, { ease = name })
		end
	end)
	upTo(game, 2)
	t.near(boxes.inOutQuad.x, 8, 1e-9)
	upTo(game, 5)
	t.near(boxes.outQuad.x, 75, 1e-9)
	t.near(boxes.inQuad.x, 25, 1e-9)
	t.near(boxes.inOutCubic.x, 50, 1e-9)
	t.near(boxes.outBounce.x, 76.5625, 1e-9)
	t.near(boxes.inSine.x, 100 * (1 - math.cos(math.pi / 4)), 1e-9)
	t.near(boxes.outExpo.x, 96.875, 1e-9)
end)

t.test("every ease starts and ends exactly on its endpoints", function()
	local boxes: { [string]: { v: number } } = {}
	local count = 0
	local game = make(function(sc: any)
		for name in tween.eases do
			local b = { v = 0.1 }
			boxes[name] = b
			sc.tweens:to(b, { ticks = 7 }, { v = 0.7 }, { ease = name })
			count += 1
		end
	end)
	upTo(game, 0)
	t.eq(count, 31)
	for name, b in boxes do
		t.eq(b.v, 0.1, name)
		t.near(tween.eases[name](0), 0, 1e-9, name)
		t.near(tween.eases[name](1), 1, 1e-9, name)
	end
	upTo(game, 7)
	for name, b in boxes do
		t.eq(b.v, 0.7, name)
	end
	t.errors(function()
		game.tweens:to({ x = 0 }, 1, { x = 1 }, { ease = "outQaud" })
	end, "outQuad")
end)

t.test("delay: fields untouched until the start, then tweened from the value at the start", function()
	local box = { x = 0 }
	local h: any
	local game = make(function(sc: any)
		h = sc.tweens:to(box, { ticks = 10 }, { x = 100 }, { delay = { ticks = 5 } })
	end)
	upTo(game, 4)
	t.eq(box.x, 0)
	box.x = 20
	upTo(game, 5)
	t.eq(box.x, 20)
	upTo(game, 10)
	t.near(box.x, 60)
	upTo(game, 14)
	t.eq(h.done, false)
	upTo(game, 15)
	t.eq(box.x, 100)
	t.eq(h.done, true)
end)

local function trace(game: any, box: { x: number }, last: number): { number }
	local out = {}
	for n = 0, last do
		upTo(game, n)
		table.insert(out, box.x)
	end
	return out
end

t.test("yoyo plays there and back, onDone once at the end", function()
	local box = { x = 0 }
	local done = 0
	local h: any
	local game = make(function(sc: any)
		h = sc.tweens:to(box, { ticks = 4 }, { x = 100 }, {
			yoyo = true,
			onDone = function()
				done += 1
			end,
		})
	end)
	t.eq(trace(game, box, 7), { 0, 25, 50, 75, 100, 75, 50, 25 })
	t.eq(h.done, false)
	upTo(game, 8)
	t.eq(box.x, 0)
	t.eq(h.done, true)
	t.eq(done, 1)
	upTo(game, 12)
	t.eq(done, 1)
end)

t.test("loop counts plays; loop = true runs forever", function()
	local box = { x = 0 }
	local ping = { x = 0 }
	local done = 0
	local h: any
	local forever: any
	local game = make(function(sc: any)
		h = sc.tweens:to(box, { ticks = 4 }, { x = 100 }, {
			loop = 2,
			onDone = function()
				done += 1
			end,
		})
		forever = sc.tweens:to(ping, { ticks = 4 }, { x = 100 }, { loop = true, yoyo = true })
	end)
	t.eq(trace(game, box, 7), { 0, 25, 50, 75, 0, 25, 50, 75 })
	t.eq(done, 0)
	upTo(game, 8)
	t.eq(box.x, 100)
	t.eq(h.done, true)
	t.eq(done, 1)
	upTo(game, 100)
	t.eq(ping.x, 100)
	upTo(game, 102)
	t.eq(ping.x, 50)
	t.eq(forever.done, false)
	t.eq(game:current().tweens:count(), 1)
	t.errors(function()
		game.tweens:to({ x = 0 }, { ticks = 0 }, { x = 1 }, { loop = true })
	end, "at least one tick")
	t.errors(function()
		game.tweens:to({ x = 0 }, 1, { x = 1 }, { loop = 0 })
	end, "loop")
end)

t.test("cancel leaves fields where they are and skips onDone; cancelAll(target)", function()
	local box = { x = 0, y = 0 }
	local other = { x = 0 }
	local called = false
	local h: any
	local oh: any
	local game = make(function(sc: any)
		h = sc.tweens:to(box, { ticks = 10 }, { x = 100 }, {
			onDone = function()
				called = true
			end,
		})
		sc.tweens:to(box, { ticks = 10 }, { y = 100 })
		oh = sc.tweens:to(other, { ticks = 10 }, { x = 100 })
	end)
	upTo(game, 5)
	h:cancel()
	t.eq(h.done, true)
	t.eq(h.cancelled, true)
	local tweens = game:current().tweens
	t.eq(tweens:cancelAll(box), 1) -- only the y tween is still running on box
	t.eq(tweens:count(box), 0)
	upTo(game, 15)
	t.eq(box.x, 50)
	t.eq(box.y, 50)
	t.eq(called, false)
	t.eq(other.x, 100)
	t.eq(oh.done, true)
end)

t.test("onDone runs in creation order, after timers due the same step, with final values set", function()
	local log: { string } = {}
	local a = { x = 0 }
	local game = make(function(sc: any)
		sc.tweens:to(a, { ticks = 5 }, { x = 100 }, {
			onDone = function()
				table.insert(log, `A x={a.x}`)
			end,
		})
		sc.tweens:to({ x = 0 }, { ticks = 3 }, { x = 1 }, {
			onDone = function()
				table.insert(log, `B@{sc.ticks}`)
			end,
		})
		sc.timers:after({ ticks = 5 }, function()
			table.insert(log, "scene timer")
		end)
		sc.tweens:to({ x = 0 }, { ticks = 5 }, { x = 1 }, {
			onDone = function()
				table.insert(log, "C")
			end,
		})
		sc.game.timers:after({ ticks = 5 }, function()
			table.insert(log, "game timer")
		end)
	end)
	upTo(game, 4)
	t.eq(log, { "B@3" })
	upTo(game, 5)
	t.eq(log, { "B@3", "game timer", "scene timer", "A x=100", "C" })
end)

t.test("timers: after once in its due step, every with count, false stops, after(0) waits a step", function()
	local log: { string } = {}
	local e: any
	local f: any
	local game = make(function(sc: any)
		sc.timers:after({ ticks = 3 }, function()
			table.insert(log, `a@{sc.ticks}`)
		end)
		e = sc.timers:every({ ticks = 2 }, function()
			table.insert(log, `e@{sc.ticks}`)
		end, { count = 3 })
		f = sc.timers:every({ ticks = 4 }, function(h: any): boolean?
			table.insert(log, `f@{sc.ticks}`)
			return if h.fired == 2 then false else nil
		end)
		sc.timers:after(0, function()
			table.insert(log, `z@{sc.ticks}`)
		end)
	end)
	upTo(game, 20)
	t.eq(log, { "z@1", "e@2", "a@3", "e@4", "f@4", "e@6", "f@8" })
	t.eq(e.fired, 3)
	t.eq(e.done, true)
	t.eq(e.cancelled, false)
	t.eq(f.fired, 2)
	t.eq(f.done, true)
	t.eq(game:current().timers:count(), 0)
end)

t.test("timers count from the step that made them; same-step timers run in creation order", function()
	local log: { string } = {}
	local game = make(function(sc: any)
		for _, name in { "c", "a", "b" } do
			sc.timers:after({ ticks = 6 }, function()
				table.insert(log, `{name}@{sc.ticks}`)
				if name == "c" then
					sc.timers:after({ ticks = 0 }, function()
						table.insert(log, `next@{sc.ticks}`)
					end)
				end
			end)
		end
	end, 60, function(sc: any)
		if sc.ticks == 4 then
			sc.timers:after({ ticks = 2 }, function()
				table.insert(log, `late@{sc.ticks}`)
			end)
		end
	end)
	upTo(game, 5)
	t.eq(log, {})
	upTo(game, 6)
	t.eq(log, { "c@6", "a@6", "b@6", "late@6" })
	upTo(game, 10)
	t.eq(log, { "c@6", "a@6", "b@6", "late@6", "next@7" })
end)

t.test("cancelling timers", function()
	local log: { string } = {}
	local h1: any
	local h2: any
	local game = make(function(sc: any)
		h1 = sc.timers:after({ ticks = 2 }, function()
			table.insert(log, "h1")
		end)
		h2 = sc.timers:every({ ticks = 1 }, function()
			table.insert(log, "h2")
		end)
		sc.timers:after({ ticks = 3 }, function()
			table.insert(log, "h3")
		end)
		sc.timers:after({ ticks = 4 }, function()
			table.insert(log, "h4")
		end)
	end)
	upTo(game, 1)
	t.eq(log, { "h2" })
	local timers = game:current().timers
	timers:cancel(h1)
	h2:cancel()
	timers:cancel(nil)
	t.eq(h1.cancelled, true)
	t.eq(timers:cancelAll(), 2)
	upTo(game, 10)
	t.eq(log, { "h2" })
	t.eq(timers:count(), 0)
end)

t.test("scene exit clears the scene's tweens and timers; game-level ones keep running", function()
	local log: { string } = {}
	local box = { x = 0 }
	local hudState = { alpha = 0 }
	local sh: any
	local st: any
	local game = make(function(sc: any)
		st = sc.timers:after({ ticks = 10 }, function()
			table.insert(log, "scene")
		end)
		sh = sc.tweens:to(box, { ticks = 10 }, { x = 100 })
		sc.game.timers:after({ ticks = 6 }, function()
			table.insert(log, "game")
		end)
		sc.game.tweens:to(hudState, { ticks = 8 }, { alpha = 1 })
	end)
	upTo(game, 2)
	local first = game:current()
	t.truthy(first.tweens ~= game.tweens)
	t.eq(first.game.tweens, game.tweens)
	game:go("other")
	upTo(game, 20)
	t.eq(game:current().name, "other")
	t.eq(log, { "game" })
	t.eq(box.x, 20)
	t.eq(sh.done, true)
	t.eq(sh.cancelled, true)
	t.eq(st.done, true)
	t.eq(st.cancelled, true)
	t.eq(hudState.alpha, 1)
	t.eq(game:current().tweens:count(), 0)
	t.truthy(game:current().tweens ~= first.tweens)
end)

t.test("a tween on a removed entity stops quietly", function()
	local called = false
	local e: any
	local h: any
	local game = make(function(sc: any)
		e = sc:spawn("box", { x = 0 })
		h = sc.tweens:to(e, { ticks = 10 }, { x = 100 }, {
			onDone = function()
				called = true
			end,
		})
	end)
	upTo(game, 3)
	t.near(e.x, 30)
	e:remove()
	upTo(game, 12)
	t.near(e.x, 30)
	t.eq(h.done, true)
	t.eq(h.cancelled, true)
	t.eq(called, false)
	t.eq(game:current().tweens:count(), 0)
end)

t.test("sequence runs tweens, waits and functions back to back", function()
	local log: { string } = {}
	local box = { x = 0, y = 0 }
	local seq: any
	local stopped = { x = 0 }
	local seq2: any
	local game = make(function(sc: any)
		seq = sc.tweens:sequence({
			{ box, { ticks = 2 }, { x = 10 } },
			{ ticks = 2 },
			function()
				table.insert(log, `fn@{sc.ticks}`)
			end,
			{ box, { ticks = 2 }, { y = 10 } },
		}, {
			onDone = function()
				table.insert(log, `done@{sc.ticks}`)
			end,
		})
		seq2 = sc.tweens:sequence({
			{ stopped, { ticks = 2 }, { x = 10 } },
			{ stopped, { ticks = 2 }, { x = 0 } },
		})
	end)
	upTo(game, 1)
	t.near(box.x, 5)
	t.near(stopped.x, 5)
	seq2:cancel()
	upTo(game, 2)
	t.eq(box.x, 10)
	upTo(game, 4)
	t.eq(log, { "fn@4" })
	t.eq(box.y, 0)
	upTo(game, 5)
	t.near(box.y, 5)
	t.eq(box.x, 10)
	t.eq(seq.done, false)
	upTo(game, 6)
	t.eq(box.y, 10)
	t.eq(log, { "fn@4", "done@6" })
	t.eq(seq.done, true)
	t.eq(seq2.done, true)
	t.eq(seq2.cancelled, true)
	t.near(stopped.x, 5)
	t.errors(function()
		game.tweens:sequence({ "nope" })
	end, "step 1")
end)

t.test("snapshot lists running tweens and timers with remaining ticks, no functions", function()
	local e: any
	local game = make(function(sc: any)
		e = sc:spawn("box", { x = 0 })
		sc.tweens:to(e, { ticks = 10 }, { x = 100 }, { ease = "outQuad" })
		sc.timers:after({ ticks = 8 }, function() end)
		sc.timers:every({ ticks = 3 }, function() end, { count = 2 })
		sc.game.tweens:to({ alpha = 0 }, { ticks = 20 }, { alpha = 1 }, { loop = true })
	end)
	local run = plunge.headless(game)
	run:steps(4)
	t.eq(run:snapshot().features.tweens, {
		game = {
			tweens = {
				{
					to = { alpha = 1 },
					from = { alpha = 0 },
					ease = "linear",
					duration = 20,
					start = 0,
					started = true,
					remaining = 16,
					forever = true,
				},
			},
			timers = {},
		},
		scenes = {
			{
				scene = "play",
				tweens = {
					{
						target = e.id,
						to = { x = 100 },
						from = { x = 0 },
						ease = "outQuad",
						duration = 10,
						start = 0,
						started = true,
						plays = 1,
						remaining = 6,
					},
				},
				timers = { { remaining = 4 }, { remaining = 2, every = 3, left = 1 } },
			},
		},
	})
end)

t.test("restart clears game-level tweens and timers; the start scene enters with fresh ones", function()
	local log: { string } = {}
	local hudState = { alpha = 0 }
	local gt: any
	local gw: any
	local firstScene: any
	local game = make(function(sc: any)
		table.insert(log, "enter")
		sc.timers:after({ ticks = 5 }, function()
			table.insert(log, "scene timer")
		end)
		if gt == nil then
			firstScene = sc
			gt = sc.game.timers:after({ ticks = 5 }, function()
				table.insert(log, "game timer")
			end)
			gw = sc.game.tweens:to(hudState, { ticks = 10 }, { alpha = 1 })
		end
	end)
	upTo(game, 2)
	game:restart()
	t.eq(game.tweens:count(), 0)
	t.eq(game.timers:count(), 0)
	t.eq(gt.cancelled, true)
	t.eq(gw.cancelled, true)
	t.eq(firstScene.timers:count(), 0)
	upTo(game, 8)
	t.eq(log, { "enter", "enter", "scene timer" })
	t.near(hudState.alpha, 0.2)
end)

-- A game whose scene bobs entities with tweens that game:restore brings back (entity targets, no
-- callbacks). With `log`, also timers and tweens that restore drops; restored() re-creates a timer.
local function restorable(log: { string }?): any
	local game = plunge.game()
	local s = game:scene("play")
	function s.enter(self: any)
		local a = self:spawn("a", { x = 0, y = 0 })
		local b = self:spawn("b", { x = 10 })
		self.tweens:to(a, { ticks = 6 }, { y = 12 }, { ease = "inOutSine", yoyo = true, loop = true })
		self.tweens:to(b, { ticks = 4 }, { x = 30 }, { ease = "outBack", loop = 3 })
		self.game.tweens:to(a, { ticks = 8 }, { x = 40 }, { delay = { ticks = 7 } })
		if log ~= nil then
			local out: { string } = log
			self.tweens:to(b, { ticks = 30 }, { y = 99 }, {
				onDone = function()
					table.insert(out, "onDone")
				end,
			})
			self.tweens:to({ v = 0 }, { ticks = 30 }, { v = 1 })
			self.timers:every({ ticks = 2 }, function()
				table.insert(out, "every")
			end)
		end
	end
	if log ~= nil then
		local out: { string } = log
		function s.restored(self: any, _state: any)
			self.timers:after({ ticks = 1 }, function()
				table.insert(out, `again@{self.ticks}`)
			end)
		end
	end
	return game
end

t.test("restore brings back entity tweens exactly; stepping both stays identical", function()
	local game = restorable(nil)
	upTo(game, 4)
	local snap = game:snapshot()
	local copy = restorable(nil)
	copy:restore(snap)
	t.eq(copy:snapshot(), snap)
	t.eq(#snap.features.tweens.scenes[1].tweens, 2)
	t.eq(#snap.features.tweens.game.tweens, 1)
	for _ = 1, 20 do
		game:step()
		copy:step()
		t.eq(copy:snapshot(), game:snapshot())
	end
end)

t.test("restore drops timers and tweens with callbacks or plain-table targets; restored() re-creates", function()
	local before: { string } = {}
	local game = restorable(before)
	upTo(game, 4)
	t.eq(before, { "every", "every" })
	local after: { string } = {}
	local copy = restorable(after)
	copy:restore(game:snapshot())
	local sc = copy:current()
	t.eq(sc.tweens:count(), 2)
	t.eq(sc.timers:count(), 1)
	upTo(copy, 40)
	t.eq(after, { "again@6" })
	t.eq(sc.tweens:count(), 1) -- the forever bob
end)

t.test("bad arguments name the problem", function()
	local game = plunge.game()
	t.errors(function()
		game.tweens:to({ x = 0 }, 1, { alpha = 1 })
	end, "target.alpha is nil")
	t.errors(function()
		game.tweens:to({ x = 0 }, 1, { x = 1 }, { eas = "linear" })
	end, 'unknown option "eas"')
	t.errors(function()
		game.tweens:to(nil, 1, { x = 1 })
	end, "target table")
	t.errors(function()
		game.timers:after(1, nil :: any)
	end, "needs a function")
	t.errors(function()
		game.timers:every(1, function() end, { count = 0 })
	end, "count")
end)

t.done()
