--!strict
-- Model of the adapter's time sources (no Tern): a host heartbeat every P ms (timer jitter, optional
-- stall), beats delivered to the bundle once per drawn frame (latest wins, optional link latency),
-- and `ui.every` ticks at R per second. Compares simulated time after 10 s of real time:
--   count:  every tick advances 1000/60 ms (counting callbacks; today's loop)
--   beat:   `update` advances by host-time differences (clock.beat only)
--   hybrid: clock.beat in update + clock.tick watchdog in ui.every (clock.luau)
-- usage: luau clocksim.luau
local clock = require("./clock")

local seed = 12345
local function rand(): number
	seed = (seed * 1103515245 + 12345) % 2147483648
	return seed / 2147483648
end

type Case = { name: string, tickHz: number, frameHz: number, beatMs: number, jitter: number, latency: number, stallAt: number?, stallMs: number? }

local function run(case: Case)
	seed = 12345
	local DT = 0.25
	local T = 10000
	local nextBeat = case.beatMs
	local beats: { { t: number, at: number } } = {} -- host time, when the bundle may see it
	local nextFrame = 1000 / case.frameHz
	local nextTick = 1000 / case.tickHz
	local delivered = -1
	local count, beatOnly = 0, 0
	local hc = clock.new()
	local hybrid = 0
	local frozen, lastMove, worstFreeze = 0, 0, 0
	local steps: { number } = {}
	local now = 0
	while now < T do
		now += DT
		if now >= nextBeat then
			local stalled = case.stallAt ~= nil and now >= case.stallAt and now < case.stallAt + (case.stallMs or 0)
			if not stalled then
				table.insert(beats, { t = now, at = now + case.latency * rand() })
				nextBeat += case.beatMs
				if nextBeat < now then
					nextBeat = now + case.beatMs
				end
				nextBeat += case.jitter * rand()
			end
		end
		if now >= nextFrame then -- a drawn frame: the latest available beat reaches `update`
			nextFrame += 1000 / case.frameHz
			local latest = -1
			for i, b in beats do
				if b.at <= now then
					latest = i
				end
			end
			if latest > delivered then
				delivered = latest
				local t = beats[latest].t
				local a = clock.beat(hc, t)
				hybrid += a
				beatOnly = t - beats[1].t
				if a > 0 then
					table.insert(steps, a)
					worstFreeze = math.max(worstFreeze, now - lastMove)
					lastMove = now
				end
			end
		end
		if now >= nextTick then
			nextTick += 1000 / case.tickHz
			count += 1000 / 60
			local a = clock.tick(hc)
			hybrid += a
			if a > 0 then
				table.insert(steps, a)
				worstFreeze = math.max(worstFreeze, now - lastMove)
				lastMove = now
			end
		end
	end
	table.sort(steps)
	local p95 = if #steps > 0 then steps[math.ceil(#steps * 0.95)] else 0
	print(string.format("%-34s real=%5d count=%7.1f beat=%7.1f hybrid=%7.1f  hybrid advance p95=%5.1f max=%5.1f ms, longest freeze=%5.1f ms",
		case.name, T, count, beatOnly, hybrid, p95, steps[#steps] or 0, worstFreeze))
	return frozen
end

for _, c: Case in {
	{ name = "headless: tick 60, frame 120, beat 16", tickHz = 60, frameHz = 120, beatMs = 16, jitter = 0.7, latency = 0 },
	{ name = "window: tick 40, frame 120, beat 16", tickHz = 40, frameHz = 120, beatMs = 16, jitter = 2, latency = 1 },
	{ name = "window: tick 40, frame 60, beat 16", tickHz = 40, frameHz = 60, beatMs = 16, jitter = 2, latency = 1 },
	{ name = "tick 120, frame 120, beat 8", tickHz = 120, frameHz = 120, beatMs = 8, jitter = 1, latency = 1 },
	{ name = "tick 40, frame 40 (slow draws)", tickHz = 40, frameHz = 40, beatMs = 16, jitter = 2, latency = 1 },
	{ name = "remote link: latency 0-40 ms", tickHz = 40, frameHz = 120, beatMs = 16, jitter = 2, latency = 40 },
	{ name = "host stall 300 ms at 3 s", tickHz = 40, frameHz = 120, beatMs = 16, jitter = 2, latency = 1, stallAt = 3000, stallMs = 300 },
	{ name = "host stall 1500 ms at 3 s", tickHz = 40, frameHz = 120, beatMs = 16, jitter = 2, latency = 1, stallAt = 3000, stallMs = 1500 },
} do
	run(c)
end
