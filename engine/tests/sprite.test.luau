--!strict
local t = require("./testkit")
local plunge = require("../src/plunge")
require("../src/assets")
require("../src/sprite")

-- A 64×40 sheet of 8×8 tiles with spacing 1 and margin 2: 6 columns, 4 rows.
local function heroAtlas(): any
	return {
		format = "plunge-atlas",
		version = 1,
		image = "sheet",
		imageWidth = 64,
		imageHeight = 40,
		tileWidth = 8,
		tileHeight = 8,
		spacing = 1,
		margin = 2,
		columns = 6,
		count = 24,
		frames = {
			idle = 1,
			run1 = 2,
			run2 = 3,
			run3 = 4,
			big = { x = 40, y = 20, w = 16, h = 12 },
			odd = { x = 30, y = 30, w = 7, h = 5 },
		},
		animations = {
			run = { frames = { "run1", "run2", "run3" }, fps = 8, loop = true },
			die = { frames = { 5, 6 }, fps = 10, loop = false },
			still = { frames = { "idle" }, fps = 1 },
		},
		tints = { flash = "sheet_white", red = "sheet_red" },
	}
end

-- A game with an atlas "hero", entered into an empty scene (one step run).
local function start(): (any, any)
	local game = plunge.game()
	game.assets:add("atlas", "hero", heroAtlas())
	game:scene("level")
	local run = plunge.headless(game)
	run:steps(1)
	return run, run:scene()
end

local function items(run: any): { any }
	return run:frame().layers[1].items
end

local function clip(x: number, y: number, w: number, h: number, ix: number, iy: number, token: string?): { any }
	return { "clip", x, y, w, h, { { "image", ix, iy, 64, 40, token or "sheet" } } }
end

t.test("grid frames: clip around the offset sheet, centered, integer-snapped", function()
	local run, sc = start()
	local e = sc:spawn("hero", { x = 100.4, y = 50.6, sprite = "hero/idle" })
	-- grid 1 is at (2, 2); anchor (4, 4); position snaps to (100, 51)
	t.eq(items(run)[1], clip(96, 47, 8, 8, 94, 45))
	e:setFrame(8) -- column 1, row 1: (2 + 9, 2 + 9)
	t.eq(items(run)[1], clip(96, 47, 8, 8, 85, 36))
	t.eq(e.sprite.frame, 8)
	sc:spawn("hero", { x = 50, y = 50, sprite = "hero/5" }) -- grid 5 by number: (2 + 4·9, 2)
	t.eq(items(run)[2], clip(46, 46, 8, 8, 8, 44))
end)

t.test("named rect frames and anchors", function()
	local run, sc = start()
	sc:spawn("a", { x = 100, y = 50, sprite = "hero/big" })
	sc:spawn("b", { x = 50, y = 50, sprite = "hero/odd" }) -- 7×5: anchor (3, 2)
	sc:spawn("c", { x = 10, y = 20, sprite = { atlas = "hero", frame = "idle", ox = 0, oy = 8 } })
	local list = items(run)
	t.eq(list[1], clip(92, 44, 16, 12, 52, 24))
	t.eq(list[2], clip(47, 48, 7, 5, 17, 18))
	t.eq(list[3], clip(10, 12, 8, 8, 8, 10))
end)

t.test("animation timing at 60 Hz: exact frame indices over 30 steps", function()
	local run, sc = start()
	local e = sc:spawn("hero", { sprite = "hero/run" })
	t.eq(e.sprite.index, 1)
	t.eq(e.sprite.ticks, 0)
	-- fps 8 at 60 steps/s: 7.5 steps per frame, counted from the play
	local expected = {}
	for _ = 1, 7 do
		table.insert(expected, 1)
	end
	for _ = 1, 7 do
		table.insert(expected, 2)
	end
	for _ = 1, 8 do
		table.insert(expected, 3)
	end
	for _ = 1, 7 do
		table.insert(expected, 1)
	end
	table.insert(expected, 2)
	local got = {}
	for _ = 1, 30 do
		run:steps(1)
		table.insert(got, e.sprite.index)
	end
	t.eq(got, expected)
	t.eq(e.sprite.ticks, 30)
	t.eq(e.sprite.frame, "run2")
	t.eq(e.sprite.finished, false)
	-- the drawn frame follows: run2 is grid 3 at (2 + 2·9, 2)
	t.eq(items(run)[1], clip(-4, -4, 8, 8, -24, -6))
end)

