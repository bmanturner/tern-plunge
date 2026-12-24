--!strict
local t = require("./testkit")
local codec = require("../tern/codec")
t.guard(codec)

local function roundTrip(v: any): any
	return codec.decode(codec.encode(v))
end

t.test("nested plain data survives a round trip", function()
	local data = {
		kind = "save",
		slot = "slot 1",
		data = {
			coins = 12,
			pos = { -3.25, 7, 1e-7, 123456789.125 },
			flags = { [true] = "yes", [false] = "no" },
			sparse = { [1] = "a", [3] = "c", [-1] = "neg", [2.5] = "half" },
			deep = { a = { b = { c = { d = "end" } } } },
			empty = {},
		},
	}
	t.eq(roundTrip(data), data)
end)

t.test("strings with any bytes survive and the output is valid UTF-8 without control bytes", function()
	local all = {}
	for b = 0, 255 do
		table.insert(all, string.char(b))
	end
	local bytes = table.concat(all)
	local cases = { "", "plain", 'quote " and \\ backslash', "line\nbreak\ttab\0nul", "héllo wörld ✓", bytes }
	for _, s in cases do
		local text = codec.encode(s)
		t.eq(codec.decode(text), s)
		t.truthy(utf8.len(text) ~= nil, "valid UTF-8: " .. text)
		t.truthy(string.find(text, "%c") == nil, "no control bytes: " .. text)
	end
	-- valid UTF-8 stays readable; invalid UTF-8 is escaped
	t.eq(codec.encode("é"), '"é"')
	t.eq(codec.encode("\255"), '"\\ff"')
end)

t.test("numbers: integers, negatives, floats, -0, infinities and NaN", function()
	for _, n in { 0, 1, -1, 42, -1234567, 2 ^ 52, 0.1, -0.5, 1 / 3, 1e300, -2.5e-300, 2 ^ 53 + 2, -(2 ^ 60) } do
		t.eq(roundTrip(n), n)
	end
	t.eq(codec.encode(12), "12")
	t.eq(codec.encode(-0.5), "-0.5")
	t.eq(codec.encode(0.1), "0.1")
	local z = roundTrip(-0)
	t.truthy(z == 0 and 1 / z < 0, "-0 keeps its sign")
	t.eq(roundTrip(math.huge), math.huge)
	t.eq(roundTrip(-math.huge), -math.huge)
	local nan = roundTrip(0 / 0)
	t.truthy(nan ~= nan, "NaN stays NaN")
end)

t.test("booleans and nil", function()
	t.eq(roundTrip(true), true)
	t.eq(roundTrip(false), false)
	t.eq(roundTrip(nil), nil)
	t.eq(roundTrip({ true, false, true }), { true, false, true })
end)

t.test("encoding is deterministic: key order does not depend on insertion order", function()
	local a: { [any]: any } = {}
	a.zeta = 1
	a.alpha = 2
	a[10] = "ten"
	a[true] = "t"
	a.mid = { y = 1, x = 2 }
	local b: { [any]: any } = {}
	b.mid = { x = 2, y = 1 }
	b[true] = "t"
	b[10] = "ten"
	b.alpha = 2
	b.zeta = 1
	t.eq(codec.encode(a), codec.encode(b))
	t.eq(codec.encode({ "x", "y", k = 1 }), '{"x","y","k"=1}')
	t.eq(codec.encode({}), "{}")
end)

t.test("non-plain values and cycles are refused", function()
	t.errors(function()
		codec.encode({ f = function() end })
	end, "codec: cannot encode a function")
	local loop: { [string]: any } = {}
	loop.self = loop
	t.errors(function()
		codec.encode(loop)
	end, "cycle")
	t.errors(function()
		codec.encode({ [{}] = 1 })
	end, "table key")
	-- the same table twice (not a cycle) is fine
	local shared = { 1 }
	t.eq(roundTrip({ shared, shared }), { { 1 }, { 1 } })
end)

t.test("malformed input raises a codec error", function()
	for _, bad in { "", "{", "{1", '"open', "{1;2}", "x", "12abc", "{=1}", "1 2" } do
		t.errors(function()
			codec.decode(bad)
		end, "codec:")
	end
end)

t.done()
