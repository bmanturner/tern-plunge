--!strict
-- Plunge Dungeon: what every scene shares. The rooms of a run, settings (CRT, volumes) applied from the
-- save, menu helpers that survive a hot reload, and time formatting.

local M = {}

-- One game's run bookkeeping, outside the simulation state on purpose: `rec` is the live recording of
-- the current run (plunge.record), `last` the finished run's recording data and result, which the
-- win / game-over screens offer as "Watch replay". Neither is plain scene data (a recording holds the
-- start snapshot), so snapshots and replay hashes never carry them.
export type Session = {
	rec: any,
	last: any,
	viewer: boolean, -- the replay viewer's game: it never records
}

export type Room = {
	map: string,
	title: string,
	ambient: number, -- darkness where no light reaches (lighting feature); 0 = a lit room
}

M.ROOMS = {
	{ map = "dg_room1", title = "Entry Hall", ambient = 0 },
	{ map = "dg_room2", title = "The Crypt", ambient = 0.9 },
	{ map = "dg_room3", title = "The Vault", ambient = 0.8 },
} :: { Room }

M.MAX_HP = 6 -- half hearts: three heart icons
M.TOTAL_COINS = 25 -- coins placed in the three maps

M.SAVE_DEFAULTS = {
	crt = true,
	music = 0.7,
	sfx = 0.9,
	bestTicks = 0, -- fastest win in fixed steps (0 = none yet)
	bestCoins = 0, -- most coins carried out
	runs = 0,
	wins = 0,
}

-- m:ss.t from fixed steps.
function M.formatTime(ticks: number, rate: number): string
	local tenths = math.floor(ticks * 10 / rate)
	return string.format("%d:%02d.%d", tenths // 600, (tenths // 10) % 60, tenths % 10)
end

-- Two-digit counters like the approved mock (×07).
function M.count(n: number): string
	return string.format("×%02d", n)
end

-- Applies the saved settings: the CRT look on the game-wide post effects, music and effect volumes.
function M.applySettings(game: any, save: any)
	game.post:preset("crt", save.crt ~= false)
	game.audio:volume("music", tonumber(save.music) or M.SAVE_DEFAULTS.music)
	game.audio:volume("sfx", tonumber(save.sfx) or M.SAVE_DEFAULTS.sfx)
end

function M.settingsItems(save: any): { any }
	return {
		{ id = "crt", text = "CRT filter", toggle = true, value = save.crt ~= false },
		{ id = "music", text = "Music", slider = true, value = tonumber(save.music) or M.SAVE_DEFAULTS.music },
		{ id = "sfx", text = "Effects", slider = true, value = tonumber(save.sfx) or M.SAVE_DEFAULTS.sfx },
		{ id = "back", text = "Back" },
	}
end

-- Makes menu `key` (scene:menu) and, after a hot reload, puts its selection and values back from the
-- plain copy the snapshot kept in the scene field (menus carry functions, so they are rebuilt).
function M.menu(scene: any, key: string, opts: { [string]: any }, saved: any): any
	local m = scene:menu(key, opts)
	if type(saved) == "table" then
		if type(saved.items) == "table" then
			for _, old in saved.items do
				local item = if type(old) == "table" and type(old.id) == "string" then m:item(old.id) else nil
				if item ~= nil and (item.toggle or item.slider) and old.value ~= nil then
					m:set(old.id, old.value)
				end
			end
		end
		if type(saved.index) == "number" and m.items[saved.index] ~= nil then
			m.index = saved.index
		end
		if saved.visible == false then
			m:hide()
		end
	end
	return m
end

-- Menu sounds: a move when the selection changed since the last step, ok/back for choices.
function M.menuSounds(scene: any, m: any, field: string)
	local sel = m:selected()
	if scene[field] ~= nil and scene[field] ~= sel then
		scene.audio:play("menu_move")
	end
	scene[field] = sel
	if #m:changed() > 0 then
		scene.audio:play("toggle")
	end
end

return M
