--!strict
-- Mock scenes: a 320x180 virtual canvas drawn at a whole-number scale S, with an element HUD on top.
-- The scale lives inside the canvas (a transform item): CSS-scaling a canvas node resamples its
-- raster and blurs the pixels. Key "c" toggles the retro/CRT filter on the game root.
local scenes = require("scenes")

local S = 4 -- 1280x720 in a ~1300x820 pane

local function scaled(items: { any }): { any }
	return { { "transform", { S, 0, 0, S, 0, 0 }, items } }
end

local function icon(ui, key: string, parent: string, idx: number)
	ui.el(key, parent, "div")
	ui.classes(key, "icon")
	local items = {}
	scenes.tile(items, "platformer", idx, 0, 0)
	ui.canvas(key, scaled(items))
end

local platformer = false
local function game_classes(crt: boolean): string
	return "game s" .. S .. (if platformer then " platformer" else " topdown") .. (if crt then " crt" else "")
end

return {
	mount = function(ui, model)
		platformer = string.find(tostring(model.kind), "platformer") ~= nil
		ui.el("root", "", "div")
		ui.classes("root", "root")
		ui.attr("root", "tabindex", "0")
		ui.el("game", "root", "div")
		ui.classes("game", game_classes(false))
		ui.el("cv", "game", "div")
		ui.classes("cv", "cv")
		ui.canvas("cv", scaled(if platformer then scenes.platformer() else scenes.topdown()))

		ui.el("hud", "game", "div")
		ui.classes("hud", "hud")
		if not platformer then
			ui.el("hearts", "hud", "div")
			ui.classes("hearts", "group")
			icon(ui, "h1", "hearts", 44)
			icon(ui, "h2", "hearts", 44)
			icon(ui, "h3", "hearts", 46)
		end
		ui.el("coins", "hud", "div")
		ui.classes("coins", "group right")
		icon(ui, "coin", "coins", 151)
		ui.el("count", "coins", "span")
		ui.classes("count", "num")
		ui.text("count", if platformer then "×07" else "×12")
		ui.attr("count", "data-v", "ready")

		ui.bind("root", "keydown")
		ui.focus("root")
	end,
	event = function(ui, ev)
		if ev.ev == "keydown" and ev.value == "c" then
			ui.classes("game", game_classes(true))
			ui.attr("count", "data-v", "crt")
		end
	end,
}
