--!strict
-- plunge.palettes.tiny: 16 distinct "#rrggbb" colors with a name each, gold close to the HUD's #f4d35e.
local t = require("./testkit")
local plunge = require("../src/plunge")

local tiny = plunge.palettes.tiny
local names = plunge.palettes.tinyNames

local function rgb(hex: string): (number, number, number)
	return tonumber(string.sub(hex, 2, 3), 16) :: number,
		tonumber(string.sub(hex, 4, 5), 16) :: number,
		tonumber(string.sub(hex, 6, 7), 16) :: number
end

t.test("tiny has 16 distinct #rrggbb colors and 16 distinct names in the same order", function()
	t.eq(#tiny, 16)
	t.eq(#names, 16)
	local seenColor, seenName = {}, {}
	for i = 1, 16 do
		local c, n = tiny[i], names[i]
		t.truthy(string.match(c, "^#%x%x%x%x%x%x$") ~= nil, `tiny[{i}] = {c} is #rrggbb`)
		t.truthy(string.lower(c) == c, `tiny[{i}] is lower case`)
		t.truthy(type(n) == "string" and string.match(n, "^%l+$") ~= nil, `tinyNames[{i}] is a lower-case word`)
		t.truthy(not seenColor[c], `tiny[{i}] repeats {c}`)
		t.truthy(not seenName[n], `tinyNames[{i}] repeats {n}`)
		seenColor[c], seenName[n] = true, true
	end
end)

t.test("a dark, a light and a gold close to #f4d35e", function()
	local function at(name: string): string
		local i = table.find(names, name)
		t.truthy(i ~= nil, `{name} is named`)
		return tiny[i :: number]
	end
	local r, g, b = rgb(at("night"))
	t.truthy(r + g + b < 3 * 64, "night is dark")
	t.truthy(r + g + b > 3 * 16, "night stays apart from the #0b0b10 letterbox")
	r, g, b = rgb(at("paper"))
	t.truthy(r + g + b > 3 * 220, "paper is light")
	r, g, b = rgb(at("gold"))
	t.truthy(math.abs(r - 0xf4) + math.abs(g - 0xd3) + math.abs(b - 0x5e) <= 24, "gold is close to #f4d35e")
end)

t.done()
