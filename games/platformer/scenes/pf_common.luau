--!strict
-- Plunge Platformer: what every scene shares. The look (320x180 virtual px, Kenney Pixel Platformer,
-- the sky colour of the backgrounds sheet), the run flow between scenes (recording and replays), the
-- player's settings, the backdrop (parallax strips and the level map) and menu sounds.
local plunge = require("../../../engine/src/plunge")

local common = {}

common.LAYERS = { "bg", "world", "fx" }
common.SKY = "#dff6f5" -- tile 0 of tilemap-backgrounds_packed.png
common.HAZE = "#c2e3e8" -- tile 16 (the fill under the cloud-and-tree band)
common.FADE = 0.35 -- seconds of dissolve on every scene switch
common.TILE = 18

-- The run flow, one per game (not part of snapshots: it holds the recording objects themselves).
export type Flow = {
	rec: any, -- the recording of the run being played (plunge.record), nil when none
	last: any, -- the last finished run's recording data, for "Watch replay"
	watching: any, -- the replay being watched (plunge.replay), nil when none
	next: string?, -- where the loading scene goes after the restart that starts a run
}

export type Ctx = { flow: Flow }

export type Settings = { crt: boolean, music: number, sfx: number }

common.DEFAULT_SETTINGS = { crt = true, music = 0.7, sfx = 1 }

-- The saved settings, with defaults for anything missing or malformed.
function common.settings(game: any): Settings
	local d = common.DEFAULT_SETTINGS
	local s = if game.save ~= nil then game.save.settings else nil
	if type(s) ~= "table" then
		return { crt = d.crt, music = d.music, sfx = d.sfx }
	end
	return {
		crt = if type(s.crt) == "boolean" then s.crt else d.crt,
		music = if type(s.music) == "number" then math.clamp(s.music, 0, 1) else d.music,
		sfx = if type(s.sfx) == "number" then math.clamp(s.sfx, 0, 1) else d.sfx,
	}
end

-- Puts settings into effect: the CRT preset on the game-wide post effects, the music and sfx buses.
function common.apply(game: any, s: Settings)
	game.post:preset("crt", s.crt)
	game.audio:volume("music", s.music)
	game.audio:volume("sfx", s.sfx)
end

-- Steps as a clock: "m:ss.t".
function common.clock(ticks: number, rate: number): string
	local tenths = math.floor(ticks * 10 / rate)
	return string.format("%d:%04.1f", tenths // 600, (tenths % 600) / 10)
end

-- The level map as every scene draws it: both tile layers under the entities of "world"; cells outside
-- the map are open (pits fall out of the bottom), Ground is the only collision layer.
function common.map(scene: plunge.Scene): any
	return scene:tilemap("pf_level", {
		layers = { Ground = "world", Decor = "world" },
		collide = { "Ground" },
		solidOutside = false,
	})
end

-- The sky: the clear colour, Kenney's cloud-and-tree band as perspective parallax strips (2.5D, feature
-- 23; far rows scroll slower than near ones) and the haze below it. After a hot reload the planes
-- feature brings the strips back and re-points `scene.sky`.
function common.backdrop(scene: plunge.Scene)
	scene.sky = scene.planes:strips({
		image = "pf_backdrop",
		layer = "bg",
		screen = { 0, 96, 320, 48 },
		near = 0.4,
		far = 0.1,
		bands = 12,
	})
	scene:spawn("haze", { layer = "bg", x = 160, y = 162, rect = { w = 320, h = 36, fill = common.HAZE } })
end

-- Scrolls the strips with the scene's camera (call once per step).
function common.scrollSky(scene: plunge.Scene)
	local strips = scene.sky
	if strips ~= nil then
		local x: number = scene.camera.x
		strips:view(x - 160)
	end
end

-- Menu sounds: a tick when the selection moves, a chime on choosing, a click on toggles and sliders.
function common.menuSounds(scene: plunge.Scene, m: any)
	local sel = m:selected()
	if scene.menuSel ~= nil and sel ~= scene.menuSel then
		scene.audio:play("select")
	end
	scene.menuSel = sel
	if #m:chosen() > 0 then
		scene.audio:play("confirm")
	end
	if #m:changed() > 0 then
		scene.audio:play("toggle", { gap = 4 })
	end
	if m:back() then
		scene.audio:play("back")
	end
end

-- The particle effects (config.particles), all in the "fx" layer above the world.
common.PARTICLES = {
	dust = {
		count = 6,
		life = { 0.2, 0.4 },
		speed = { 12, 40 },
		angle = { 190, 350 },
		gravity = 80,
		drag = 0.3,
		size = { 1, 3 },
		colors = { "#ffffff", "#ece6d6", "#d9cfb6" },
		fade = "shrink",
		layer = "fx",
	},
	sparkle = {
		count = 10,
		life = { 0.25, 0.5 },
		speed = { 20, 60 },
		drag = 0.1,
		size = { 1, 2 },
		colors = { "#fff6a8", "#ffd84a", "#ffffff" },
		fade = "alpha",
		layer = "fx",
	},
	poof = {
		count = 12,
		life = { 0.3, 0.6 },
		speed = { 10, 45 },
		drag = 0.2,
		size = { 2, 4 },
		colors = { "#ffffff", "#dfe9f0", "#c8d8e4" },
		fade = "shrink",
		layer = "fx",
	},
	confetti = {
		count = 40,
		life = { 0.8, 1.4 },
		speed = { 60, 140 },
		angle = { 220, 320 },
		gravity = 220,
		drag = 0.5,
		size = { 2, 3 },
		colors = { "#f4d35e", "#e4533d", "#3fa34d", "#4aa8e8", "#ffffff" },
		fade = "none",
		layer = "fx",
	},
}

return common
