--!strict
-- Spike bundle: styled el nodes, a canvas, keyboard/pointer logging, timer tick counts,
-- a deliberate budget overrun and a save/load round trip through the service.
-- Every readout is a short line under .st so `boxes .st>div` prints it.

local util = require("util")
local deep = require("deep") -- lives at sub/deep.luau; required by file stem
local big = require("big") -- ~300 KiB generated module

local made: { [string]: boolean } = {}
local function say(ui, key: string, text: string, cls: string?)
	if not made[key] then
		made[key] = true
		ui.el(key, "info", "div")
		if cls then
			ui.classes(key, cls)
		end
	end
	ui.text(key, text)
	ui.attr(key, "data-v", text)
end

local function has(f): string
	return if f ~= nil then type(f) else "nil"
end

local S = { seq = 0, kd = 0, ku = 0, held = {} :: { [string]: boolean }, log = {} :: { string } }
local ticks = { [16] = 0, [17] = 0, [50] = 0 }
-- Key "m" makes the next 16 ms tick try ui.send from inside a timer callback.
local send_from_timer = false

local function log(ui, text: string)
	S.seq += 1
	table.insert(S.log, 1, string.format("#%d %s", S.seq, text))
	if #S.log > 40 then
		table.remove(S.log)
	end
	for i, t in S.log do
		say(ui, "log" .. i, t)
	end
end

-- Busy loop with no clock (the bundle has none): `n` additions.
local function spin(n: number): number
	local acc = 0
	for i = 1, n do
		acc += i % 7
	end
	return acc
end

local function mount(ui, model)
	if model.spin_mount then
		spin(1e7)
	end
	ui.el("stage", "", "div")
	ui.classes("stage", "stage")
	ui.attr("stage", "tabindex", "0")
	for i = 1, 3 do
		ui.el("b" .. i, "stage", "div")
		ui.classes("b" .. i, "box b" .. i)
	end
	-- Sprite frames cropped from the packaged sheet by the global sheet's url().
	for i = 0, 3 do
		ui.el("s" .. i, "stage", "div")
		ui.classes("s" .. i, "spr s" .. i .. " f" .. i)
	end
	-- Canvas: the whole sheet, one frame via clip + offset, one frame via clip inside a 4x transform.
	ui.el("cv", "stage", "div")
	ui.classes("cv", "cv")
	ui.canvas("cv", {
		{ "rect", 0, 0, 130, 60, fill = "#222" },
		{ "image", 2, 2, 64, 16, "sprite" },
		{ "clip", 70, 2, 16, 16, {
			{ "image", 70 - 32, 2, 64, 16, "sprite" },
		} },
		{ "transform", { 4, 0, 0, 4, 90 - 4 * 24, 2 }, {
			{ "clip", 24, 0, 8, 8, { { "image", 0, 0, 32, 8, "sprite" } } },
		} },
	})

	ui.el("info", "", "div")
	ui.classes("info", "st")
	say(ui, "env1", string.format("os=%s tick=%s DateTime=%s task=%s",
		has(os), has((tick :: any)), has((DateTime :: any)), has((task :: any))))
	say(ui, "env2", string.format("_G=%s getfenv=%s tern=%s pcall=%s",
		has((_G :: any)), has((getfenv :: any)), has((tern :: any)), has(pcall)))
	say(ui, "mod", string.format("mod %s %s add=%d big=%d", util.name, deep.name, util.add(2, 3), big.count))

	-- How does require resolve names other than a declared module's file stem?
	for i, name in { "sub/deep", "deep.luau", "sub.deep", "plugin", "nonexistent" } do
		local ok, res = pcall(require, name)
		local msg = if ok then "ok " .. type(res) else (string.match(tostring(res), "[^\n]*") or "?")
		say(ui, "rq" .. i, string.format("require(%q)=%s", name, string.sub(msg, 1, 48)))
	end
	-- Which timer delays are accepted? Probe and cancel at once; a bad delay raises.
	for _, p in { { "every", 1 }, { "every", 15 }, { "every", 15.9 }, { "every", 16 }, { "after", 0 }, { "after", 1 } } do
		local f = if p[1] == "every" then ui.every else ui.after
		local ok, res = pcall(f, p[2] :: number, function() end)
		if ok then
			ui.cancel(res :: number)
		end
		local msg = if ok then "ok" else (string.match(tostring(res), "invalid[^\n]*") or tostring(res))
		say(ui, "tp" .. p[1] .. tostring(p[2]), string.format("%s(%s)=%s", p[1] :: string, tostring(p[2]), msg))
	end
	for ms in ticks do
		ui.every(ms, function(u)
			ticks[ms] += 1
			if send_from_timer and ms == 16 then
				send_from_timer = false
				local ok, err = pcall(u.send, "stage", "tick", tostring(ms))
				say(u, "senderr", "send from timer: " .. (if ok then "ok" else string.match(tostring(err), "UI send[^\n]*") or "?"))
			end
			say(u, "t" .. ms, string.format("t%d=%d", ms, ticks[ms]), "tm")
		end)
		say(ui, "t" .. ms, string.format("t%d=0", ms), "tm")
	end

	for _, ev in { "keydown", "keyup", "pointerdown", "pointermove", "pointerup", "wheel", "focus", "blur", "shortcut" } do
		if ev ~= "shortcut" then
			ui.bind("stage", ev :: any)
		end
	end
	ui.shortcut("stage", "space", "jump")
	ui.shortcut("stage", "cmd+t", "claimed-cmd-t")
	ui.focus("stage")
	say(ui, "model", string.format("model saved=%s rev=%s", tostring(model.saved), tostring(model.rev)))
	say(ui, "budget", "budget idle")
	say(ui, "spin", "host spin " .. tostring(model.spin))
