--!strict
-- Tweens and timers (feature 12). Per-scene services `scene.tweens` / `scene.timers` (cleared when the
-- scene exits) and game-level ones `game.tweens` / `game.timers` for things that outlive scenes.
-- Everything counts whole fixed steps: durations in seconds become ticks at the game's rate, so runs
-- are deterministic. Both advance in the `prestep` hook (order 20), before the scene's step(dt).
-- See docs/engine/tweens.md.

local registry = require("./registry")

type Ease = (number) -> number

local PI = math.pi
local C1 = 1.70158
local C2 = C1 * 1.525
local C3 = C1 + 1
local C4 = (2 * PI) / 3
local C5 = (2 * PI) / 4.5

local function outBounce(t: number): number
	local n1, d1 = 7.5625, 2.75
	if t < 1 / d1 then
		return n1 * t * t
	elseif t < 2 / d1 then
		t -= 1.5 / d1
		return n1 * t * t + 0.75
	elseif t < 2.5 / d1 then
		t -= 2.25 / d1
		return n1 * t * t + 0.9375
	end
	t -= 2.625 / d1
	return n1 * t * t + 0.984375
end

-- Easing functions: progress 0..1 in, eased progress out (0 at 0, 1 at 1). Formulas from easings.net.
local eases: { [string]: Ease } = {
	linear = function(t: number): number
		return t
	end,
	inQuad = function(t: number): number
		return t * t
	end,
	outQuad = function(t: number): number
		return 1 - (1 - t) * (1 - t)
	end,
	inOutQuad = function(t: number): number
		return if t < 0.5 then 2 * t * t else 1 - (-2 * t + 2) ^ 2 / 2
	end,
	inCubic = function(t: number): number
		return t * t * t
	end,
	outCubic = function(t: number): number
		return 1 - (1 - t) ^ 3
	end,
	inOutCubic = function(t: number): number
		return if t < 0.5 then 4 * t * t * t else 1 - (-2 * t + 2) ^ 3 / 2
	end,
	inQuart = function(t: number): number
		return t ^ 4
	end,
	outQuart = function(t: number): number
		return 1 - (1 - t) ^ 4
	end,
	inOutQuart = function(t: number): number
		return if t < 0.5 then 8 * t ^ 4 else 1 - (-2 * t + 2) ^ 4 / 2
	end,
	inQuint = function(t: number): number
		return t ^ 5
	end,
	outQuint = function(t: number): number
		return 1 - (1 - t) ^ 5
	end,
	inOutQuint = function(t: number): number
		return if t < 0.5 then 16 * t ^ 5 else 1 - (-2 * t + 2) ^ 5 / 2
	end,
	inSine = function(t: number): number
		return 1 - math.cos(t * PI / 2)
	end,
	outSine = function(t: number): number
		return math.sin(t * PI / 2)
	end,
	inOutSine = function(t: number): number
		return -(math.cos(PI * t) - 1) / 2
	end,
	inExpo = function(t: number): number
		return if t == 0 then 0 else 2 ^ (10 * t - 10)
	end,
	outExpo = function(t: number): number
		return if t == 1 then 1 else 1 - 2 ^ (-10 * t)
	end,
	inOutExpo = function(t: number): number
		if t == 0 or t == 1 then
			return t
		end
		return if t < 0.5 then 2 ^ (20 * t - 10) / 2 else (2 - 2 ^ (-20 * t + 10)) / 2
	end,
	inCirc = function(t: number): number
		return 1 - math.sqrt(1 - t * t)
	end,
	outCirc = function(t: number): number
		return math.sqrt(1 - (t - 1) * (t - 1))
	end,
	inOutCirc = function(t: number): number
		if t < 0.5 then
			return (1 - math.sqrt(1 - (2 * t) ^ 2)) / 2
		end
		return (math.sqrt(1 - (-2 * t + 2) ^ 2) + 1) / 2
	end,
	inBack = function(t: number): number
		return C3 * t * t * t - C1 * t * t
	end,
	outBack = function(t: number): number
		return 1 + C3 * (t - 1) ^ 3 + C1 * (t - 1) ^ 2
	end,
	inOutBack = function(t: number): number
		if t < 0.5 then
			return ((2 * t) ^ 2 * ((C2 + 1) * 2 * t - C2)) / 2
		end
		return ((2 * t - 2) ^ 2 * ((C2 + 1) * (t * 2 - 2) + C2) + 2) / 2
	end,
	inElastic = function(t: number): number
		if t == 0 or t == 1 then
			return t
		end
		return -(2 ^ (10 * t - 10)) * math.sin((t * 10 - 10.75) * C4)
	end,
	outElastic = function(t: number): number
		if t == 0 or t == 1 then
			return t
		end
		return 2 ^ (-10 * t) * math.sin((t * 10 - 0.75) * C4) + 1
	end,
	inOutElastic = function(t: number): number
		if t == 0 or t == 1 then
			return t
		end
		if t < 0.5 then
			return -(2 ^ (20 * t - 10) * math.sin((20 * t - 11.125) * C5)) / 2
		end
		return (2 ^ (-20 * t + 10) * math.sin((20 * t - 11.125) * C5)) / 2 + 1
	end,
	inBounce = function(t: number): number
		return 1 - outBounce(1 - t)
	end,
	outBounce = outBounce,
	inOutBounce = function(t: number): number
		if t < 0.5 then
			return (1 - outBounce(1 - 2 * t)) / 2
		end
		return (1 + outBounce(2 * t - 1)) / 2
	end,
}

