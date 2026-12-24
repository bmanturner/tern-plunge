--!strict
-- Sprite drawing benchmark. Buttons pick a method and a sprite count; a timer
-- moves every sprite each tick. Methods:
--   el-inline   absolute <div> per sprite, inline style transform each tick
--   el-will     el-inline + will-change: transform
--   el-flow     in-flow (not absolute) <div>s, inline transform each tick
--   el-lefttop  absolute <div>s, inline left/top each tick (layout property)
--   el-trans    el-inline at a 100 ms tick with `transition: transform 100ms linear`
--   el-keyframes  @keyframes only; no per-tick messages after mount
--   cv-full     one ui.canvas, every rect re-sent each tick
--   cv-image    one ui.canvas of PNG image items, re-sent each tick
--   cv-camera   static rects inside one canvas transform group; only the matrix changes
--   cv-csscam   static canvas; camera = inline CSS transform on the canvas node
--   svg         one ui.svg document rebuilt each tick
local W, H, S = 1240, 660, 16
local SPLIT = 2500 -- items per canvas for cv-split (one ui.canvas holds at most 4096 items)

local state = {
	method = "none",
	n = 0,
	tick = 0,
	timer = nil :: number?,
	crt = false,
	burn = 0,
	xs = {} :: { number },
	ys = {} :: { number },
	vx = {} :: { number },
	vy = {} :: { number },
	items = {} :: { any },
	camx = 0,
	built = false,
	pendingN = 100,
	dry = false,
	svglen = 0,
}

local NOOP = { attr = function() end, classes = function() end, canvas = function() end, svg = function() end, text = function() end }

local METHODS = { "idle", "el-inline", "el-will", "el-flow", "el-lefttop", "el-trans", "el-keyframes", "el-kfsame", "el-var", "el-kvar",
	"cv-full", "cv-split", "cv-splitimg", "cv-static", "cv-image", "cv-camera", "cv-csscam", "svg" }
local NS = { 100, 500, 1000, 1500, 2000, 2500, 3000, 4000, 4096, 4097, 4200, 4300, 4350, 4500, 5000, 6000, 7000, 8000, 8100, 8120, 8140, 8150, 8160, 8192, 9000, 10000 }
local COLORS = { "#e6194b", "#3cb44b", "#ffe119", "#4363d8", "#f58231", "#911eb4", "#46f0f0", "#f032e6" }

local KEYS, CLS = {}, {}
for i = 1, 10000 do
	KEYS[i] = "s" .. i
	CLS[i] = "sp c" .. (i % 8)

end

local seed = 12345
local function rnd(): number
	seed = (seed * 1103515245 + 12345) % 2147483648
	return seed / 2147483648
end

local function status(ui: any)
	ui.text("status", string.format("method=%s n=%d tick=%d crt=%s burn=%d dry=%s svglen=%d",
		state.method, state.n, state.tick, tostring(state.crt), state.burn, tostring(state.dry), state.svglen))
end

local function step()
	local xs, ys, vx, vy = state.xs, state.ys, state.vx, state.vy
	for i = 1, state.n do
		local x, y = xs[i] + vx[i], ys[i] + vy[i]
		if x < 0 or x > W - S then vx[i] = -vx[i]; x = xs[i] + vx[i] end
		if y < 0 or y > H - S then vy[i] = -vy[i]; y = ys[i] + vy[i] end
		xs[i], ys[i] = x, y
	end
end

local function rects(image: boolean): { any }
	local out = table.create(state.n)
	local xs, ys = state.xs, state.ys
	for i = 1, state.n do
		if image then
			out[i] = { "image", xs[i], ys[i], S, S, "sprite" }
		else
			out[i] = { "rect", xs[i], ys[i], S, S, fill = COLORS[i % 8 + 1] }
		end
	end
	return out
end

