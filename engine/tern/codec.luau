--!strict
-- Plain data <-> string, for messages between the UI bundle and the host half (`ui.send` values, model
-- queue entries, `tern.kv` saves). Deterministic (the same data always gives the same string); the
-- output is valid UTF-8 without control bytes, so it survives every transport (JSON included).
-- Both halves require it: tools/build.py bundles it into the UI and ships it beside host.luau.
--
-- Grammar (one value):
--   Z            nil (top level only)
--   T  F         true, false
--   N  I  i      NaN, +inf, -inf
--   -12.5e3      a number (integers in %d, others in the shortest of %.15g / %.17g that round-trips)
--   "…"          a string; `"`, `\`, control bytes (and bytes >= 0x80 unless the string is valid UTF-8)
--                are written `\hh` (two hex digits)
--   {v,v,k=v,…}  a table: the array part 1..n first, then the other keys sorted (booleans, numbers,
--                strings); keys are booleans, numbers or strings
-- Cycles, functions and other non-plain values raise "codec: …".

local M = {}

local ESC_ASCII: { [string]: string } = {}
for b = 0, 255 do
	ESC_ASCII[string.char(b)] = string.format("\\%02x", b)
end

local function encodeString(s: string): string
	local pattern = if utf8.len(s) ~= nil then '[%c"\\]' else '[%c"\\\128-\255]'
	return '"' .. (string.gsub(s, pattern, ESC_ASCII)) .. '"'
end

local function encodeNumber(v: number): string
	if v ~= v then
		return "N"
	elseif v == math.huge then
		return "I"
	elseif v == -math.huge then
		return "i"
	elseif v == 0 then
		return if 1 / v < 0 then "-0" else "0"
	elseif v == math.floor(v) and math.abs(v) < 2 ^ 53 then
		return string.format("%d", v)
	end
	local s = string.format("%.15g", v)
	if tonumber(s) ~= v then
		s = string.format("%.17g", v)
	end
	return s
end

local RANK: { [string]: number } = { boolean = 1, number = 2, string = 3 }

local function keyLess(a: any, b: any): boolean
	local ta, tb = type(a), type(b)
	if ta ~= tb then
		return RANK[ta] < RANK[tb]
	end
	if ta == "boolean" then
		return a == false and b == true
	end
	return a < b
end

local encodeValue: (v: any, out: { string }, seen: { [any]: boolean }) -> ()

local function encodeTable(t: { [any]: any }, out: { string }, seen: { [any]: boolean })
	if seen[t] then
		error("codec: cannot encode a cycle", 0)
	end
	seen[t] = true
	table.insert(out, "{")
	local n = 0
	while t[n + 1] ~= nil do
		n += 1
		if n > 1 then
			table.insert(out, ",")
		end
		encodeValue(t[n], out, seen)
	end
	local keys: { any } = {}
	for k in t do
		local tk = type(k)
		if tk == "number" then
			if k ~= k then
				error("codec: cannot encode a NaN key", 0)
			end
			if not (k >= 1 and k <= n and k == math.floor(k)) then
				table.insert(keys, k)
			end
		elseif tk == "string" or tk == "boolean" then
			table.insert(keys, k)
		else
			error(`codec: cannot encode a {tk} key`, 0)
		end
	end
	if #keys > 1 then
		table.sort(keys, keyLess)
	end
	for i, k in keys do
		if n > 0 or i > 1 then
			table.insert(out, ",")
		end
		encodeValue(k, out, seen)
		table.insert(out, "=")
		encodeValue(t[k], out, seen)
	end
	table.insert(out, "}")
	seen[t] = nil
end

encodeValue = function(v: any, out: { string }, seen: { [any]: boolean })
	local tv = type(v)
	if tv == "string" then
		table.insert(out, encodeString(v))
	elseif tv == "number" then
		table.insert(out, encodeNumber(v))
	elseif tv == "boolean" then
		table.insert(out, if v then "T" else "F")
	elseif tv == "table" then
		encodeTable(v, out, seen)
	elseif v == nil then
		table.insert(out, "Z")
	else
		error(`codec: cannot encode a {tv}`, 0)
	end
end

-- Plain data -> string.
function M.encode(v: any): string
	local out: { string } = {}
	encodeValue(v, out, {})
	return table.concat(out)
end

local function unescape(h: string): string
	return string.char(tonumber(h, 16) :: number)
end

local function badMsg(src: string, i: number): string
	return `codec: bad input at byte {i} of {#src}`
end

local decodeValue: (src: string, i: number) -> (any, number)

decodeValue = function(src: string, i: number): (any, number)
	local c = string.sub(src, i, i)
	if c == '"' then
		local close = string.find(src, '"', i + 1, true) or 0
		if close == 0 then
			error(badMsg(src, i), 0)
		end
		local body = string.sub(src, i + 1, close - 1)
		if string.find(body, "\\", 1, true) then
			body = string.gsub(body, "\\(%x%x)", unescape)
		end
		return body, close + 1
	elseif c == "{" then
		local t: { [any]: any } = {}
		local n = 0
		i += 1
		if string.sub(src, i, i) == "}" then
			return t, i + 1
		end
		local open = true
		while open do
			local v: any
			v, i = decodeValue(src, i)
			local sep = string.sub(src, i, i)
			if sep == "=" then
				if v == nil then
					error(badMsg(src, i), 0)
				end
				local value: any
				value, i = decodeValue(src, i + 1)
				t[v] = value
				sep = string.sub(src, i, i)
			else
				n += 1
				t[n] = v
			end
			if sep == "}" then
				open = false
			elseif sep ~= "," then
				error(badMsg(src, i), 0)
			end
			i += 1
		end
		return t, i
	elseif c == "T" then
		return true, i + 1
	elseif c == "F" then
		return false, i + 1
	elseif c == "Z" then
		return nil, i + 1
	elseif c == "N" then
		return 0 / 0, i + 1
	elseif c == "I" then
		return math.huge, i + 1
	elseif c == "i" then
		return -math.huge, i + 1
	end
	local s = string.match(src, "^[-+%deE.]+", i) or ""
	local v = tonumber(s)
	if v == nil then
		error(badMsg(src, i), 0)
	end
	return v, i + #s
end

-- String -> plain data. Raises "codec: bad input …" on anything `encode` would not produce.
function M.decode(src: string): any
	if type(src) ~= "string" or src == "" then
		error("codec: decode needs a non-empty string", 0)
	end
	local v, i = decodeValue(src, 1)
	if i ~= #src + 1 then
		error(badMsg(src, i), 0)
	end
	return v
end

return M
