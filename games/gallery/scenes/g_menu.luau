--!strict
-- The gallery menu: one line per page in three columns of nine, opened by its key (the feature's
-- number, 1-9 then a-p) or with the arrows and Enter.
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local menuMod = {}

type Opts = { [string]: any }
local TITLE: Opts = { at = "top", class = "g-title" }
local PER_COLUMN = 9
local COLUMNS = { "left", "center", "right" }

-- Item placements per column: plain and selected.
local ITEM: { Opts } = {}
local ITEM_SEL: { Opts } = {}
for i, at in COLUMNS do
	ITEM[i] = { at = at, class = "g-item" }
	ITEM_SEL[i] = { at = at, class = "g-item g-sel" }
end

function menuMod.define(game: plunge.Game, pages: { kit.Page })
	if #pages == 0 or #pages > PER_COLUMN * #COLUMNS then
		error(`the gallery menu holds 1 to {PER_COLUMN * #COLUMNS} pages, got {#pages}`, 2)
	end
	local labels: { string } = {}
	for i, page in pages do
		labels[i] = `{kit.key(page.feature)} {page.title}`
	end
	local last = 1 -- selection kept across visits

	local menu = game:scene("menu")
	menu.clear = kit.INK

	function menu.enter(self: plunge.Scene)
		self.sel = last
	end

	function menu.step(self: plunge.Scene, _dt: number)
		local input = self.input
		local n = #pages
		local sel: number = self.sel
		if input:pressed("down") then
			sel = sel % n + 1
		elseif input:pressed("up") then
			sel = (sel - 2) % n + 1
		elseif input:pressed("right") then
			sel = math.min(sel + PER_COLUMN, n)
		elseif input:pressed("left") then
			sel = math.max(sel - PER_COLUMN, 1)
		end
		local open = input:pressed("ok")
		for i, page in pages do
			if input:keyPressed(kit.key(page.feature)) then
				sel = i
				open = true
			end
		end
		self.sel = sel
		last = sel
		if open then
			self.game:go(pages[sel].scene)
		end
	end

	function menu.hud(self: plunge.Scene, hud: plunge.Hud)
		hud:text("g-title", "PLUNGE GALLERY", TITLE)
		for i, page in pages do
			local col = (i - 1) // PER_COLUMN + 1
			hud:text(`g-item-{page.feature}`, labels[i], if i == self.sel then ITEM_SEL[col] else ITEM[col])
		end
		hud:text("g-pages", `pages={#pages}/25`, kit.BOTTOM_RIGHT)
		hud:text("g-menu-hint", "key, or arrows + Enter", kit.BOTTOM_LEFT)
	end
end

return menuMod
