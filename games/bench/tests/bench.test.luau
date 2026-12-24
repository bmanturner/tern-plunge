--!strict
local t = require("../../../engine/tests/testkit")
local plunge = require("../../../engine/src/plunge")
local game = require("../main")
t.guard(game)

local function spriteItems(run: any): { any }
	for _, layer in run:frame().layers do
		if layer.name == "sprites" then
			return layer.items
		end
	end
	return {}
end

local function key(run: any, k: string)
	run:press(k)
	run:steps(1)
	run:release(k)
	run:steps(1)
end

t.test("the config turns on the adapter's bench counters", function()
	t.eq(game.config.bench, true)
end)

t.test("2 shows 2000 moving sprites as clipped sheet tiles, 1 hides them", function()
	local run = plunge.headless(game, { seed = 1 })
	run:steps(1)
	t.eq(#spriteItems(run), 0)
	key(run, "2")
	local items = spriteItems(run)
	t.eq(#items, 2000)
	local clip = items[1]
	t.eq(clip[1], "clip")
	t.eq({ clip[4], clip[5] }, { 16, 16 })
	local image = clip[6][1]
	t.eq({ image[1], image[4], image[5], image[6] }, { "image", 192, 176, "bench_dungeon" })
	local x, y = clip[2], clip[3]
	local ox, oy = image[2] - clip[2], image[3] - clip[3]
	run:steps(4)
	spriteItems(run)
	t.truthy(clip[2] ~= x or clip[3] ~= y, "the sprite moved")
	t.eq({ image[2] - clip[2], image[3] - clip[3] }, { ox, oy }, "the image keeps its tile offset")
	key(run, "1")
	t.eq(#spriteItems(run), 0)
end)

t.test("sound sends a ping line every step; control keys send bench messages", function()
	local run = plunge.headless(game, { seed = 1 })
	run:steps(1)
	key(run, "1")
	game:drain()
	key(run, "4")
	local pings = 0
	for _, msg in game:drain() do
		if msg.kind == "audio" then
			t.truthy(string.match(msg.line, "^ping %d+$") ~= nil, "a ping line, never play: " .. msg.line)
			pings += 1
		end
	end
	t.eq(pings, 2, "one per step since the press")
	key(run, "1")
	game:drain()
	key(run, "3")
	key(run, "5")
	key(run, "6")
	key(run, "r")
	t.eq(game:drain(), {
		{ kind = "bench", op = "busy", ms = 300 },
		{ kind = "bench", op = "period", ms = 16 },
		{ kind = "bench", op = "period", ms = 8 },
		{ kind = "bench", op = "reset" },
	})
end)

t.done()