t.test("loop keeps cycling, hold stops on the last frame and ends once", function()
	local run, sc = start()
	local looping = sc:spawn("hero", { sprite = "hero/run" })
	local ended: { any } = {}
	local holding = sc:spawn("hero", {
		sprite = {
			atlas = "hero",
			anim = "die",
			onEnd = function(e: any, anim: string)
				table.insert(ended, { e.id, anim })
			end,
		},
	})
	t.eq(holding.sprite.mode, "hold")
	t.eq(looping.sprite.mode, "loop")
	-- fps 10: 6 steps per frame
	run:steps(5)
	t.eq(holding.sprite.index, 1)
	t.eq(holding.sprite.frame, 5)
	run:steps(1)
	t.eq(holding.sprite.index, 2)
	t.eq(holding.sprite.frame, 6)
	run:steps(5)
	t.eq(holding.sprite.finished, false)
	t.eq(#ended, 0)
	run:steps(1) -- 12 steps: both frames have shown for their time
	t.eq(holding.sprite.finished, true)
	t.eq(holding.sprite.index, 2)
	t.eq(ended, { { holding.id, "die" } })
	run:steps(48)
	t.eq(#ended, 1)
	t.eq(holding.sprite.ticks, 12)
	t.eq(holding.sprite.index, 2)
	-- 60 steps of run: floor(60·8/60) = 8 → 8 % 3 + 1
	t.eq(looping.sprite.index, 3)
	t.eq(looping.sprite.finished, false)
end)

t.test("ping-pong and speed", function()
	local run, sc = start()
	local e = sc:spawn("hero", { sprite = "hero/run" })
	e:play("run", { mode = "pingpong", restart = true })
	local at: { [number]: number } = {}
	for n = 1, 38 do
		run:steps(1)
		at[n] = e.sprite.index
	end
	t.eq({ at[7], at[8], at[15], at[23], at[30], at[38] }, { 1, 2, 3, 2, 1, 2 })
	local fast = sc:spawn("hero", { sprite = { atlas = "hero", anim = "run", speed = 2 } })
	run:steps(4) -- ticks 8 → floor(8·8/60) = 1
	t.eq(fast.sprite.ticks, 8)
	t.eq(fast.sprite.index, 2)
	t.errors(function()
		e:play("run", { mode = "bounce", restart = true })
	end, "pingpong")
end)

t.test("play and restart semantics", function()
	local run, sc = start()
	local e = sc:spawn("hero", { sprite = "hero/run" })
	run:steps(10)
	t.eq(e.sprite.ticks, 10)
	e:play("run") -- already playing: nothing changes
	t.eq(e.sprite.ticks, 10)
	t.eq(e.sprite.index, 2)
	e:play("run", { restart = true })
	t.eq(e.sprite.ticks, 0)
	t.eq(e.sprite.index, 1)
	t.eq(e.sprite.frame, "run1")
	e:play("hero/die")
	t.eq(e.sprite.anim, "die")
	t.eq(e.sprite.frame, 5)
	t.eq(e.sprite.mode, "hold")
	run:steps(12)
	t.eq(e.sprite.finished, true)
	e:play("die") -- finished and not restarted: stays finished
	t.eq(e.sprite.finished, true)
	e:play("die", { restart = true })
	t.eq(e.sprite.finished, false)
	t.eq(e.sprite.index, 1)
	e:setFrame("big")
	t.eq(e.sprite.anim, nil)
	t.eq(e.sprite.frame, "big")
	run:steps(3)
	t.eq(e.sprite.frame, "big")
	t.errors(function()
		e:play("fly")
	end, "die, run, still")
	t.errors(function()
		e:setFrame("nope")
	end, "frames: big, idle, odd")
end)

t.test("flip, rotation and scale use a transform around the clip", function()
	local run, sc = start()
	local e = sc:spawn("hero", { x = 100, y = 50, sprite = { atlas = "hero", frame = "big", ox = 0, oy = 0, flipX = true } })
	local inner = clip(0, 0, 16, 12, -40, -20)
	-- mirrored in place: the frame still covers x 100..116
	t.eq(items(run)[1], { "transform", { -1, 0, 0, 1, 116, 50 }, { inner } })
	e:flip(nil, true)
	t.eq(e.sprite.flipX, true)
	t.eq(items(run)[1], { "transform", { -1, 0, 0, -1, 116, 62 }, { inner } })
	e:flip(false, false)
	t.eq(items(run)[1], clip(100, 50, 16, 12, 60, 30))

	local r = sc:spawn("hero", { x = 100, y = 50, rotation = math.pi / 2, sprite = "hero/idle" })
	local item = items(run)[2]
	t.eq(item[1], "transform")
	local m = item[2]
	t.near(m[1], 0)
	t.near(m[2], 1)
	t.near(m[3], -1)
	t.near(m[4], 0)
	t.eq({ m[5], m[6] }, { 100, 50 })
	t.eq(item[3][1], clip(-4, -4, 8, 8, -6, -6))
	r.rotation = 0
	r.sx, r.sy = 2, 3
	t.eq(items(run)[2], { "transform", { 2, 0, 0, 3, 100, 50 }, { clip(-4, -4, 8, 8, -6, -6) } })
end)

t.test("tint switches the image token; timed tints return to the previous one", function()
	local run, sc = start()
	local e = sc:spawn("hero", { x = 100, y = 50, sprite = { atlas = "hero", frame = "idle", tint = "red" } })
	t.eq(items(run)[1], clip(96, 46, 8, 8, 94, 44, "sheet_red"))
	e:setTint("flash")
	t.eq(items(run)[1][6][1][6], "sheet_white")
	e:setTint(nil)
	t.eq(items(run)[1][6][1][6], "sheet")
	e:setTint("red")
	e:setTint("flash", 3)
	t.eq(e.sprite.tint, "flash")
	run:steps(3)
	t.eq(e.sprite.tint, "flash")
	run:steps(1)
	t.eq(e.sprite.tint, "red")
	t.eq(items(run)[1][6][1][6], "sheet_red")
	t.errors(function()
		e:setTint("blue")
	end, "tints: flash, red")
	t.errors(function()
		sc:spawn("hero", { sprite = { atlas = "hero", frame = "idle", tint = "green" } })
	end, "no tint green")
end)

t.test("snapshot holds the sprite state as plain fields", function()
	local run, sc = start()
	local e = sc:spawn("hero", {
		sprite = { atlas = "hero", anim = "run", onEnd = function() end },
	})
	run:steps(8)
	local found: any = nil
	for _, s in run:snapshot().entities do
		if s.id == e.id then
			found = s
		end
	end
	t.eq(found.sprite, {
		atlas = "hero",
		anim = "run",
		mode = "loop",
		frame = "run2",
		index = 2,
		ticks = 8,
		finished = false,
		flipX = false,
		flipY = false,
		speed = 1,
	})
end)

t.test("entities without sprites are unaffected; drawing keeps spawn order", function()
	local run, sc = start()
	local a = sc:spawn("hero", { x = 20, y = 20, sprite = "hero/idle" })
	local box = sc:spawn("box", { x = 10, y = 10, rect = { w = 4, h = 4, fill = "#fff" } })
	local plain = sc:spawn("plain", { x = 5 })
	run:steps(5)
	t.eq(box.sprite, nil)
	t.eq(box.draw, nil)
	t.eq(plain._sprite, nil)
	local list = items(run)
	t.eq(#list, 2)
	t.eq(list[1][1], "clip")
	t.eq(list[2][1], "rect")
	t.errors(function()
		plain:flip(true)
	end, "needs a sprite")
	plain:play("hero/run")
	t.eq(plain.sprite.anim, "run")
	t.eq(#items(run), 3)
	a.visible = false
	t.eq(#items(run), 2)
end)

t.test("bad sprite values explain themselves", function()
	local _, sc = start()
	t.errors(function()
		sc:spawn("hero", { sprite = "idle" })
	end, "needs an atlas")
	t.errors(function()
		sc:spawn("hero", { sprite = "hero/fly" })
	end, "animations: die, run, still; frames: big, idle, odd, run1, run2, run3")
	t.errors(function()
		sc:spawn("hero", { sprite = { atlas = "hero", anim = "idle" } })
	end, "no animation idle")
	t.errors(function()
		sc:spawn("hero", { sprite = { atlas = "hero" } })
	end, "anim= or frame=")
end)

t.test("steady frames reuse the same item tables", function()
	local run, sc = start()
	sc:spawn("still", { x = 30, y = 30, sprite = "hero/idle" })
	sc:spawn("anim", { x = 60, y = 30, sprite = "hero/run" })
	sc:spawn("flipped", { x = 90, y = 30, sprite = { atlas = "hero", frame = "idle", flipX = true } })
	local first = items(run)
	local a, b, c = first[1], first[2], first[3]
	local img = a[6][1]
	run:steps(20)
	local again = items(run)
	t.truthy(again[1] == a and again[1][6][1] == img, "still sprite reuses its clip and image")
	t.truthy(again[2] == b, "animated sprite reuses its clip")
	t.truthy(again[3] == c and again[3][2] == c[2], "flipped sprite reuses its transform and matrix")
	t.eq(again[2], clip(56, 26, 8, 8, 27, 24)) -- run3 (grid 4 at (29, 2)) after 20 steps
end)

-- A game whose scene leaves sprites in many states: mid-loop, ping-pong, finished hold, flipped,
-- rotated, still, tinted and a timed tint still running.
local function restorable(): any
	local game = plunge.game()
	game.assets:add("atlas", "hero", heroAtlas())
	local level = game:scene("level")
	function level.enter(self: any)
		self:spawn("runner", { x = 10, y = 10, sprite = "hero/run" })
		self:spawn("bouncer", { x = 20, y = 10, sprite = { atlas = "hero", anim = "run", mode = "pingpong", speed = 0.5 } })
		self:spawn("dier", { x = 30, y = 10, sprite = "hero/die" })
		self:spawn("flipped", { x = 40, y = 10, rotation = 0.5, sprite = { atlas = "hero", frame = "big", flipX = true, ox = 0 } })
		self:spawn("still", { x = 50, y = 10, sprite = { atlas = "hero", frame = 8, tint = "red" } })
		self.hit = self:spawn("hit", { x = 60, y = 10, sprite = { atlas = "hero", anim = "run", tint = "red" } })
	end
	function level.step(self: any, _dt: number)
		if self.ticks == 25 then
			self.hit:setTint("flash", 10)
			self.hit:flip(nil, true)
		end
	end
	return game
end

t.test("restore: a snapshot rebuilds the exact sprite state, and both games step identically", function()
	local a = restorable()
	local runA = plunge.headless(a)
	runA:steps(30)
	local snap = a:snapshot()
	local hit = a._stack[1].hit
	t.eq(hit.sprite.tint, "flash")
	t.eq(hit.sprite.tintAfter, "red")

	local b = restorable()
	b:restore(snap)
	t.eq(b:snapshot(), snap)
	local runB = plunge.headless(b)
	t.eq(runB:frame().layers, runA:frame().layers)
	for _ = 1, 3 do
		runA:steps(7)
		runB:steps(7)
		t.eq(b:snapshot(), a:snapshot())
		t.eq(runB:frame().layers, runA:frame().layers)
	end
	t.eq(b._stack[1].hit.sprite.tint, "red") -- the timed flash ended in both
	t.eq(b._stack[1]:first("dier").sprite.finished, true)
end)

t.done()