local function svgdoc(): string
	local parts = table.create(state.n + 2)
	parts[1] = string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d">', W, H)
	local xs, ys = state.xs, state.ys
	for i = 1, state.n do
		parts[i + 1] = string.format('<rect x="%d" y="%d" width="16" height="16" fill="%s"/>',
			xs[i] // 1, ys[i] // 1, COLORS[i % 8 + 1])
	end
	parts[state.n + 2] = "</svg>"
	return table.concat(parts)
end

local kview: any = nil
local function kvrender(ui: any)
	local xs, ys = state.xs, state.ys
	kview.render(ui, "kstage", nil, function(root)
		for i = 1, state.n do
			tern.kit.el(root, KEYS[i], "div", { class = CLS[i] .. " vpos",
				["--x"] = (xs[i] // 1) .. "px", ["--y"] = (ys[i] // 1) .. "px" })
		end
	end)
end

local function tick(realui: any)
	state.tick += 1
	local ui = if state.dry then NOOP else realui
	local m = state.method
	if state.burn > 0 then
		-- Pure Lua spin of `burn` thousand iterations, to find where the hook budget trips.
		local acc = 0
		for i = 1, state.burn * 1000 do acc = (acc + i * 7) % 1000003 end
		(state :: any).acc = acc
	end
	if m == "el-keyframes" or m == "el-kfsame" then
		-- nothing per tick
	elseif m == "cv-camera" then
		state.camx = (state.camx + 3) % 200
		ui.canvas("cv", { { "transform", { 1, 0, 0, 1, state.camx - 100, 0 }, state.items } })
	elseif m == "cv-static" then
		ui.canvas("cv", state.items)
	elseif m == "cv-csscam" then
		state.camx = (state.camx + 3) % 200
		ui.classes("cv", "cv x" .. state.camx)
	else
		step()
		local xs, ys = state.xs, state.ys
		if m == "el-inline" or m == "el-will" or m == "el-flow" or m == "el-trans" then
			for i = 1, state.n do
				ui.classes(KEYS[i], CLS[i] .. " x" .. (xs[i] // 1) .. " y" .. (ys[i] // 1))
			end
		elseif m == "el-var" then
			for i = 1, state.n do
				ui.attr(KEYS[i], "--x", (xs[i] // 1) .. "px")
				ui.attr(KEYS[i], "--y", (ys[i] // 1) .. "px")
			end
		elseif m == "el-kvar" then
			kvrender(ui)
		elseif m == "el-lefttop" then
			for i = 1, state.n do
				ui.classes(KEYS[i], CLS[i] .. " l" .. (xs[i] // 1) .. " t" .. (ys[i] // 1))
			end
		elseif m == "cv-full" then
			ui.canvas("cv", rects(false))
		elseif m == "cv-split" or m == "cv-splitimg" then
			local all = rects(m == "cv-splitimg")
			for c = 1, (state.n + SPLIT - 1) // SPLIT do
				ui.canvas("cv" .. c, table.move(all, (c - 1) * SPLIT + 1, math.min(c * SPLIT, state.n), 1, {}))
			end
		elseif m == "cv-image" then
			ui.canvas("cv", rects(true))
		elseif m == "svg" then
			local doc = svgdoc()
			state.svglen = #doc
			ui.svg("cv", doc)
		end
	end
	if state.dry or m == "idle" then
		realui.text("tickc", tostring(state.tick))
	elseif state.tick % 30 == 0 then
		status(ui)
	end
end

local function build(ui: any, method: string, n: number)
	if state.timer then ui.cancel(state.timer); state.timer = nil end
	if state.built then ui.remove("stage") end
	state.built = true
	ui.el("stage", "game", "div")
	ui.classes("stage", "stage " .. method)
	state.method, state.n, state.tick, state.camx = method, n, 0, 0
	seed = 12345
	local xs, ys, vx, vy = table.create(n), table.create(n), table.create(n), table.create(n)
	for i = 1, n do
		xs[i] = rnd() * (W - S)
		ys[i] = rnd() * (H - S)
		vx[i] = (rnd() - 0.5) * 8
		vy[i] = (rnd() - 0.5) * 8
	end
	state.xs, state.ys, state.vx, state.vy = xs, ys, vx, vy
	if method == "el-kvar" then
		ui.el("kstage", "stage", "div")
		ui.classes("kstage", "kstage")
		kview = tern.kit.view()
		kvrender(ui)
	elseif method:sub(1, 3) == "el-" then
		for i = 1, n do
			local k = KEYS[i]
			ui.el(k, "stage", "div")
			local x, y = xs[i] // 1, ys[i] // 1
			if method == "el-var" then
				ui.classes(k, CLS[i] .. " vpos")
				ui.attr(k, "--x", x .. "px")
				ui.attr(k, "--y", y .. "px")
			elseif method == "el-kfsame" then
				ui.classes(k, string.format("%s l%d t%d kf0 d3", CLS[i], x, y))
			elseif method == "el-keyframes" then
				ui.classes(k, string.format("%s l%d t%d kf%d d%d e%d", CLS[i], x, y, i % 4, (i // 4) % 8, (i // 32) % 8))
			elseif method == "el-lefttop" then
				ui.classes(k, string.format("%s l%d t%d", CLS[i], x, y))
			else
				ui.classes(k, string.format("%s x%d y%d", CLS[i], x, y))
			end
		end
	elseif method == "cv-split" or method == "cv-splitimg" then
		for c = 1, (n + SPLIT - 1) // SPLIT do
			ui.el("cv" .. c, "stage", "div")
			ui.classes("cv" .. c, "cv")
		end
	elseif method ~= "none" and method ~= "idle" then
		ui.el("cv", "stage", "div")
		ui.classes("cv", "cv")
		if method == "cv-camera" or method == "cv-csscam" or method == "cv-static" then
			state.items = rects(false)
			if method == "cv-camera" then
				ui.canvas("cv", { { "transform", { 1, 0, 0, 1, -100, 0 }, state.items } })
			else
				ui.canvas("cv", state.items)
			end
		end
	end
	local period = if method == "el-trans" then 100 else 16
	if method ~= "none" then
		state.timer = ui.every(period, tick)
	end
	status(ui)
end

local function button(ui: any, parent: string, key: string, label: string)
	ui.el(key, parent, "button")
	ui.classes(key, "btn " .. key)
	ui.text(key, label)
	ui.bind(key, "click")
end

return {
	mount = function(ui: any, _model: any)
		ui.el("root", "", "div")
		ui.classes("root", "bench")
		ui.el("bar", "root", "div")
		ui.classes("bar", "bar")
		for _, m in ipairs(METHODS) do button(ui, "bar", "m-" .. m, m) end
		for _, n in ipairs(NS) do button(ui, "bar", "n-" .. n, tostring(n)) end
		button(ui, "bar", "crt-1", "crt on")
		button(ui, "bar", "crt-0", "crt off")
		button(ui, "bar", "burn-0", "b0")
		for _, b in ipairs({ 100, 300, 1000, 3000, 10000, 30000 }) do button(ui, "bar", "burn-" .. b, "b" .. b) end
		button(ui, "bar", "stop", "stop")
		button(ui, "bar", "dry-1", "dry on")
		button(ui, "bar", "dry-0", "dry off")
		ui.el("status", "root", "p")
		ui.classes("status", "status")
		ui.el("tickc", "root", "span")
		ui.classes("tickc", "tickc")
		ui.el("game", "root", "div")
		ui.classes("game", "game")
		build(ui, "none", 0)
	end,
	event = function(ui: any, ev: any)
		local k: string = ev.key
		if k:sub(1, 2) == "m-" then
			build(ui, k:sub(3), state.pendingN)
		elseif k:sub(1, 2) == "n-" then
			state.pendingN = tonumber(k:sub(3))
			if state.method ~= "none" then build(ui, state.method, state.pendingN) end
		elseif k == "crt-1" or k == "crt-0" then
			state.crt = k == "crt-1"
			ui.classes("game", if state.crt then "game crt" else "game")
			status(ui)
		elseif k:sub(1, 5) == "burn-" then
			state.burn = tonumber(k:sub(6)) :: number
			status(ui)
		elseif k == "dry-1" or k == "dry-0" then
			state.dry = k == "dry-1"
			status(ui)
		elseif k == "stop" then
			build(ui, "none", 0)
		end
	end,
}