local EASE_NAMES: string
do
	local names = {}
	for name in eases do
		table.insert(names, name)
	end
	table.sort(names)
	EASE_NAMES = table.concat(names, ", ")
end

local TWEEN_OPTIONS: { [string]: boolean } = { ease = true, delay = true, loop = true, yoyo = true, onDone = true }
local EVERY_OPTIONS: { [string]: boolean } = { count = true }
local SEQUENCE_OPTIONS: { [string]: boolean } = { onDone = true }
local EMPTY: { [string]: number } = {}

-- Seconds (a number) or `{ ticks = n }` to whole ticks at `rate`; seconds round half up.
local function toTicks(v: any, rate: number, what: string): number
	if type(v) == "number" then
		if v ~= v or v < 0 or v == math.huge then
			error(`{what} must be a finite number of seconds >= 0 (or \{ ticks = n }), got {v}`, 3)
		end
		return math.floor(v * rate + 0.5 + 1e-9)
	end
	local n = if type(v) == "table" then v.ticks else nil
	if type(n) ~= "number" or n < 0 or n ~= math.floor(n) or n == math.huge then
		error(`{what} must be seconds (a number) or \{ ticks = n } with a whole n >= 0, got {tostring(v)}`, 3)
	end
	return n
end

local function checkOptions(opts: any, known: { [string]: boolean }, what: string)
	if opts == nil then
		return
	end
	if type(opts) ~= "table" then
		error(`{what}: options must be a table, got {typeof(opts)}`, 3)
	end
	for k in opts do
		if not known[k] then
			local names = {}
			for name in known do
				table.insert(names, name)
			end
			table.sort(names)
			error(`{what}: unknown option "{tostring(k)}" (options: {table.concat(names, ", ")})`, 3)
		end
	end
end

-- The service's clock: the scene's `ticks` (steps it has run) or, for game services, `game.tick`.
local function nowOf(s: any): number
	local sc = s._scene
	if sc ~= nil then
		return sc.ticks or 0
	end
	return s._game.tick
end

-- Drops finished entries from a list in place, keeping creation order.
local function compact(list: { any })
	local n = #list
	local j = 0
	for k = 1, n do
		local item = list[k]
		if not item.done then
			j += 1
			list[j] = item
		end
	end
	for k = j + 1, n do
		list[k] = nil
	end
end

----------------------------------------------------------------------------------------------------
-- Tweens

local nextStep: (seq: any) -> ()

-- Ends a tween before it finished: fields stay where they are, onDone does not run, and a sequence it
-- belongs to stops too.
local function stopTween(tw: any)
	if tw.done then
		return
	end
	tw.done = true
	tw.cancelled = true
	local seq = tw._seq
	if seq ~= nil and not seq.done then
		seq.done = true
		seq.cancelled = true
		seq._current = nil
	end
end

local function cancelTween(self: any)
	stopTween(self)
end

-- Sets the tween's fields to from + (to - from) * f (exactly `to` at f == 1).
local function apply(tw: any, f: number)
	local target, keys, from, to = tw.target, tw._keys, tw._from, tw._to
	if f == 1 then
		for i, k in keys do
			target[k] = to[i]
		end
	else
		for i, k in keys do
			local a = from[i]
			target[k] = a + (to[i] - a) * f
		end
	end
end

