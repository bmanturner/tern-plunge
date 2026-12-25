--!strict
-- Headless runner: drives a game without Tern, step by step, for tests, replays and agents.
--
--   local run = plunge.headless(game, { seed = 7 })
--   run:press("right"):steps(30):tap("jump"):steps(20)
--   local x, tick = run:scene().hero.x, run:snapshot().tick
--
-- Input sent through the runner is queued like real input and applies at the next step.
-- No metatables (the Tern UI bundle has none): the run carries its methods as fields.

local headless = {}

local Run: { [string]: any } = {}

local BUTTON_NUMBERS: { [string]: number } = { primary = 0, middle = 1, secondary = 2 }

-- opts.seed reseeds the game's RNG before anything runs.
function headless.new(game: any, opts: { [string]: any }?): any
	if type(game) ~= "table" or type(game.step) ~= "function" then
		error("plunge.headless needs a game made by plunge.game", 2)
	end
	if opts and opts.seed ~= nil then
		game:reseed(opts.seed)
	end
	local self: any = { game = game, _pointerDown = false }
	for k, fn in Run do
		self[k] = fn
	end
	return self
end

-- The event that presses or releases `name`: an action (its first binding) or a raw binding name
-- (a DOM key, "pointer:primary", "pad:a", "pad2:a").
local function eventFor(self: any, name: string, down: boolean): { [string]: any }
	if type(name) ~= "string" or name == "" then
		error("run:press/release/tap need an action or key name", 3)
	end
	local controls = self.game.controls
	local binding = name
	local list = controls.bindings[name]
	if list ~= nil then
		binding = list[1]
		if binding == nil then
			error(`action "{name}" has no bindings`, 3)
		end
	end
	local button = string.match(binding, "^pointer:(.+)$")
	if button then
		local p = controls.pointer
		return {
			type = if down then "pointerdown" else "pointerup",
			x = p.x,
			y = p.y,
			button = BUTTON_NUMBERS[button] or tonumber(button) or 0,
		}
	end
	local pad, padButton = string.match(binding, "^pad(%d*):(.+)$")
	if pad and padButton then
		return { type = "pad", pad = tonumber(pad) or 1, button = padButton, down = down }
	end
	return { type = if down then "keydown" else "keyup", key = binding }
end

-- Presses an action or key (applies at the next step).
function Run.press(self: any, name: string): any
	self.game:input(eventFor(self, name, true))
	return self
end

-- Releases an action or key (applies at the next step).
function Run.release(self: any, name: string): any
	self.game:input(eventFor(self, name, false))
	return self
end

-- Press, hold for `holdSteps` steps (default 1), release. The release applies at the next step.
function Run.tap(self: any, name: string, holdSteps: number?): any
	Run.press(self, name)
	Run.steps(self, holdSteps or 1)
	Run.release(self, name)
	return self
end

-- Runs n fixed steps (default 1).
function Run.steps(self: any, n: number?): any
	local game = self.game
	for _ = 1, n or 1 do
		game:step()
	end
	return self
end

-- Steps until pred(run) is true, at most `max` steps (default 600).
-- Returns whether it became true and how many steps ran.
function Run.stepUntil(self: any, pred: (any) -> boolean, max: number?): (boolean, number)
	local limit = max or 600
	for i = 0, limit do
		if pred(self) then
			return true, i
		end
		if i < limit then
			self.game:step()
		end
	end
	return false, limit
end

-- Moves the pointer to (x, y) in virtual pixels; down = true presses the primary button,
-- down = false releases it, nil only moves.
function Run.pointer(self: any, x: number, y: number, down: boolean?): any
	local game = self.game
	game:input({ type = "pointermove", x = x, y = y })
	if down == true and not self._pointerDown then
		self._pointerDown = true
		game:input({ type = "pointerdown", x = x, y = y, button = 0 })
	elseif down == false and self._pointerDown then
		self._pointerDown = false
		game:input({ type = "pointerup", x = x, y = y, button = 0 })
	end
	return self
end

-- Sends a raw input event.
function Run.input(self: any, ev: { [string]: any }): any
	self.game:input(ev)
	return self
end

-- The pane loses focus, as the Tern adapter reports it: held input is released and the game
-- auto-pauses (unless config.pauseOnBlur is false). run:steps still runs steps; game.paused stops advance.
function Run.blur(self: any): any
	local game = self.game
	game:input({ type = "blur" })
	game:setFocus(false)
	return self
end

-- The pane gets focus back: an auto-pause ends (a pause the game made itself stays).
function Run.focus(self: any): any
	self.game:setFocus(true)
	return self
end

-- Gives the game a host-side message.
function Run.receive(self: any, msg: { [string]: any }): any
	self.game:receive(msg)
	return self
end

-- The active scene instance (nil before the first step).
function Run.scene(self: any): any
	return self.game:current()
end

function Run.snapshot(self: any): { [string]: any }
	return self.game:snapshot()
end

function Run.frame(self: any): any
	return self.game:frame()
end

function Run.drain(self: any): { any }
	return self.game:drain()
end

-- The game's tick counter.
function Run.tick(self: any): number
	return self.game.tick
end

return headless
