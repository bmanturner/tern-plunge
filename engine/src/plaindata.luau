--!strict
-- Converts live game values to plain data for snapshots: numbers, strings, booleans and tables of
-- them. Functions and other non-data values are dropped, keys starting with "_" are private and
-- dropped, entities are replaced by their id, and a table met again on the current path (a cycle)
-- is dropped.

local entity = require("./entity")

local plaindata = {}

local function convert(v: any, path: { [any]: boolean }): any
	local tv = type(v)
	if tv == "number" or tv == "string" or tv == "boolean" then
		return v
	elseif tv ~= "table" then
		return nil
	end
	if entity.is(v) then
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
			local c = convert(x, path)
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
	return convert(v, {})
end

-- One entity as plain data: its fields, with parent as an id, children as ids, tags as a sorted
-- list and scene as the scene's name.
function plaindata.entity(e: any): { [string]: any }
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
			else
				local c = convert(v, path)
				if c ~= nil then
					out[k] = c
				end
			end
		end
	end
	return out
end

return plaindata