-- A tween record (also the handle games get). `start` is the clock tick its first play begins.
local function newRecord(
	target: any,
	keys: { string },
	from: { number },
	to: { number },
	ticks: number,
	start: number,
	ease: Ease,
	easeName: string,
	plays: number,
	yoyo: boolean,
	onDone: any
): any
	return {
		target = target,
		done = false,
		cancelled = false,
		cancel = cancelTween,
		_keys = keys,
		_from = from,
		_to = to,
		_ticks = ticks,
		_start = start,
		_started = false,
		_ease = ease,
		_easeName = easeName,
		_plays = plays,
		_yoyo = yoyo,
		_onDone = onDone,
		_seq = nil :: any,
	}
end

local Tweens: { [string]: any } = {}

-- Tweens numeric fields of `target` (an entity, the camera, a HUD state table, …) to `props`.
-- duration: seconds or { ticks = n }. opts: ease (name or function), delay (seconds or { ticks = n }),
-- loop (plays: a whole number >= 1 or true for forever), yoyo (each play goes there and back),
-- onDone(handle). Returns the handle: { target, done, cancelled, cancel }.
function Tweens.to(self: any, target: any, duration: any, props: any, opts: any?): any
	if type(target) ~= "table" then
		error(`tweens:to needs a target table (an entity, the camera or any table), got {typeof(target)}`, 2)
	end
	if type(props) ~= "table" then
		error(`tweens:to needs a props table such as \{ x = 100 }, got {typeof(props)}`, 2)
	end
	local rate = self._game.rate
	local ticks = toTicks(duration, rate, "tweens:to duration")
	local keys: { string } = {}
	local from: { number } = {}
	local to: { number } = {}
	for k, v in props do
		if type(k) ~= "string" or type(v) ~= "number" then
			error(`tweens:to: props map field names to numbers, got {tostring(k)} = {tostring(v)}`, 2)
		end
		local cur = target[k]
		if type(cur) ~= "number" then
			error(`tweens:to: target.{k} is {typeof(cur)}, not a number (set it before tweening it)`, 2)
		end
		table.insert(keys, k)
		table.insert(from, cur)
		table.insert(to, v)
	end
	local ease: Ease = eases.linear
	local easeName = "linear"
	local delay = 0
	local plays = 1
	local yoyo = false
	local onDone: any = nil
	if opts ~= nil then
		checkOptions(opts, TWEEN_OPTIONS, "tweens:to")
		local o: any = opts
		local e = o.ease
		if type(e) == "string" then
			local found = eases[e]
			if found == nil then
				error(`tweens:to: unknown ease "{e}" (eases: {EASE_NAMES})`, 2)
			end
			ease = found
			easeName = e
		elseif type(e) == "function" then
			ease = e
			easeName = "custom"
		elseif e ~= nil then
			error(`tweens:to: ease must be a name or a function, got {typeof(e)}`, 2)
		end
		if o.delay ~= nil then
			delay = toTicks(o.delay, rate, "tweens:to delay")
		end
		local loop = o.loop
		if loop == true then
			plays = math.huge
		elseif type(loop) == "number" and loop >= 1 and loop == math.floor(loop) then
			plays = loop
		elseif loop ~= nil and loop ~= false then
			error(`tweens:to: loop must be true or a whole number of plays >= 1, got {tostring(loop)}`, 2)
		end
		yoyo = o.yoyo == true
		onDone = o.onDone
		if onDone ~= nil and type(onDone) ~= "function" then
			error(`tweens:to: onDone must be a function, got {typeof(onDone)}`, 2)
		end
	end
	if plays == math.huge and ticks == 0 then
		error("tweens:to: a looping tween needs a duration of at least one tick", 2)
	end
	local tw = newRecord(target, keys, from, to, ticks, nowOf(self) + delay, ease, easeName, plays, yoyo, onDone)
	table.insert(self._list, tw)
	return tw
end

-- Cancels every running tween on `target` (every tween at all when target is nil). Returns how many.
function Tweens.cancelAll(self: any, target: any?): number
	local n = 0
	for _, tw in self._list do
		if not tw.done and (target == nil or tw.target == target) then
			stopTween(tw)
			n += 1
		end
	end
	return n
end

-- Running tweens (on `target` only, if given).
function Tweens.count(self: any, target: any?): number
	local n = 0
	for _, tw in self._list do
		if not tw.done and (target == nil or tw.target == target) then
			n += 1
		end
	end
	return n
end

-- Seconds (or { ticks = n }) as whole ticks at the game's rate, rounded half up.
function Tweens.ticks(self: any, duration: any): number
	return toTicks(duration, self._game.rate, "ticks")
end

