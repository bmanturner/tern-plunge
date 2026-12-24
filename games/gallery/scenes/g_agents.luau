--!strict
-- Feature 16, agent playtesting: everything a game knows is plain data an agent can read and hash. A
-- walker moves one cell per arrow press on an 8 x 5 board and collects gems; the page keeps that state
-- in `self.board` (plain data, in snapshot.state.board) and shows plunge.hash of it. The same presses
-- give the same hash in Tern, under the headless runner and through tools/play.py
-- ("press ArrowRight; steps 1; release ArrowRight; …; snapshot state.board").
local plunge = require("../../../engine/src/plunge")
local kit = require("./g_kit")

local COLS, ROWS, CELL = 8, 5, 20
local OX, OY = 80, 40 -- the board's top-left corner
local GEMS = { { 2, 0 }, { 5, 1 }, { 1, 3 }, { 6, 4 }, { 3, 2 } }

local function cellCentre(x: number, y: number): (number, number)
	return OX + x * CELL + CELL / 2, OY + y * CELL + CELL / 2
end

local page: kit.Page = {
	feature = 16,
	title = "Agent play",
	scene = "g_agents",
	hint = "Arrows move one cell",
	define = function(game: plunge.Game)
		local s = game:scene("g_agents")

		function s.enter(self: plunge.Scene)
			self.board = { x = 0, y = 0, moves = 0, gems = 0, taken = {} :: { string } }
			for y = 0, ROWS - 1 do
				for x = 0, COLS - 1 do
					local cx, cy = cellCentre(x, y)
					self:spawn("cell", { layer = "bg", x = cx, y = cy, rect = { w = CELL - 2, h = CELL - 2, fill = kit.PANEL, radius = 2 } })
				end
			end
			self.gems = {}
			for i, g in GEMS do
				local cx, cy = cellCentre(g[1], g[2])
				self.gems[i] = self:spawn("gem", { x = cx, y = cy, sprite = "tiles/gem" })
			end
			local wx, wy = cellCentre(0, 0)
			self.walker = self:spawn("walker", { name = "walker", x = wx, y = wy, sprite = "dungeon/knight" })
			self.hash = plunge.hash(self.board)
		end

		function s.step(self: plunge.Scene, _dt: number)
			local input, b = self.input, self.board
			local dx = (if input:pressed("right") then 1 else 0) - (if input:pressed("left") then 1 else 0)
			local dy = (if input:pressed("down") then 1 else 0) - (if input:pressed("up") then 1 else 0)
			if dx == 0 and dy == 0 then
				return
			end
			local nx, ny = math.clamp(b.x + dx, 0, COLS - 1), math.clamp(b.y + dy, 0, ROWS - 1)
			if nx == b.x and ny == b.y then
				return
			end
			b.x, b.y = nx, ny
			b.moves += 1
			for i, g in GEMS do
				local gem = self.gems[i]
				if gem.alive and g[1] == nx and g[2] == ny then
					gem:remove()
					b.gems += 1
					table.insert(b.taken, `{nx},{ny}`)
				end
			end
			self.walker.x, self.walker.y = cellCentre(nx, ny)
			self.hash = plunge.hash(b)
		end

		function s.hud(self: plunge.Scene, hud: plunge.Hud)
			local b = self.board
			hud:text("g-ag-pos", `walker={b.x},{b.y} moves={b.moves}`, kit.TOP_RIGHT)
			hud:text("g-ag-gems", `gems={b.gems}/{#GEMS}`, kit.TOP_RIGHT)
			hud:text("g-ag-hash", `hash={self.hash}`, kit.TOP_RIGHT)
		end
	end,
}

return page
