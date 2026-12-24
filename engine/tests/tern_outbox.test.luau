--!strict
local t = require("./testkit")
local outbox = require("../tern/outbox")
t.guard(outbox)

local function kinds(o: outbox.Outbox): { string }
	local out = {}
	for _, m in o.items do
		table.insert(out, m.kind .. (if m.id then tostring(m.id) else ""))
	end
	return out
end

t.test("past the cap the oldest play line goes first, then other messages; saves and loads stay", function()
	local o = outbox.new("a", "b", 3)
	outbox.push(o, { kind = "save", id = 1 })
	outbox.push(o, { kind = "log", id = 1 })
	outbox.push(o, { kind = "audio", id = 1, line = "play hit" })
	outbox.push(o, { kind = "audio", id = 2, line = "play hit" })
	t.eq(kinds(o), { "save1", "log1", "audio1", "audio2" })
	outbox.push(o, { kind = "audio", id = 3, line = "ping 3" })
	t.eq(kinds(o), { "save1", "log1", "audio2", "audio3" })
	outbox.push(o, { kind = "load", id = 1 })
	outbox.push(o, { kind = "log", id = 2 })
	t.eq(kinds(o), { "save1", "log1", "audio3", "load1", "log2" })
	outbox.push(o, { kind = "log", id = 3 })
	outbox.push(o, { kind = "log", id = 4 })
	t.eq(kinds(o), { "save1", "load1", "log2", "log3", "log4" }, "no play left: the oldest other message goes")
	for i = 2, 10 do
		outbox.push(o, { kind = "save", id = i })
	end
	local saves = 0
	for _, m in o.items do
		if m.kind == "save" then
			saves += 1
		end
	end
	t.eq(saves, 10, "saves are never dropped")
	t.eq(o.dropped, 4)
end)

t.test("helper setup and state lines survive any number of plays", function()
	local o = outbox.new("a", "b", 2)
	local setup = { "load hit sfx/hit.wav", "pads on", "music theme vol=0.5", "volume music 0.5", "music-stop", "stop v1" }
	for i, line in setup do
		outbox.push(o, { kind = "audio", line = line })
		for _ = 1, 5 do
			outbox.push(o, { kind = "audio", line = "play hit" })
		end
		outbox.push(o, { kind = "text", id = i })
	end
	local kept: { string } = {}
	local plays = 0
	for _, m in o.items do
		if m.kind == "audio" and m.line == "play hit" then
			plays += 1
		elseif m.kind == "audio" then
			table.insert(kept, m.line)
		end
	end
	t.eq(kept, setup, "every setup line, in order")
	t.eq(plays, 0, "plays went first")
	t.eq(kinds(o), { "audio", "audio", "audio", "audio", "audio", "text5", "audio", "text6" })
end)

t.test("prune removes only the refused messages, in order, and counts them", function()
	local o = outbox.new("a", "b")
	outbox.push(o, { kind = "save", id = 1 })
	outbox.push(o, { kind = "text", id = 2, bad = true })
	outbox.push(o, { kind = "load", id = 3 })
	outbox.push(o, { kind = "text", id = 4, bad = true })
	outbox.prune(o, function(m: any): boolean
		return not m.bad
	end)
	t.eq(kinds(o), { "save1", "load3" })
	t.eq(o.rejected, 2)
end)

t.test("one relay in flight, alternating spans, answered by the span's focus", function()
	local o = outbox.new("a", "b")
	t.eq({ outbox.request(o) }, { nil, false }, "nothing to send, no relay")
	outbox.push(o, { kind = "audio", line = "play x" })
	t.eq({ outbox.request(o) }, { "b", false })
	outbox.push(o, { kind = "audio", line = "play y" })
	t.eq({ outbox.request(o) }, { nil, false }, "one relay in flight")
	t.eq(outbox.blurred(o), false, "the hop's own blur is not real")
	t.eq(outbox.focused(o, "b"), true)
	t.eq(#o.items, 2, "both messages ride on the relay")
	outbox.clear(o)
	t.eq(outbox.pending(o), false)
	o.ctl = true -- an ack to report
	t.eq({ outbox.request(o) }, { "a", false })
	t.eq(outbox.focused(o, "a"), true)
	t.eq(o.requested, 2)
	t.eq(o.fired, 2)
end)

t.test("a blur with no relay in flight is real and stops relays until an event", function()
	local o = outbox.new("a", "b")
	t.eq(outbox.blurred(o), true)
	outbox.push(o, { kind = "audio" })
	t.eq({ outbox.request(o) }, { nil, false }, "focus is away: no relay")
	outbox.back(o)
	t.eq({ outbox.request(o) }, { "b", false })
end)

t.test("an unanswered relay means focus left: a blur, then no relays until focus returns", function()
	local o = outbox.new("a", "b")
	outbox.push(o, { kind = "audio" })
	t.eq({ outbox.request(o) }, { "b", false })
	t.eq({ outbox.request(o) }, { nil, false })
	t.eq({ outbox.request(o) }, { nil, false })
	t.eq({ outbox.request(o) }, { nil, true }, "unanswered for two callbacks")
	t.eq(o.unanswered, 1)
	t.eq({ outbox.request(o) }, { nil, false }, "away: no relay, no second blur")
	t.eq(#o.items, 1, "the outbox keeps its messages")
	t.eq(outbox.focused(o, "a"), false, "focus came back (not an answer)")
	t.eq({ outbox.request(o) }, { "b", false })
end)

t.done()
