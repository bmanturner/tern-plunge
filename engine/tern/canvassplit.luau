--!strict
-- Splits one layer's canvas items across canvas nodes (pure; docs/engine/tern-adapter.md). Tern takes at
-- most 4,096 items per `ui.canvas` call, counting the children of `clip` and `transform` items. A layer
-- that fits goes out as is (the same table, no copy). A bigger one is cut into chunks of at most `max`
-- items, in paint order; a container that does not fit is split too: each chunk gets its own copy of
-- the container (same matrix or clip rectangle) holding that chunk's share of its children. A camera
-- layer (one transform around thousands of items) splits into one transform per node.
-- Lists are pooled and reused frame to frame.

export type Splitter = {
	max: number, -- items per node
	out: { { any } }, -- the item list of each node, 1..count (valid until the next split)
	count: number, -- nodes used by the last split
	pool: { { any } }, -- lists owned by the splitter
	used: number,
	stack: { any }, -- containers being split: { item, k, list }
}

local M = {}

function M.new(max: number): Splitter
	return { max = max, out = {}, count = 0, pool = {}, used = 0, stack = {} }
end

-- Index of a container item's child list, or nil.
local function innerIndex(item: { any }): number?
	local kind = item[1]
	if kind == "transform" then
		return 3
	elseif kind == "clip" then
		return 6
	end
	return nil
end

-- Items an item counts for: itself plus every nested child.
local function cost(item: { any }): number
	local k = innerIndex(item)
	if k == nil then
		return 1
	end
	local list = item[k]
	if type(list) ~= "table" then
		return 1
	end
	local n = 1
	for _, child in list do
		n += cost(child)
	end
	return n
end
M.cost = cost

local function takeList(sp: Splitter): { any }
	sp.used += 1
	local l = sp.pool[sp.used]
	if l == nil then
		l = {}
		sp.pool[sp.used] = l
	else
		table.clear(l)
	end
	return l
end

-- Splits `items` into `sp.out[1..n]`; returns n (at least 1).
function M.split(sp: Splitter, items: { any }): number
	local max = sp.max
	local total = 0
	for _, item in items do
		total += cost(item)
		if total > max then
			break
		end
	end
	local out = sp.out
	if total <= max then
		out[1] = items
		for i = 2, sp.count do
			out[i] = nil
		end
		sp.count = 1
		return 1
	end

	sp.used = 0
	local stack = sp.stack
	table.clear(stack)
	local nodes = 0
	local room = 0
	local cur: { any } = {}

	local function open()
		nodes += 1
		local root = takeList(sp)
		out[nodes] = root
		room = max
		local parent = root
		for _, frame in stack do
			local copy = table.clone(frame.item)
			local list = takeList(sp)
			copy[frame.k] = list
			table.insert(parent, copy)
			room -= 1
			frame.list = list
			parent = list
		end
		cur = parent
	end

	local function add(item: { any })
		local c = cost(item)
		if c <= room then
			table.insert(cur, item)
			room -= c
			return
		end
		local k = innerIndex(item)
		local children = if k then item[k] else nil
		if k == nil or type(children) ~= "table" or c == 1 then
			open()
			table.insert(cur, item)
			room -= c
			return
		end
		if room < 2 then
			open()
			if c <= room then
				table.insert(cur, item)
				room -= c
				return
			end
		end
		local copy = table.clone(item)
		local list = takeList(sp)
		copy[k] = list
		table.insert(cur, copy)
		room -= 1
		local frame = { item = item, k = k, list = list }
		table.insert(stack, frame)
		cur = list
		for _, child in children do
			add(child)
		end
		table.remove(stack)
		local top = stack[#stack]
		cur = if top then top.list else out[nodes]
	end

	open()
	for _, item in items do
		add(item)
	end
	for i = nodes + 1, sp.count do
		out[i] = nil
	end
	sp.count = nodes
	return nodes
end

return M
