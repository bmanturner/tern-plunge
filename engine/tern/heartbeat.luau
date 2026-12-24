--!strict
-- The adapter's clock math (pure; docs/engine/tern-adapter.md, longshot/spikes/runtime/FINDINGS.md §1).
--
-- The UI bundle has no clock. The host half runs a heartbeat: a drift-free 16 ms `tern.timer` chain
-- (`schedule` below) that puts `t = tern.now()` in the block's model. The bundle's `update` sees each new
-- `t` and advances the game by the difference (`beat`). Differences telescope, so simulated time equals
-- host time whatever the callback rate. `ui.every` is only a watchdog (`tick`): while beats stop
-- (busy host, slow link) it extrapolates at the learned host ms per tick, and the next beat pays the
-- extrapolation back. One call never advances more than `maxStep` ms; the rest is dropped.
-- `t` going backwards or a new `boot` (the host VM was reloaded) restarts the clock.

export type Clock = {
	boot: string?, -- host VM id of the beats consumed
	last: number?, -- host time of the last beat consumed
	seen: number?, -- host time seen at the previous tick (for learning ms per tick)
	extrap: number, -- ms handed out by ticks since the last beat (paid back by the next beat)
	idle: number, -- ticks since the last beat
	perTick: number, -- learned host ms between ticks
	maxStep: number, -- largest advance per call
	waitTicks: number, -- ticks without a beat before extrapolating
}

local M = {}

M.PERIOD = 16 -- heartbeat period while the game runs (ms)
M.PAUSED_PERIOD = 250 -- while the game reports paused
M.MAX_STEP = 250

function M.new(maxStep: number?): Clock
	return {
		boot = nil,
		last = nil,
		seen = nil,
		extrap = 0,
		idle = 0,
		perTick = 1000 / 60,
		maxStep = maxStep or M.MAX_STEP,
		waitTicks = 2,
	}
end

-- Forgets the time base: the next beat advances 0 (a restart, or the end of a pause whose time
-- must not replay).
function M.hold(c: Clock)
	c.last = nil
	c.seen = nil
	c.extrap = 0
	c.idle = 0
end

-- A heartbeat `t` (host ms) from host VM `boot` reached `update`. Returns the ms to feed `game:advance`.
function M.beat(c: Clock, t: number, boot: string?): number
	if boot ~= c.boot then
		c.boot = boot
		M.hold(c)
	end
	local last = c.last
	c.last = t
	c.idle = 0
	if last == nil or t < last then -- first beat, or a new time origin
		c.extrap = 0
		c.seen = nil
		return 0
	end
	local ms = (t - last) - c.extrap
	c.extrap = 0
	if ms < 0 then -- the watchdog ran ahead of the beat: hold until host time catches up
		c.extrap = -ms
		return 0
	end
	return math.min(ms, c.maxStep)
end

-- A `ui.every` tick. Returns the ms to feed `game:advance`: 0 unless more than `waitTicks` ticks
-- passed without a beat.
function M.tick(c: Clock): number
	local last = c.last
	if last == nil then
		return 0
	end
	local seen = c.seen
	if seen ~= nil and last > seen then -- beats flowed since the previous tick: learn host ms per tick
		local d = last - seen
		if d < 100 then
			c.perTick += (d - c.perTick) * 0.1
		end
	end
	c.seen = last
	c.idle += 1
	if c.idle <= c.waitTicks then
		return 0
	end
	local ms = math.min(c.perTick, math.max(0, c.maxStep - c.extrap))
	c.extrap += ms
	return ms
end

-- Host side: the drift-free timer chain. `due` is when this beat was due, `now` is `tern.now()`.
-- Returns the next due time, the delay to pass to `tern.timer`, and whether beats were skipped
-- (the host was late by more than a period: start again from now rather than burst).
function M.schedule(due: number, now: number, period: number): (number, number, boolean)
	local nextDue = due + period
	local skipped = false
	if nextDue < now then
		nextDue = now + period
		skipped = true
	end
	return nextDue, nextDue - now, skipped
end

return M
