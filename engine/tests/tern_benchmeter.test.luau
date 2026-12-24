--!strict
local t = require("./testkit")
local benchmeter = require("../tern/benchmeter")
t.guard(benchmeter)

local function valuesOf(m: benchmeter.Meter, tick: number): { [string]: string }
	local out = {}
	for _, kv in benchmeter.values(m, tick, 10, 9, "796x959@2", 3) do
		out[kv[1]] = kv[2]
	end
	return out
end

t.test("beats, merged beats, t deltas and simulated vs host time", function()
	local m = benchmeter.new()
	benchmeter.update(m, { t = 1000, hb = 1 })
	benchmeter.reset(m, 5, 4, 4)
	for i = 1, 10 do
		benchmeter.update(m, { t = 1000 + i * 16, hb = 1 + i })
		m.sim += 16
	end
	benchmeter.update(m, { t = 1000 + 11 * 16 + 32, hb = 14 }) -- two beats merged into one update
	m.sim += 48
	benchmeter.update(m, { t = 1208, hb = 14 }) -- a queue change: same beat
	local v = valuesOf(m, 17)
	t.eq(v.upd, "12")
	t.eq(v.beats, "11")
	t.eq(v.gaps, "2")
	t.eq(v.dt, "16/48/48")
	t.eq(v.sim, "208")
	t.eq(v.host, "208")
	t.eq(v.simhost, "1.000")
	t.eq(v.steps, "12")
	t.eq(v["relay-req"], "6")
	t.eq(v["relay-fired"], "5")
	t.eq(v.fit, "796x959@2")
	t.eq(v["relay-ms"], "-", "no host measurements yet")
end)

t.test("host measurements, keys and the relay tags", function()
	local m = benchmeter.new()
	benchmeter.update(m, { t = 10, hb = 7, bench = { relay = "0.90/1.40/2.33", period = 8 } })
	benchmeter.key(m, "keydown", "x")
	benchmeter.key(m, "keyup", "x")
	benchmeter.key(m, "keydown", "y")
	local v = valuesOf(m, 0)
	t.eq(v["relay-ms"], "0.90/1.40/2.33")
	t.eq(v.period, "8")
	t.eq({ v.kdx, v.kux }, { "1", "1" })
	benchmeter.queued(m)
	benchmeter.update(m, { t = 26, hb = 8 })
	benchmeter.queued(m) -- not the first message of the batch
	local buf: { [string]: any } = {}
	benchmeter.payload(m, buf)
	t.eq(buf, { bench = true, bh = 7, bs = 8 })
	benchmeter.payload(m, buf)
	t.eq(buf.bh, nil, "a new batch starts untagged")
end)

t.test("a timestamp echo every ECHO_MS of host time, at once after the host clock went back", function()
	local m = benchmeter.new()
	t.eq(benchmeter.echo(m), false, "no beat seen yet")
	benchmeter.update(m, { t = 1000, hb = 1 })
	t.eq(benchmeter.echo(m), true)
	t.eq(benchmeter.echo(m), false, "once per interval")
	benchmeter.update(m, { t = 1000 + benchmeter.ECHO_MS - 1, hb = 2 })
	t.eq(benchmeter.echo(m), false)
	benchmeter.update(m, { t = 1000 + benchmeter.ECHO_MS, hb = 3 })
	t.eq(benchmeter.echo(m), true)
	benchmeter.update(m, { t = 20, hb = 1 }) -- a host reload: its clock starts over
	t.eq(benchmeter.echo(m), true)
	benchmeter.update(m, { t = 30, hb = 2, bench = { stale = "1.00/2.00/3.00", staleN = 12 } })
	local v = valuesOf(m, 0)
	t.eq({ v["stale-ms"], v["stale-n"] }, { "1.00/2.00/3.00", "12" }, "the host's sample count shows")
end)

t.test("controls map to keys; publish mirrors changed values only", function()
	t.eq(benchmeter.clicked("bench-k-2"), "2")
	t.eq(benchmeter.clicked("bench-k-r"), "r")
	t.eq(benchmeter.clicked("bench-k-9"), nil)
	t.eq(benchmeter.clicked("stage"), nil)
	local attrs: { [string]: string } = {}
	local writes = 0
	local texts: { [string]: string } = {}
	local order: { string } = {}
	local ui: any = {
		el = function(k: string, parent: string, _tag: string)
			assert(texts[k] == nil, "el on a live key " .. k)
			texts[k] = ""
			if string.sub(k, 1, 12) == benchmeter.STATUS then
				assert(parent == benchmeter.PANEL, k)
				table.insert(order, k)
			end
		end,
		classes = function(_k: string, _c: string) end,
		bind = function(_k: string, _e: string) end,
		attr = function(k: string, name: string, value: string)
			assert(k == benchmeter.STATUS, "attributes live on the first status element")
			attrs[name] = value
			writes += 1
		end,
		text = function(k: string, value: string)
			texts[k] = value
		end,
	}
	local function joined(): string
		local parts = {}
		for _, k in order do
			if texts[k] ~= "" then
				t.truthy(#texts[k] <= benchmeter.CHUNK, texts[k])
				table.insert(parts, texts[k])
			end
		end
		return table.concat(parts, " ")
	end
	local m = benchmeter.new()
	benchmeter.mount(m, ui, "stage")
	benchmeter.update(m, { t = 0, hb = 1 })
	benchmeter.publish(m, ui, false, 3, 0, 0, "0x0@1", 0)
	t.eq(attrs["data-tick"], "3")
	local text = joined()
	t.truthy(string.find(text, "every=0 upd=1 ", 1, true) ~= nil, text)
	local keys = {}
	for _, kv in benchmeter.values(m, 3, 0, 0, "0x0@1", 0) do
		table.insert(keys, kv[1] .. "=" .. kv[2])
	end
	t.eq(text, table.concat(keys, " "), "every key, in order, across the elements")
	t.truthy(#order > 1, "split over several elements")
	local first = writes
	benchmeter.update(m, { t = 100, hb = 2 })
	benchmeter.publish(m, ui, false, 3, 0, 0, "0x0@1", 0)
	t.eq(writes, first, "not due yet (250 ms of host time)")
	benchmeter.publish(m, ui, true, 3, 0, 0, "0x0@1", 0)
	t.truthy(writes > first and writes < first + 6, "forced, only the changed values")
end)

t.done()