local function cancelSequence(self: any)
	if self.done then
		return
	end
	local cur = self._current
	self.done = true
	self.cancelled = true
	self._current = nil
	if cur ~= nil then
		stopTween(cur)
	end
end

-- Starts the sequence's next step; function steps run at once, the rest become tweens.
nextStep = function(seq: any)
	local svc = seq._service
	while not seq.done do
		seq._i += 1
		local step = seq._steps[seq._i]
		if step == nil then
			seq.done = true
			seq._current = nil
			local f = seq._onDone
			if f ~= nil then
				f(seq)
			end
			return
		end
		if type(step) == "function" then
			step()
		else
			local tw: any
			if type(step) == "table" and step[1] ~= nil then
				tw = Tweens.to(svc, step[1], step[2], step[3], step[4])
			else
				tw = Tweens.to(svc, {}, step, EMPTY) -- a wait
			end
			tw._seq = seq
			seq._current = tw
			return
		end
	end
end

-- Runs steps one after another: { target, duration, props, opts? } tweens, waits (seconds or
-- { ticks = n }) and functions (called when reached). opts: onDone(handle).
-- Returns a handle { done, cancelled, cancel }; a cancelled or interrupted step stops the sequence.
function Tweens.sequence(self: any, steps: { any }, opts: any?): any
	if type(steps) ~= "table" then
		error(`tweens:sequence needs a list of steps, got {typeof(steps)}`, 2)
	end
	checkOptions(opts, SEQUENCE_OPTIONS, "tweens:sequence")
	for i, step in steps do
		local kind = type(step)
		local ok = kind == "function"
			or kind == "number"
			or (kind == "table" and (if step[1] ~= nil
				then type(step[1]) == "table" and type(step[3]) == "table"
				else type(step.ticks) == "number"))
		if not ok then
			error(
				`tweens:sequence: step {i} must be \{ target, duration, props, opts? }, a wait (seconds or \{ ticks = n }) or a function`,
				2
			)
		end
	end
	local onDone = if opts ~= nil then (opts :: any).onDone else nil
	if onDone ~= nil and type(onDone) ~= "function" then
		error(`tweens:sequence: onDone must be a function, got {typeof(onDone)}`, 2)
	end
	local seq = {
		done = false,
		cancelled = false,
		cancel = cancelSequence,
		_service = self,
		_steps = table.clone(steps),
		_i = 0,
		_current = nil :: any,
		_onDone = onDone,
	}
	nextStep(seq)
	return seq
end

-- One step of a tween service at its clock's current tick (creation order; see the docs for timing).
local function runTweens(s: any)
	local list = s._list
	if #list == 0 then
		return
	end
	local now = nowOf(s)
	local i = 1
	while i <= #list do -- tweens started during the pass (onDone, sequences) run in it too
		local tw = list[i]
		i += 1
		if tw.done then
			continue
		end
		local target = tw.target
		if target._entity == true and target.alive == false then
			stopTween(tw) -- the entity was removed: stop quietly
			continue
		end
		local e = now - tw._start
		if e < 0 then
			continue -- still in its delay
		end
		if not tw._started then
			tw._started = true
			local from = tw._from
			for j, k in tw._keys do
				local v = target[k]
				if type(v) == "number" then
					from[j] = v
				end
			end
		end
		local d = tw._ticks
		local yoyo = tw._yoyo
		local total = if yoyo then tw._plays * 2 else tw._plays -- legs
		local leg = if d > 0 then e // d else total
		if leg >= total then
			apply(tw, if yoyo then 0 else 1)
			tw.done = true
			local f = tw._onDone
			if f ~= nil then
				f(tw)
			end
			local seq = tw._seq
			if seq ~= nil and seq._current == tw then
				nextStep(seq)
			end
		else
			local k = e - leg * d
			local reverse = yoyo and leg % 2 == 1
			if k == 0 then
				apply(tw, if reverse then 1 else 0)
			else
				local p = k / d
				apply(tw, tw._ease(if reverse then 1 - p else p))
			end
		end
	end
	compact(list)
end

local function clearTweens(s: any)
	for _, tw in s._list do
		stopTween(tw)
	end
	table.clear(s._list)
end

local function newTweens(game: any, scene: any?): any
	local s: any = { _game = game, _scene = scene, _list = {}, eases = eases }
	for k, fn in Tweens do
		s[k] = fn
	end
	return s
end

----------------------------------------------------------------------------------------------------
-- Timers

local function cancelTimer(self: any)
	if not self.done then
		self.done = true
		self.cancelled = true
	end
end

