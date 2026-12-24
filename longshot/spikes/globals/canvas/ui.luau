return {
	mount = function(ui, _m)
		ui.el("cv", "", "div"); ui.classes("cv", "c")
		ui.canvas("cv", {
			{ "rect", 0, 0, 400, 200, fill = "#0000ff" },
			{ "rect", 20, 20, 160, 160, fill = "#ff000080" },
			{ "path", "M0 0 H400 V200 H0 Z M260 60 V140 H340 V60 Z", fill = "#00000099" },
			{ "path", "M200 100 A30 30 0 1 0 199.9 100 Z", fill = "#00ff00" },
			{ "path", "M10 190 L60 150 L110 190 Z", fill = "#ffff00" },
		})
	end,
}
