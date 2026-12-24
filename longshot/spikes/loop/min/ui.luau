-- Smallest bundle: a focused stage; arrow keys move a sprite drawn by ui.canvas, redrawn every 16 ms tick.
-- (Inline `style` is refused, so per-frame positions go through the canvas or through classes.)
local x = 20
local function draw(ui)
	ui.canvas("cv", {
		{ "rect", 0, 0, 320, 180, fill = "#10203a" },
		{ "rect", x, 70, 32, 32, fill = "#e04040" },
	})
	ui.text("hud", "x=" .. x)
	ui.attr("hud", "data-v", "x=" .. x)
end
return {
	mount = function(ui, _model)
		ui.el("stage", "", "div")
		ui.classes("stage", "stage")
		ui.attr("stage", "tabindex", "0")
		ui.el("cv", "stage", "div")
		ui.classes("cv", "cv")
		ui.el("hud", "stage", "div")
		ui.classes("hud", "hud")
		ui.bind("stage", "keydown")
		ui.focus("stage")
		ui.every(16, draw)
		draw(ui)
	end,
	event = function(ui, ev)
		if ev.ev == "keydown" and ev.value == "ArrowRight" then x += 8 end
		if ev.ev == "keydown" and ev.value == "ArrowLeft" then x -= 8 end
	end,
}