local Timers: { [string]: any } = {}

local function addTimer(self: any, delay: number, period: number, fn: any, count: number?): any
	local t = {
		done = false,
		cancelled = false,
		fired = 0,
		cancel = cancelTimer,
		_due = nowOf(self) + math.max(1, delay),
		_period = period,
		_count = count,
		_fn = fn,
	}
	table.insert(self._list, t)
	return t
end

-- Calls fn(handle) once, `seconds` (or { ticks = n }) from now; at least one tick later.
-- Returns the handle: { done, cancelled, fired, cancel }.
function Timers.after(self: any, seconds: any, fn: (any) -> ()): any
	if type(fn) ~= "function" then
		error(`timers:after needs a function, got {typeof(fn)}`, 2)
	end
	return addTimer(self, toTicks(seconds, self._game.rate, "timers:after delay"), 0, fn, nil)
end

-- Calls fn(handle) every `seconds` (or { ticks = n }; at least one tick), first one period from now.
-- opts.count limits the calls; fn returning false stops it.
function Timers.every(self: any, seconds: any, fn: (any) -> any, opts: { count: number? }?): any
	if type(fn) ~= "function" then
		error(`timers:every needs a function, got {typeof(fn)}`, 2)
	end
	checkOptions(opts, EVERY_OPTIONS, "timers:every")
	local count = if opts ~= nil then opts.count else nil
	if count ~= nil and (type(count) ~= "number" or count < 1 or count ~= math.floor(count)) then
		error(`timers:every: count must be a whole number >= 1, got {tostring(count)}`, 2)
	end
	local period = math.max(1, toTicks(seconds, self._game.rate, "timers:every period"))
	return addTimer(self, period, period, fn, count)
end

-- Cancels a timer (nil is ignored).
function Timers.cancel(_self: any, handle: any?)
	if handle ~= nil then
		cancelTimer(handle)
	end
end

-- Cancels every pending timer. Returns how many.
function Timers.cancelAll(self: any): number
	local n = 0
	for _, t in self._list do
		if not t.done then
			cancelTimer(t)
			n += 1
		end
	end
	return n
end

-- Pending timers.
function Timers.count(self: any): number
	local n = 0
	for _, t in self._list do
		if not t.done then
			n += 1
		end
	end
	return n
end

Timers.ticks = Tweens.ticks

-- One step of a timer service: every timer due at the current tick runs once, in creation order.
local function runTimers(s: any)
	local list = s._list
	if #list == 0 then
		return
	end
	local now = nowOf(s)
	local i = 1
	while i <= #list do
		local t = list[i]
		i += 1
		if t.done or t._due > now then
			continue
		end
		local period = t._period
		if period == 0 then
			t.done = true
			t._fn(t)
		else
			t.fired += 1
			local count = t._count
			if count ~= nil and t.fired >= count then
				t.done = true
			end
			t._due += period
			if t._fn(t) == false then
				t.done = true
			end
		end
	end
	compact(list)
end

local function clearTimers(s: any)
	for _, t in s._list do
		cancelTimer(t)
	end
	table.clear(s._list)
end

local function newTimers(game: any, scene: any?): any
	local s: any = { _game = game, _scene = scene, _list = {} }
	for k, fn in Timers do
		s[k] = fn
	end
	return s
end

----------------------------------------------------------------------------------------------------
-- Snapshot

local function snapTweens(s: any): { any }
	local out = {}
	local now = nowOf(s)
	for _, tw in s._list do
		if tw.done then
			continue
		end
		local to = {}
		local from = {}
		for i, k in tw._keys do
			to[k] = tw._to[i]
			from[k] = tw._from[i]
		end
		local play = if tw._yoyo then tw._ticks * 2 else tw._ticks
		local start = tw._start
		local entry: { [string]: any } = {
			to = to,
			from = from,
			ease = tw._easeName,
			duration = tw._ticks,
			start = start,
			started = tw._started,
		}
		local target = tw.target
		if target._entity == true then
			entry.target = target.id
		end
		if tw._yoyo then
			entry.yoyo = true
		end
		if tw._onDone ~= nil or tw._seq ~= nil then
			entry.callback = true -- holds functions: game:restore drops it
		end
		if tw._plays == math.huge then
			-- forever: ticks left in the current play
			local played = if now > start then (now - start) // play else 0
			entry.remaining = start + (played + 1) * play - now
			entry.forever = true
		else
			entry.plays = tw._plays
			entry.remaining = math.max(0, start + tw._plays * play - now)
		end
		table.insert(out, entry)
	end
	return out
