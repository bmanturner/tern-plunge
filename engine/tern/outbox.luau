--!strict
-- The bundle's outbox and focus-relay policy (pure; docs/engine/tern-adapter.md).
--
-- `ui.send` works only inside an `event` handler, so messages a step produces (sounds, saves) wait here
-- until one runs. After a frame leaves something to send, the adapter moves focus between two hidden
-- spans inside the stage (`request` names the span to `ui.focus`); the span's `focus` event sends
-- everything in one `ui.send`. Every input event also sends directly. One relay is in flight at a
-- time. A `blur` while a relay is in flight is the relay's own; any other blur is real. A relay left
-- unanswered for `MAX_WAITS` callbacks means focus left the instance: the adapter treats it as a blur
-- and stops relaying until an event shows focus is back. Meanwhile the outbox is bounded: past `max`
-- droppable messages the oldest `audio` goes first, then the oldest other message; `save` and `load`
-- are never dropped.

export type Outbox = {
	items: { any }, -- queued messages, oldest first
	max: number, -- most droppable messages kept
	dropped: number, -- messages dropped by the cap (total)
	ctl: boolean, -- control state changed (ack, pause, pads): worth a relay without messages
	spans: { string }, -- the two relay spans
	current: string, -- the span that holds (or last held) focus
	inflight: string?, -- the span a relay is heading to
	waits: number, -- callbacks since that relay was requested
	away: boolean, -- focus left the instance
	requested: number, -- relays requested (total)
	fired: number, -- relays that arrived (total)
	unanswered: number, -- relays given up on (total)
}

local M = {}

M.MAX = 128
M.MAX_WAITS = 2

function M.new(a: string, b: string, max: number?): Outbox
	return {
		items = {},
		max = max or M.MAX,
		dropped = 0,
		ctl = false,
		spans = { a, b },
		current = a,
		inflight = nil,
		waits = 0,
		away = false,
		requested = 0,
		fired = 0,
		unanswered = 0,
	}
end

local function keeps(msg: any): boolean
	local kind = msg.kind
	return kind == "save" or kind == "load"
end

-- Queues one message (a table with a string `kind`), enforcing the cap.
function M.push(o: Outbox, msg: any)
	local items = o.items
	table.insert(items, msg)
	local droppable = 0
	for _, m in items do
		if not keeps(m) then
			droppable += 1
		end
	end
	while droppable > o.max do
		local victim: number? = nil
		for i, m in items do
			if m.kind == "audio" then
				victim = i
				break
			end
		end
		if victim == nil then
			for i, m in items do
				if not keeps(m) then
					victim = i
					break
				end
			end
		end
		if victim == nil then
			break
		end
		table.remove(items, victim)
		o.dropped += 1
		droppable -= 1
	end
end

-- True when a send would carry something.
function M.pending(o: Outbox): boolean
	return o.ctl or #o.items > 0
end

-- After the queued messages were sent.
function M.clear(o: Outbox)
	table.clear(o.items)
	o.ctl = false
end

-- Once per `update` or watchdog callback, after the frame. Returns the span to `ui.focus` for a new
-- relay (or nil), and true when an unanswered relay shows that focus left the instance (the adapter
-- then gives the game a blur).
function M.request(o: Outbox): (string?, boolean)
	if o.inflight ~= nil then
		o.waits += 1
		if o.waits <= M.MAX_WAITS then
			return nil, false
		end
		o.inflight = nil
		o.away = true
		o.unanswered += 1
		return nil, true
	end
	if o.away or not M.pending(o) then
		return nil, false
	end
	local spans = o.spans
	local target = if o.current == spans[1] then spans[2] else spans[1]
	o.inflight = target
	o.waits = 0
	o.requested += 1
	return target, false
end

-- A relay span got focus. Returns true when it answers the relay in flight.
function M.focused(o: Outbox, key: string): boolean
	o.current = key
	o.away = false
	if key == o.inflight then
		o.inflight = nil
		o.fired += 1
		return true
	end
	return false
end

-- A relay span or the stage lost focus. Returns true when the blur is real (not a relay's own hop).
function M.blurred(o: Outbox): boolean
	if o.inflight ~= nil then
		return false
	end
	o.away = true
	return true
end

-- An input event arrived: focus is inside the instance again.
function M.back(o: Outbox)
	o.away = false
end

return M
