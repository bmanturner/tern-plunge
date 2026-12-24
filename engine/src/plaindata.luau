--!strict
-- Converts live game values to plain data for snapshots: numbers, strings, booleans and tables of
-- them. Functions and other non-data values are dropped, keys starting with "_" are private and
-- dropped, entities are replaced by their id, and a table met again on the current path (a cycle)
-- is dropped. Also the canonical JSON encoding of plain data (`plaindata.json`), which hashes and the
-- agent tools use.

local entity = require("./entity")

local plaindata = {}

-- `refs` (optional) collects where entities were replaced by ids: each entry is a copy of `keys`
-- (the path from the snapshot's point of view) at that spot. `keys` is pushed and popped in place.
local function convert(v: any, path: { [any]: boolean }, refs: { any }?, keys: { any }?): any
	local tv = type(v)
	if tv == "number" or tv == "string" or tv == "boolean" then
		return v
	elseif tv ~= "table" then
		return nil
	end
	if entity.is(v) then
		if refs and keys then
			table.insert(refs, table.clone(keys))
		end
		return v.id
	end
	if path[v] then
		return nil
	end
	path[v] = true
	local out = {}
	for k, x in v do
		local tk = type(k)
		if (tk == "string" and string.sub(k, 1, 1) ~= "_") or tk == "number" then
			if keys then
				table.insert(keys, k)
			end
			local c = convert(x, path, refs, keys)
			if keys then
				keys[#keys] = nil
			end
			if c ~= nil then
				out[k] = c
			end
		end
	end
	path[v] = nil
	return out
end

-- Plain copy of any value (nil for values that are not data).
function plaindata.copy(v: any): any
	return convert(v, {}, nil, nil)
end

-- Plain copy that also records entity references: for every entity replaced by its id, appends the
-- path to it (`prefix` followed by the keys below `v`) to `refs`. `prefix` is used as a scratch stack.
function plaindata.copyRefs(v: any, refs: { any }, prefix: { any }): any
	return convert(v, {}, refs, prefix)
end

-- One entity as plain data: its fields, with parent as an id, children as ids, tags as a sorted
-- list and scene as the scene's name. With `refs`, entity references in its other fields are recorded
-- as paths { "entity", id, key, … } (see copyRefs).
function plaindata.entity(e: any, refs: { any }?): { [string]: any }
	local out: { [string]: any } = {}
	local path: { [any]: boolean } = { [e] = true }
	for k, v in e do
		if type(k) == "string" and string.sub(k, 1, 1) ~= "_" then
			if k == "scene" then
				out.scene = if type(v) == "table" then v.name else nil
			elseif k == "children" then
				local ids: { number } = {}
				for i, c in v do
					ids[i] = c.id
				end
				out.children = ids
			elseif k == "tags" then
				local list = {}
				for name in v do
					table.insert(list, name)
				end
				table.sort(list)
				out.tags = list
			elseif k == "parent" then
				if type(v) == "table" then
					out.parent = v.id
				end
			else
				local c = convert(v, path, refs, if refs then { "entity", e.id, k } else nil)
				if c ~= nil then
					out[k] = c
				end
			end
		end
	end
	return out
end

-- Orders two keys: numbers (ascending) before strings (byte order); other key types last.
local function keyLess(a: any, b: any): boolean
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return ta == "number" or (ta == "string" and tb ~= "number")
	end
	if ta == "number" or ta == "string" then
		return a < b
	end
	return false
end
plaindata.keyLess = keyLess

-- Orders two key paths (lists of keys) element by element; a prefix comes first.
function plaindata.pathLess(a: { any }, b: { any }): boolean
	for i = 1, math.min(#a, #b) do
		local x, y = a[i], b[i]
		if x ~= y then
			return keyLess(x, y)
		end
	end
	return #a < #b
end

----------------------------------------------------------------------------------------------------
-- Canonical JSON

local FORMATS = { "%.14g", "%.15g", "%.16g", "%.17g" }

-- The shortest decimal text that reads back as exactly `n` (integers without a fraction or exponent,
-- -0 as 0, NaN as null, infinities as ±1e999).
local function number(n: number): string
	if n ~= n then
		return "null"
	elseif n == math.huge then
		return "1e999"
	elseif n == -math.huge then
		return "-1e999"
	elseif n == 0 then
		return "0"
	elseif n == math.floor(n) and math.abs(n) < 9007199254740992 then
		return string.format("%.0f", n)
	end
	for _, f in FORMATS do
		local s = string.format(f, n)
		if tonumber(s) == n then
			return s
		end
	end
	return string.format("%.17g", n)
end
plaindata.number = number

local ESCAPES: { [string]: string } = {
	['"'] = '\\"',
	["\\"] = "\\\\",
	["\b"] = "\\b",
	["\f"] = "\\f",
	["\n"] = "\\n",
	["\r"] = "\\r",
	["\t"] = "\\t",
}

local function escape(c: string): string
	return ESCAPES[c] or string.format("\\u%04x", string.byte(c))
end

local function quote(s: string): string
	return '"' .. (string.gsub(s, '[%c"\\]', escape)) .. '"'
end

local function encode(v: any, out: { string }, path: { [any]: boolean })
	local tv = type(v)
	if tv == "string" then
		table.insert(out, quote(v))
		return
	elseif tv == "number" then
		table.insert(out, number(v))
		return
	elseif tv == "boolean" then
		table.insert(out, if v then "true" else "false")
		return
	elseif tv ~= "table" then
		table.insert(out, "null")
		return
	end
	if path[v] then
		error("plaindata.json: the value has a cycle", 0)
	end
	path[v] = true
	local keys: { any } = {}
	local count = 0
	local array = true
	for k in v do
		local tk = type(k)
		if tk == "number" or tk == "string" then
			table.insert(keys, k)
			count += 1
			if array and (tk ~= "number" or k < 1 or k ~= math.floor(k)) then
				array = false
			end
		end
	end
	if array and count > 0 and #v == count then
		for _, k in keys do
			if k > count then
				array = false
				break
			end
		end
	elseif count > 0 then
		array = false
	end
	if array then
		-- also the empty table: lists (entities, children, tags) are the common empty case
		table.insert(out, "[")
		for i = 1, count do
			if i > 1 then
				table.insert(out, ",")
			end
			encode(v[i], out, path)
		end
		table.insert(out, "]")
	else
		table.sort(keys, keyLess)
		table.insert(out, "{")
		local first = true
		for _, k in keys do
			local x = v[k]
			local tx = type(x)
			if tx == "string" or tx == "number" or tx == "boolean" or tx == "table" then
				if not first then
					table.insert(out, ",")
				end
				first = false
				table.insert(out, if type(k) == "string" then quote(k) else '"' .. number(k) .. '"')
				table.insert(out, ":")
				encode(x, out, path)
			end
		end
		table.insert(out, "}")
	end
	path[v] = nil
end

-- Canonical JSON of plain data: object keys sorted (numbers first, then strings), numbers in their
-- shortest exact form, no whitespace. A table whose keys are exactly 1..n is an array (an empty table
-- is `[]`); any other table is an object (number keys become strings). Functions and other non-data
-- values are left out of objects and written as null in arrays. Errors on cycles.
function plaindata.json(v: any): string
	local out: { string } = {}
	encode(v, out, {})
	return table.concat(out)
end

return plaindata