end

-- Rebuilds the tweens of a snapshot that game:restore can bring back exactly: those on a live entity,
-- with a named ease and no callback (onDone, sequence). The rest hold functions and are dropped.
local function restoreTweens(s: any, saved: any, byId: { [number]: any })
	if type(saved) ~= "table" then
		return
	end
	for _, entry in saved do
		if type(entry) ~= "table" or entry.callback == true or type(entry.target) ~= "number" then
			continue
		end
		local target = byId[entry.target]
		local ease = if type(entry.ease) == "string" then eases[entry.ease] else nil
		if
			target == nil
			or ease == nil
			or type(entry.to) ~= "table"
			or type(entry.duration) ~= "number"
			or type(entry.start) ~= "number"
		then
			continue
		end
		local savedFrom: any = if type(entry.from) == "table" then entry.from else {}
		local keys: { string } = {}
		local from: { number } = {}
		local to: { number } = {}
		for k, v in entry.to do
			if type(k) == "string" and type(v) == "number" then
				local f = savedFrom[k]
				table.insert(keys, k)
				table.insert(to, v)
				table.insert(from, if type(f) == "number" then f else v)
			end
		end
		local plays = if entry.forever == true then math.huge elseif type(entry.plays) == "number" then entry.plays else 1
		local tw = newRecord(target, keys, from, to, entry.duration, entry.start, ease, entry.ease, plays, entry.yoyo == true, nil)
		tw._started = entry.started == true
		table.insert(s._list, tw)
	end
end

local function snapTimers(s: any): { any }
	local out = {}
	local now = nowOf(s)
	for _, t in s._list do
		if t.done then
			continue
		end
		local entry: { [string]: any } = { remaining = math.max(0, t._due - now) }
		if t._period > 0 then
			entry.every = t._period
			if t._count ~= nil then
				entry.left = t._count - t.fired
			end
		end
		table.insert(out, entry)
	end
	return out
end

----------------------------------------------------------------------------------------------------
-- Feature

registry.feature({
	name = "tweens",
	order = 20,
	game = function(game: any): any
		local state = { tweens = newTweens(game, nil), timers = newTimers(game, nil) }
		game:service("tweens", state.tweens)
		game:service("timers", state.timers)
		return state
	end,
	-- Per-scene services replace the game-level ones on the instance (game ones stay at scene.game).
	scene = function(scene: any, _state: any)
		scene.tweens = newTweens(scene.game, scene)
		scene.timers = newTimers(scene.game, scene)
	end,
	exit = function(scene: any, _state: any)
		clearTimers(scene.timers)
		clearTweens(scene.tweens)
	end,
	-- Before the scene's step: its logic and later features see this tick's values and timer effects.
	prestep = function(scene: any, _dt: number, state: any)
		runTimers(state.timers)
		runTimers(scene.timers)
		runTweens(state.tweens)
		runTweens(scene.tweens)
	end,
	snapshot = function(game: any, state: any): any
		local scenes = {}
		for _, inst in game._stack do
			table.insert(scenes, {
				scene = inst.name,
				tweens = snapTweens(inst.tweens),
				timers = snapTimers(inst.timers),
			})
		end
		return {
			game = { tweens = snapTweens(state.tweens), timers = snapTimers(state.timers) },
			scenes = scenes,
		}
	end,
	-- Best effort: timers and tweens with callbacks or non-entity targets hold what a snapshot cannot;
	-- they are dropped and a scene's restored(state) re-creates them. Entity tweens come back exactly.
	restore = function(game: any, data: any, state: any)
		clearTimers(state.timers)
		clearTweens(state.tweens)
		if type(data) ~= "table" then
			return
		end
		local byId: { [number]: any } = {}
		for _, inst in game._stack do
			for _, e in inst._list do
				if e.alive then
					byId[e.id] = e
				end
			end
		end
		local g = data.game
		if type(g) == "table" then
			restoreTweens(state.tweens, g.tweens, byId)
		end
		local scenes = data.scenes
		if type(scenes) == "table" then
			for i, inst in game._stack do
				local saved = scenes[i]
				if type(saved) == "table" and saved.scene == inst.name then
					restoreTweens(inst.tweens, saved.tweens, byId)
				end
			end
		end
	end,
	-- Scene services are cleared by the scenes' exits; a new run starts without game-level ones either.
	restart = function(_game: any, state: any)
		clearTimers(state.timers)
		clearTweens(state.tweens)
	end,
})

return { eases = eases }