end

local function event(ui, ev)
	local e = ev.ev
	if e == "keydown" then
		S.kd += 1
		local again = S.held[ev.value] == true
		S.held[ev.value] = true
		log(ui, string.format("kd %q again=%s sh=%s pr=%s", ev.value, tostring(again), tostring(ev.shift), tostring(ev.primary)))
		if ev.value == "1" then
			say(ui, "budget", "spin 1e5 ok " .. spin(1e5))
		elseif ev.value == "2" then
			say(ui, "budget", "spin 1e6 ok " .. spin(1e6))
		elseif ev.value == "3" then
			say(ui, "budget", "spin 1e7 ok " .. spin(1e7))
		elseif ev.value == "4" then
			say(ui, "budget", "spin 1e8 ok " .. spin(1e8))
		elseif ev.value == "5" then
			say(ui, "budget", "spin 2e6 ok " .. spin(2e6))
		elseif ev.value == "6" then
			say(ui, "budget", "spin 3e6 ok " .. spin(3e6))
		elseif ev.value == "7" then
			say(ui, "budget", "spin 4e6 ok " .. spin(4e6))
		elseif ev.value == "8" then
			say(ui, "budget", "spin 6e6 ok " .. spin(6e6))
		elseif ev.value == "9" then
			-- overrun inside a timer hook
			ui.after(16, function(u)
				say(u, "budget", "timer spin 1e7 survived " .. spin(1e7))
			end)
		elseif ev.value == "u" then
			ui.send("stage", "spin", "mount")
		elseif ev.value == "v" then
			ui.send("stage", "spin", "update")
		elseif ev.value == "s" then
			ui.send("stage", "save", "slot-" .. S.kd)
		elseif ev.value == "l" then
			ui.send("stage", "load", "")
		elseif ev.value == "m" then
			send_from_timer = true
		elseif ev.value == "r" then
			ui.classes("stage", "stage retro")
		end
	elseif e == "keyup" then
		S.ku += 1
		S.held[ev.value] = nil
		log(ui, string.format("ku %q", ev.value))
	elseif e == "pointerdown" or e == "pointermove" or e == "pointerup" then
		log(ui, string.format("%s x=%s y=%s cx=%s cy=%s", e, tostring(ev.x), tostring(ev.y), tostring(ev.clientX), tostring(ev.clientY)))
		log(ui, string.format("  id=%s %s btn=%s t=%s co=%s", tostring(ev.pointerId), tostring(ev.pointerType),
			tostring(ev.button), tostring(ev.time), tostring(ev.coalesced)))
	elseif e == "wheel" then
		log(ui, string.format("wheel dx=%s dy=%s x=%s y=%s", tostring(ev.dx), tostring(ev.dy), tostring(ev.x), tostring(ev.y)))
	else
		log(ui, string.format("%s value=%s target=%s", e, tostring(ev.value), tostring(ev.target)))
	end
	say(ui, "keys", string.format("kd=%d ku=%d", S.kd, S.ku))
end

return {
	mount = mount,
	update = function(ui, model)
		if model.spin_update then
			spin(1e7)
		end
		say(ui, "model", string.format("model saved=%s rev=%s", tostring(model.saved), tostring(model.rev)))
	end,
	event = event,
}
