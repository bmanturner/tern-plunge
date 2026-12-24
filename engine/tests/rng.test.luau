--!strict
local t = require("./testkit")
local rng = require("../src/rng")

-- Reference values computed independently (Python big integers) for splitmix32 seeding + xoshiro128**.
t.test("seed 1 known state and sequence", function()
	local r = rng.new(1)
	t.eq(r:state(), { 2527132011, 314344336, 2535364964, 2041432039 })
	local got = {}
	for i = 1, 5 do
		got[i] = r:next()
	end
	t.eq(got, { 2442144158, 3238099751, 3819917871, 2104621829, 2021136066 })
end)

t.test("seed 42 known sequence", function()
	local r = rng.new(42)
	local got = {}
	for i = 1, 5 do
		got[i] = r:next()
	end
	t.eq(got, { 2837322924, 544945897, 479756282, 3500138142, 339756180 })
end)

t.test("int(1, 6) known sequence for seed 7", function()
	local r = rng.new(7)
	local got = {}
	for i = 1, 10 do
		got[i] = r:int(1, 6)
	end
	t.eq(got, { 2, 4, 3, 2, 4, 3, 4, 3, 6, 2 })
end)

t.test("string seeds hash with FNV-1a", function()
	t.eq(rng.hash("particles"), 3740252708)
	t.eq(rng.new("hello"):state(), { 177601147, 309310905, 2930005193, 978153296 })
end)

t.test("mul32 matches modular multiplication", function()
	t.eq(rng.mul32(0xFFFFFFFF, 0xFFFFFFFF), 1)
	t.eq(rng.mul32(0x85EBCA6B, 3), (0x85EBCA6B * 3) % 4294967296)
end)

t.test("same seed, same stream; different seed, different stream", function()
	local a, b, c = rng.new(99), rng.new(99), rng.new(100)
	local same, diff = true, false
	for _ = 1, 200 do
		local x, y, z = a:next(), b:next(), c:next()
		if x ~= y then
			same = false
		end
		if x ~= z then
			diff = true
		end
	end
	t.truthy(same, "identical seeds diverged")
	t.truthy(diff, "different seeds matched")
end)

t.test("ranges stay inside bounds", function()
	local r = rng.new(3)
	for _ = 1, 2000 do
		local i = r:int(-3, 3)
		t.truthy(i >= -3 and i <= 3 and i == math.floor(i))
		local f = r:float(2, 5)
		t.truthy(f >= 2 and f < 5)
		local u = r:float()
		t.truthy(u >= 0 and u < 1)
	end
	t.eq(r:int(4, 4), 4)
	t.errors(function()
		r:int(5, 4)
	end, "empty range")
end)

t.test("pick, chance and shuffle", function()
	local r = rng.new(5)
	local seen: { [string]: boolean } = {}
	for _ = 1, 200 do
		seen[r:pick({ "a", "b", "c" })] = true
	end
	t.truthy(seen.a and seen.b and seen.c)
	t.errors(function()
		r:pick({})
	end, "empty")
	t.eq(r:chance(0), false)
	t.eq(r:chance(1), true)
	local list = r:shuffle({ 1, 2, 3, 4, 5, 6 })
	table.sort(list)
	t.eq(list, { 1, 2, 3, 4, 5, 6 })
end)

t.test("snapshot and restore replay the stream", function()
	local r = rng.new(11)
	r:next()
	local saved = r:state()
	local first = { r:next(), r:next(), r:next() }
	r:restore(saved)
	t.eq({ r:next(), r:next(), r:next() }, first)
end)

t.test("fork is deterministic and does not advance the parent", function()
	local r = rng.new(1)
	local child = r:fork("particles")
	t.eq({ child:next(), child:next(), child:next() }, { 1383175665, 972221371, 4272055308 })
	t.eq(r:state(), rng.new(1):state())
	t.truthy(r:fork("a"):next() ~= r:fork("b"):next())
end)

t.test("bad seeds are refused", function()
	t.errors(function()
		rng.new(0 / 0)
	end, "seed")
end)

t.done()
