--!strict
local t = require("./testkit")
local canvassplit = require("../tern/canvassplit")
t.guard(canvassplit)

local function rect(i: number): { any }
	return { "rect", i, 0, 1, 1 }
end

-- Every leaf item in paint order, with the matrices/clips around it.
local function leaves(list: { any }, around: string, out: { string })
	for _, item in list do
		if item[1] == "transform" then
			local m = item[2]
			leaves(item[3], around .. `T{m[1]},{m[5]},{m[6]}/`, out)
		elseif item[1] == "clip" then
			leaves(item[6], around .. `C{item[2]}/`, out)
		else
			table.insert(out, around .. tostring(item[2]))
		end
	end
end

local function flatten(sp: canvassplit.Splitter, n: number): { string }
	local out = {}
	for i = 1, n do
		leaves(sp.out[i], "", out)
	end
	return out
end

t.test("a layer that fits goes out as the same table", function()
	local sp = canvassplit.new(10)
	local items = { rect(1), rect(2), { "clip", 0, 0, 5, 5, { rect(3), rect(4) } } }
	t.eq(canvassplit.cost(items[3]), 3)
	t.eq(canvassplit.split(sp, items), 1)
	t.truthy(sp.out[1] == items, "no copy")
end)

t.test("a flat layer splits into chunks of at most max items, in order", function()
	local sp = canvassplit.new(4)
	local items = {}
	for i = 1, 10 do
		table.insert(items, rect(i))
	end
	local n = canvassplit.split(sp, items)
	t.eq(n, 3)
	t.eq(#sp.out[1], 4)
	t.eq(#sp.out[3], 2)
	t.eq(flatten(sp, n), { "1", "2", "3", "4", "5", "6", "7", "8", "9", "10" })
end)

t.test("a camera layer (one transform around everything) splits under copies of its transform", function()
	local sp = canvassplit.new(100)
	local inner = {}
	for i = 1, 250 do
		table.insert(inner, { "clip", i, 0, 16, 16, { { "image", i, 0, 64, 64, "tiles" } } })
	end
	local matrix = { 1.5, 0, 0, 1.5, -40, -8 }
	local items = { { "transform", matrix, inner } }
	local n = canvassplit.split(sp, items)
	t.eq(n, 6) -- 1 + 250 * 2 = 501 items; each node holds the transform copy and 49 sprites
	local expected = {}
	for i = 1, 250 do
		table.insert(expected, `T1.5,-40,-8/C{i}/{i}`)
	end
	t.eq(flatten(sp, n), expected)
	for i = 1, n do
		local root = sp.out[i]
		t.eq(#root, 1, "one transform per node")
		t.truthy(root[1][2] == matrix, "the same matrix")
		local total = 0
		for _, item in root do
			total += canvassplit.cost(item)
		end
		t.truthy(total <= 100, `node {i} holds {total} items`)
	end
end)

t.test("nested containers are re-opened in the next chunk; pooled lists are reused", function()
	local sp = canvassplit.new(5)
	local deep = { "transform", { 2, 0, 0, 2, 0, 0 }, { { "clip", 7, 0, 9, 9, { rect(1), rect(2), rect(3), rect(4), rect(5) } } } }
	local items = { rect(0), deep, rect(6) }
	local n = canvassplit.split(sp, items)
	local flat = flatten(sp, n)
	t.eq(flat, { "0", "T2,0,0/C7/1", "T2,0,0/C7/2", "T2,0,0/C7/3", "T2,0,0/C7/4", "T2,0,0/C7/5", "6" })
	local first = sp.out[1]
	t.eq(canvassplit.split(sp, items), n)
	t.truthy(sp.out[1] == first, "the same pooled list next frame")
	t.eq(flatten(sp, n), flat)
	-- back to a small layer: the extra nodes are released
	t.eq(canvassplit.split(sp, { rect(9) }), 1)
	t.eq(sp.out[2], nil)
end)

t.done()
