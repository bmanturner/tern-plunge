--!strict
-- Service: holds the save slot in tern.kv and hands it to the bundle as the model.
-- It also times the bundle's busy loop here (the bundle has no clock) to calibrate the budget test.
type State = { saved: string?, rev: number, spin: string, spin_update: boolean? }

local function spin(n: number): number
	local acc = 0
	for i = 1, n do
		acc += i % 7
	end
	return acc
end

local function calibrate(): string
	if os == nil or os.clock == nil then
		return "no os.clock"
	end
	local out = {}
	for _, n in { 1e5, 1e6, 1e7 } do
		local t0 = os.clock()
		spin(n)
		out[#out + 1] = string.format("%g:%.1fms", n, (os.clock() - t0) * 1000)
	end
	return table.concat(out, " ")
end

tern.block.define("game", {
	init = function(_cx, _args, _saved): State
		return { saved = tern.kv.get("slot"), rev = 0, spin = calibrate() }
	end,
	model = function(state: State, _cx)
		return {
			saved = state.saved or "", rev = state.rev, spin = state.spin,
			spin_mount = tern.kv.get("spin_mount") == true, spin_update = state.spin_update == true,
		}
	end,
	event = function(state: State, ev, _cx)
		if ev.ev == "save" then
			tern.kv.set("slot", ev.value)
			state.rev += 1
		elseif ev.ev == "spin" then
			-- budget probes: make the next mount (kv) or the next update (state) overrun
			if ev.value == "mount" then
				tern.kv.set("spin_mount", true)
			else
				state.spin_update = true
			end
			state.rev += 1
		elseif ev.ev == "load" then
			state.saved = tern.kv.get("slot")
			state.rev += 1
		end
	end,
})
