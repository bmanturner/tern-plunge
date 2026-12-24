--!strict
-- Fixed-timestep accumulator. Real elapsed milliseconds go in; a whole number of steps comes out.
-- Time is accumulated in units of ms × rate, so one step is exactly 1000 units whatever the rate,
-- and feeding the same real time in 25 ms, 16.67 ms or 8.33 ms slices yields the same step count.

export type Clock = {
	rate: number, -- steps per second
	stepMs: number, -- 1000 / rate
	maxCatchUp: number, -- most steps one advance may run; the excess time is dropped
	acc: number, -- leftover time, in ms × rate units (0 ≤ acc < 1000 after an advance)
	alpha: number, -- acc / 1000: the fraction of a step left over, for interpolation
	droppedMs: number, -- real time thrown away by the catch-up limit (and clamping), total
	droppedSteps: number, -- whole steps thrown away by the catch-up limit, total
	behind: number, -- number of advances that dropped time
}

local UNIT = 1000
local EPS = 1e-6 -- absorbs float error in ms × rate (1e-9 of a step)
local MAX_MS = 60000 -- one advance never accounts for more than a minute

local clock = {}

function clock.new(rate: number, maxCatchUp: number): Clock
	if type(rate) ~= "number" or rate <= 0 or rate ~= rate then
		error(`tick must be a positive number of steps per second, got {tostring(rate)}`, 3)
	end
	if type(maxCatchUp) ~= "number" or maxCatchUp < 1 then
		error(`maxCatchUp must be at least 1, got {tostring(maxCatchUp)}`, 3)
	end
	return {
		rate = rate,
		stepMs = 1000 / rate,
		maxCatchUp = math.floor(maxCatchUp),
		acc = 0,
		alpha = 0,
		droppedMs = 0,
		droppedSteps = 0,
		behind = 0,
	}
end

-- Feeds `ms` of real time; returns how many fixed steps to run now (0..maxCatchUp).
-- Zero, negative and NaN feed nothing; more than a minute is clamped (the rest counts as dropped).
function clock.advance(c: Clock, ms: number): number
	if ms ~= ms or ms <= 0 then
		return 0
	end
	local dropped = 0
	if ms > MAX_MS then
		dropped = ms - MAX_MS
		ms = MAX_MS
	end
	c.acc += ms * c.rate
	local steps = math.floor((c.acc + EPS) / UNIT)
	if steps > c.maxCatchUp then
		local extra = steps - c.maxCatchUp
		c.acc -= extra * UNIT
		c.droppedSteps += extra
		dropped += extra * c.stepMs
		steps = c.maxCatchUp
	end
	c.acc -= steps * UNIT
	if c.acc < 0 then
		c.acc = 0
	end
	if dropped > 0 then
		if dropped == math.huge then
			dropped = MAX_MS
		end
		c.droppedMs += dropped
		c.behind += 1
	end
	c.alpha = c.acc / UNIT
	return steps
end

-- Forgets leftover time (used on resume so a pause does not replay as a burst).
function clock.reset(c: Clock)
	c.acc = 0
	c.alpha = 0
end

return clock
