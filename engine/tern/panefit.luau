--!strict
-- Pane fit math (pure; docs/engine/tern-adapter.md). The pane's CSS px size W×H comes from a scroll
-- sensor; the game box of VW×VH virtual px is drawn at the largest whole scale that fits (at least 1)
-- and centered on whole CSS px, which keeps pixel art crisp.

export type Fit = {
	vw: number, -- virtual size
	vh: number,
	w: number, -- measured pane size (CSS px; 0 until measured)
	h: number,
	s: number, -- whole-number scale
	ox: number, -- game box origin in the pane (whole CSS px)
	oy: number,
	n: number, -- measurements that changed the size
}

local M = {}

function M.new(vw: number, vh: number): Fit
	return { vw = vw, vh = vh, w = 0, h = 0, s = 1, ox = 0, oy = 0, n = 0 }
end

-- A measured pane size. Returns true when it differs from the last one (and the fit was updated).
function M.measure(f: Fit, w: number, h: number): boolean
	w, h = math.floor(w), math.floor(h)
	if w == f.w and h == f.h then
		return false
	end
	f.w, f.h = w, h
	f.n += 1
	local s = math.max(1, math.floor(math.min(w / f.vw, h / f.vh)))
	f.s = s
	f.ox = math.max(0, math.floor((w - f.vw * s) / 2))
	f.oy = math.max(0, math.floor((h - f.vh * s) / 2))
	return true
end

-- Pane CSS px (relative to the stage) -> virtual px.
function M.toVirtual(f: Fit, x: number, y: number): (number, number)
	return math.floor((x - f.ox) / f.s), math.floor((y - f.oy) / f.s)
end

-- "WxH@s", mirrored into the stage's `data-fit`.
function M.label(f: Fit): string
	return `{f.w}x{f.h}@{f.s}`
end

return M
