--!strict
-- vanta_core/events: a small synchronous event bus. Pure Luau, no natives (D-003).
--
--   local events = require("vanta_core/events")
--   local bus = events.new()
--   local token = bus:on("item_added", function(payload) ... end)
--   bus:emit("item_added", { inventory = "player", item = "water_bottle", count = 1 })
--   bus:off(token)
--
-- * Handlers run in subscription order, each inside pcall: a failing handler is reported to
--   `on_error` (if given) and never stops the others nor the operation that emitted.
-- * The handler list is snapshotted at emit: subscribing or unsubscribing during an emit takes
--   effect from the next emit (an unsubscribed handler is skipped if it has not run yet).
-- * Payloads are frozen before delivery, so one handler cannot change what the next one sees.
-- * Nested emits are allowed up to MAX_DEPTH; deeper ones are dropped and reported.
-- * The bus lives in one script VM. To reach other mods, forward events to `vise.events`
--   from the owning script with `on_any` (payloads are plain data for that reason).

local events = {}

events.MAX_DEPTH = 8

type Handler = (payload: any, name: string) -> ()
type Subscription = { token: number, name: string?, fn: Handler, once: boolean, active: boolean }

local Bus = {}
Bus.__index = Bus

export type Bus = typeof(setmetatable(
	{} :: {
		_subs: { Subscription },
		_by_token: { [number]: Subscription },
		_next_token: number,
		_depth: number,
		_on_error: ((message: string, name: string) -> ())?,
	},
	Bus
))

function events.new(options: { on_error: ((message: string, name: string) -> ())? }?): Bus
	return setmetatable({
		_subs = {},
		_by_token = {},
		_next_token = 0,
		_depth = 0,
		_on_error = options and options.on_error,
	}, Bus)
end

local function deep_freeze(value: any): any
	if type(value) == "table" and not table.isfrozen(value) then
		table.freeze(value) -- first, so a cycle stops here
		for _, v in value do
			deep_freeze(v)
		end
	end
	return value
end

local function subscribe(self: Bus, name: string?, fn: Handler, once: boolean): number
	if name ~= nil and (type(name) ~= "string" or #name == 0) then
		error("event name must be a non-empty string", 3)
	end
	if type(fn) ~= "function" then
		error("event handler must be a function", 3)
	end
	self._next_token += 1
	local sub: Subscription = { token = self._next_token, name = name, fn = fn, once = once, active = true }
	table.insert(self._subs, sub)
	self._by_token[sub.token] = sub
	return sub.token
end

-- Subscribes to one event name. Returns a token for off().
function Bus.on(self: Bus, name: string, fn: Handler): number
	return subscribe(self, name, fn, false)
end

-- Like on(), removed after its first delivery.
function Bus.once(self: Bus, name: string, fn: Handler): number
	return subscribe(self, name, fn, true)
end

-- Subscribes to every event; the handler receives (payload, name).
function Bus.on_any(self: Bus, fn: Handler): number
	return subscribe(self, nil, fn, false)
end

-- Removes a subscription. Returns true if the token was active.
function Bus.off(self: Bus, token: number): boolean
	local sub = self._by_token[token]
	if sub == nil then
		return false
	end
	sub.active = false
	self._by_token[token] = nil
	local index = table.find(self._subs, sub)
	if index then
		table.remove(self._subs, index)
	end
	return true
end

-- Number of active subscriptions, for one name (on_any ones included) or overall.
function Bus.count(self: Bus, name: string?): number
	local n = 0
	for _, sub in self._subs do
		if name == nil or sub.name == nil or sub.name == name then
			n += 1
		end
	end
	return n
end

-- Delivers payload to the handlers of `name` and to on_any handlers.
-- Returns the number of handlers that ran without error.
function Bus.emit(self: Bus, name: string, payload: any?): number
	if type(name) ~= "string" or #name == 0 then
		error("event name must be a non-empty string", 2)
	end
	if self._depth >= events.MAX_DEPTH then
		if self._on_error then
			pcall(self._on_error, "event depth limit reached; dropped " .. name, name)
		end
		return 0
	end
	deep_freeze(payload)
	local snapshot = table.clone(self._subs)
	local delivered = 0
	self._depth += 1
	for _, sub in snapshot do
		if sub.active and (sub.name == nil or sub.name == name) then
			if sub.once then
				self:off(sub.token)
			end
			local ok, err = pcall(sub.fn, payload, name)
			if ok then
				delivered += 1
			elseif self._on_error then
				pcall(self._on_error, tostring(err), name)
			end
		end
	end
	self._depth -= 1
	return delivered
end

return table.freeze(events)
