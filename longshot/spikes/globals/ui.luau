local r = {}
local function probe(name, f)
	local ok, v = pcall(f)
	r[#r+1] = name .. "=" .. (ok and tostring(v) or ("ERR"))
end
probe("typeof", function() return type(typeof) end)
probe("geniter", function() local n = 0; for _, v in {1,2,3} do n += v end; return n end)
probe("strmethod", function() local s = "abc"; return s:upper() end)
probe("interp", function() local x = 3; return `x{x}` end)
probe("ifexpr", function() return if true then "y" else "n" end)
probe("fenv", function() return type(getfenv) end)
probe("loadstring", function() return type(loadstring) end)
probe("collect", function() return type(collectgarbage) end)
probe("pcallerr", function() local ok, e = pcall(error, "boom"); return tostring(ok) .. tostring(e) end)
probe("tableunpack", function() return select("#", table.unpack({1,2,3})) end)
probe("mathrandom", function() return type(math.random) end)
probe("bufferops", function() local b = buffer.create(8); buffer.writeu32(b, 0, 7); return buffer.readu32(b, 0) end)
probe("stringpack", function() return #string.pack("<I4", 5) end)
probe("_G", function() return type(_G) end)
probe("_VERSION", function() return tostring(_VERSION) end)
local s = table.concat(r, " ")
return {
	mount = function(ui, _m)
		ui.el("stage", "", "div")
		ui.text("stage", s)
	end,
}
