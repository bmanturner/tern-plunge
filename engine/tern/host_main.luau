--!strict
-- Stub host half (cycle 1; the real host library replaces it). tools/build.py writes it to the
-- package as host.luau with the line marked `plunge:blocks` replaced by the game's blocks
-- (docs/engine/building.md). Each block's model tells the UI bundle which kind of block it draws.

type Block = { id: string, kind: string }
type State = { kind: string }

local BLOCKS: { Block } = { { id = "game", kind = "game" } } -- plunge:blocks

for _, block in BLOCKS do
	local kind = block.kind
	tern.block.define(block.id, {
		init = function(_cx: any, _args: { string }, _saved: any): State
			return { kind = kind }
		end,
		model = function(state: State, _cx: any): { [string]: any }
			return { kind = state.kind }
		end,
		unmount = function(_state: State, _cx: any) end,
	})
end

tern.on("unload", function(_cx: any) end)
