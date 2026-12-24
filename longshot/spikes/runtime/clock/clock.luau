--!strict
-- Reference clock for the UI-bundle adapter (spike; the engine's adapter owns the real one).
-- The bundle has no clock. The host half sends `t = tern.now()` in its model on a heartbeat; the bundle's
-- `update` sees each new `t` and advances the game by the difference. Differences telescope, so the
-- simulated total equals host time exactly whatever the callback rate. `ui.every` only acts as a
-- watchdog: while beats stop arriving (busy host, slow link) it extrapolates at the learned real
-- ms per tick, and the next beat pays the extrapolation back, so the total stays exact.

export type Clock = {
	last: number?, -- host time of the last beat consumed
	seen: number?, -- host time seen at the previous tick (for learning ms per tick)
	extrap: number, -- ms handed out by ticks since the last beat
	idle: number, -- ticks since the last beat
	perTick: number, -- learned real ms between ticks
	maxStep: number, -- largest advance per call (catch-up limit; the rest is dropped)
	waitTicks: number, -- ticks without a beat before extrapolating
}

local M = {}

function M.new(maxStep: number?): Clock
	return { last = nil, seen = nil, extrap = 0, idle = 0, perTick = 1000 / 60, maxStep = maxStep or 250, waitTicks = 2 }
end

-- A new host time arrived in `update`. Returns the ms to feed `game:advance`.
function M.beat(c: Clock, t: number): number
	local last = c.last
	c.last = t
	c.idle = 0
	if last == nil or t < last then -- first beat, or the host half restarted (new time origin)
		c.extrap = 0
		return 0
	end
	local ms = (t - last) - c.extrap
	c.extrap = 0
	if ms < 0 then -- we extrapolated past the beat: hold until host time catches up
		c.extrap = -ms
		return 0
	end
	return math.min(ms, c.maxStep)
end

-- A `ui.every` tick. Returns the ms to feed `game:advance` (non-zero only while beats are late).
function M.tick(c: Clock): number
	local last = c.last
	if last == nil then
		return 0
	end
	local seen = c.seen
	if seen ~= nil and last > seen then -- beats flowed since the previous tick: learn real ms per tick
		local d = last - seen
		if d < 250 then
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

return M
