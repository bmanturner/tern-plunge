--!strict
local t = require("./testkit")
local heartbeat = require("../tern/heartbeat")
t.guard(heartbeat)

type Run = { total: number, span: number, inStall: number, maxStep: number }

-- 10 s of a model window: the host beats every 16 ms (drift-free, late beats skipped), each drawn frame
-- delivers the latest beat to `update` (beat), `ui.every` ticks at tickHz (tick). Optional host stall.
local function simulate(tickHz: number, frameHz: number, stallAt: number?, stallMs: number?): Run
	local c = heartbeat.new()
	local now = 0
	local due = 16
	local latest: number? = nil
	local delivered: number? = nil
	local first: number? = nil
	local nextFrame = 1000 / frameHz
	local nextTick = 1000 / tickHz
	local run: Run = { total = 0, span = 0, inStall = 0, maxStep = 0 }
	while now < 10000 do
		now += 0.25
		local stalled = stallAt ~= nil and now >= stallAt and now < stallAt + (stallMs or 0)
		if not stalled and now >= due then
			latest = now
			due = heartbeat.schedule(due, now, 16)
		end
		if now >= nextFrame then
			nextFrame += 1000 / frameHz
			if latest ~= nil and latest ~= delivered then
				delivered = latest
				first = first or latest
				local ms = heartbeat.beat(c, latest)
				run.total += ms
				run.maxStep = math.max(run.maxStep, ms)
			end
		end
		if now >= nextTick then
			nextTick += 1000 / tickHz
			local ms = heartbeat.tick(c)
			run.total += ms
			run.maxStep = math.max(run.maxStep, ms)
			if stalled then
				run.inStall += ms
			end
		end
	end
	run.span = (delivered or 0) - (first or 0)
	return run
end

t.test("simulated time equals host time at 40, 60 and 120 callbacks a second", function()
	for _, tickHz in { 40, 60, 120 } do
		for _, frameHz in { 40, 60, 120 } do
			local r = simulate(tickHz, frameHz)
			t.truthy(r.span > 9900, "beats flowed")
			t.near(r.total, r.span, 17, `ticks {tickHz}/s, frames {frameHz}/s`)
		end
	end
end)

t.test("a 300 ms host stall keeps the game moving and is paid back", function()
	local r = simulate(40, 120, 3000, 300)
	t.truthy(r.inStall > 150, "the watchdog extrapolated during the stall: " .. r.inStall)
	t.near(r.total, r.span, 17)
	t.truthy(r.maxStep <= 250, "no step above the clamp")
end)

t.test("a 1500 ms stall drops what exceeds the 250 ms catch-up clamp", function()
	local r = simulate(40, 120, 3000, 1500)
	t.truthy(r.total < r.span - 900, "time past the clamp is dropped")
	t.truthy(r.total > r.span - 1300, "only that time")
	t.truthy(r.maxStep <= 250, "no step above the clamp")
end)

t.test("the first beat, a backwards beat and a new boot advance nothing", function()
	local c = heartbeat.new()
	t.eq(heartbeat.beat(c, 1000, "a"), 0)
	t.eq(heartbeat.beat(c, 1016, "a"), 16)
	t.eq(heartbeat.beat(c, 50, "a"), 0) -- host time went backwards
	t.eq(heartbeat.beat(c, 66, "a"), 16)
	t.eq(heartbeat.beat(c, 5000, "b"), 0) -- the host VM was reloaded
	t.eq(heartbeat.beat(c, 5020, "b"), 20)
	t.eq(heartbeat.beat(c, 9000, "b"), 250) -- clamped
end)

t.test("hold forgets the base; ticks before any beat do nothing", function()
	local c = heartbeat.new()
	t.eq(heartbeat.tick(c), 0)
	heartbeat.beat(c, 100)
	heartbeat.beat(c, 116)
	heartbeat.hold(c)
	t.eq(heartbeat.beat(c, 366), 0)
	t.eq(heartbeat.beat(c, 382), 16)
end)

t.test("the watchdog waits two ticks, then extrapolates, and the next beat pays it back", function()
	local c = heartbeat.new()
	heartbeat.beat(c, 0)
	t.eq(heartbeat.tick(c), 0)
	t.eq(heartbeat.tick(c), 0)
	local a = heartbeat.tick(c)
	local b = heartbeat.tick(c)
	t.truthy(a > 0 and b > 0, "extrapolating")
	t.near(heartbeat.beat(c, 100), 100 - a - b)
	t.eq(heartbeat.tick(c), 0)
	-- a beat that arrives before the extrapolation is used up holds the game
	heartbeat.tick(c)
	local e = heartbeat.tick(c)
	t.truthy(e > 0, "extrapolating again")
	t.eq(heartbeat.beat(c, 100 + e / 2), 0)
	t.near(heartbeat.beat(c, 100 + e + 5), 5)
end)

t.test("the host schedule does not drift and skips instead of bursting", function()
	local due, delay, skipped = heartbeat.schedule(16, 17.5, 16)
	t.eq(due, 32)
	t.eq(delay, 14.5)
	t.eq(skipped, false)
	due, delay, skipped = heartbeat.schedule(32, 80, 16)
	t.eq(due, 96)
	t.eq(delay, 16)
	t.eq(skipped, true)
end)

t.done()
