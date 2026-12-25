--!strict
local t = require("./testkit")
local panefit = require("../tern/panefit")
t.guard(panefit)

t.test("the largest whole scale that fits, centered on whole px (spike measurements)", function()
	local f = panefit.new(320, 180)
	local cases = {
		{ 596, 659, 1, 138, 239 },
		{ 796, 959, 2, 78, 299 },
		{ 1146, 1259, 3, 93, 359 },
		{ 446, 519, 1, 63, 169 },
		{ 1281, 721, 4, 0, 0 },
		{ 1919.5, 1080, 5, 159, 90 },
	}
	for _, c in cases do
		t.eq(panefit.measure(f, c[1], c[2]), true)
		t.eq({ f.s, f.ox, f.oy }, { c[3], c[4], c[5] }, `{c[1]}x{c[2]}`)
	end
	t.eq(panefit.label(f), "1919x1080@5")
end)

t.test("a pane smaller than the game keeps scale 1 at the origin", function()
	local f = panefit.new(320, 180)
	panefit.measure(f, 200, 100)
	t.eq({ f.s, f.ox, f.oy }, { 1, 0, 0 })
end)

t.test("an unchanged size reports no change", function()
	local f = panefit.new(320, 180)
	t.eq(panefit.measure(f, 800, 600), true)
	t.eq(panefit.measure(f, 800, 600), false)
	t.eq(f.n, 1)
end)

t.test("pane px map to virtual px through the offset and scale", function()
	local f = panefit.new(320, 180)
	panefit.measure(f, 796, 959) -- s=2, origin (78, 299)
	t.eq({ panefit.toVirtual(f, 78, 299) }, { 0, 0 })
	t.eq({ panefit.toVirtual(f, 79.9, 300.5) }, { 0, 0 })
	t.eq({ panefit.toVirtual(f, 78 + 639, 299 + 359) }, { 319, 179 })
	t.eq({ panefit.toVirtual(f, 70, 290) }, { -4, -5 })
end)

t.done()
