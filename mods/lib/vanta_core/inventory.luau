--!strict
-- vanta_core/inventory: slot inventory with stacks, a weight limit and a slot limit.
-- Pure Luau, no natives (D-003).
--
--   local inventory = require("vanta_core/inventory")
--   local inv = inventory.new(registry, { id = "player", slots = 20, max_weight = 30, bus = bus })
--   local ok, code, detail = inv:add("water_bottle", 3)
--
-- Every operation that changes contents is atomic: it checks everything first and either
-- applies all of it or returns `false, code, detail` with nothing changed. Codes are stable
-- strings (see inventory.CODES); detail is a human-readable message.
--
-- Rules:
-- * add fills existing stacks of the item first (lowest slot first), then empty slots.
-- * remove takes from the highest slot first.
-- * move onto an empty slot moves; onto the same item merges (must fit whole); moving a whole
--   stack onto a different item swaps the two slots.
-- * the weight check uses a small tolerance (WEIGHT_EPSILON) for float sums.
-- After a change, events are emitted on the optional bus: item_added / item_removed
-- { inventory, item, count, reason, peer? } and inventory_changed { inventory, reason, slots }.
-- Payloads are fresh tables (the bus freezes them).
--
-- Constructor misuse (bad options) raises an error: it is a programming error, not game data.

local inventory = {}

inventory.MAX_SLOTS = 256
inventory.MAX_COUNT = 1000000
inventory.WEIGHT_EPSILON = 1e-6

inventory.CODES = table.freeze({
	invalid_count = "count must be an integer from 1 to MAX_COUNT",
	unknown_item = "the item id is not in the registry",
	over_weight = "the change would exceed max_weight",
	no_space = "not enough free slots or stack room",
	not_enough = "fewer items than requested",
	invalid_slot = "slot must be an integer from 1 to the inventory size",
	empty_slot = "the slot holds nothing",
	same_slot = "source and destination slot are the same",
	stack_full = "the destination stack cannot take that many",
	slot_occupied = "the destination holds a different item and the move is partial",
	same_inventory = "source and target are the same inventory",
	invalid_target = "target is not an inventory",
	invalid_entries = "loaded entries are malformed, out of range or over a limit",
})

type Stack = { item: string, count: number }
export type Entry = { slot: number, item: string, count: number }

local Inventory = {}
Inventory.__index = Inventory

export type Inventory = typeof(setmetatable(
	{} :: {
		id: string,
		_registry: any,
		_size: number,
		_max_weight: number?,
		_slots: { [number]: Stack },
		_bus: any,
	},
	Inventory
))

local function is_integer(n: any, low: number, high: number): boolean
	return type(n) == "number" and n == math.floor(n) and n >= low and n <= high
end

function inventory.new(registry: any, options: any): Inventory
	if type(registry) ~= "table" or type(registry.get) ~= "function" then
		error("inventory.new: registry must be an item registry (vanta_core/items)", 2)
	end
	local opts = options or {}
	local id = opts.id or "inventory"
	if type(id) ~= "string" or #id == 0 or #id > 64 then
		error("inventory.new: id must be a string of 1..64 bytes", 2)
	end
	if not is_integer(opts.slots, 1, inventory.MAX_SLOTS) then
		error("inventory.new: slots must be an integer from 1 to " .. inventory.MAX_SLOTS, 2)
	end
	local max_weight = opts.max_weight
	if max_weight ~= nil and (type(max_weight) ~= "number" or max_weight ~= max_weight or max_weight < 0 or max_weight == math.huge) then
		error("inventory.new: max_weight must be nil (no limit) or a finite number >= 0", 2)
	end
	if opts.bus ~= nil and (type(opts.bus) ~= "table" or type(opts.bus.emit) ~= "function") then
		error("inventory.new: bus must be an event bus (vanta_core/events)", 2)
	end
	return setmetatable({
		id = id,
		_registry = registry,
		_size = opts.slots,
		_max_weight = max_weight,
		_slots = {},
		_bus = opts.bus,
	}, Inventory)
end

function inventory.is_inventory(value: any): boolean
	return type(value) == "table" and getmetatable(value) == Inventory
end

-- Queries ---------------------------------------------------------------------------------

function Inventory.size(self: Inventory): number
	return self._size
end

function Inventory.max_weight(self: Inventory): number?
	return self._max_weight
end

function Inventory.weight(self: Inventory): number
	local total = 0
	for _, stack in self._slots do
		local def = self._registry:get(stack.item)
		total += (def and def.weight or 0) * stack.count
	end
	return total
end

function Inventory.count(self: Inventory, item_id: string): number
	local total = 0
	for _, stack in self._slots do
		if stack.item == item_id then
			total += stack.count
		end
	end
	return total
end

function Inventory.has(self: Inventory, item_id: string, count: number?): boolean
	return self:count(item_id) >= (count or 1)
end

function Inventory.get_slot(self: Inventory, slot: number): Stack?
	local stack = self._slots[slot]
	return stack and { item = stack.item, count = stack.count } or nil
end

function Inventory.free_slots(self: Inventory): number
	local used = 0
	for _ in self._slots do
		used += 1
	end
	return self._size - used
end

function Inventory.is_empty(self: Inventory): boolean
	return next(self._slots) == nil
end

-- Occupied slots in ascending order: { { slot, item, count }, ... } (copies).
function Inventory.list(self: Inventory): { Entry }
	local out: { Entry } = {}
	for slot = 1, self._size do
		local stack = self._slots[slot]
		if stack then
			table.insert(out, { slot = slot, item = stack.item, count = stack.count })
		end
	end
	return out
end

-- { [item_id] = total count }.
function Inventory.totals(self: Inventory): { [string]: number }
	local out = {}
	for _, stack in self._slots do
		out[stack.item] = (out[stack.item] or 0) + stack.count
	end
	return out
end

-- Slots holding item_id, ascending.
function Inventory.find(self: Inventory, item_id: string): { number }
	local out = {}
	for slot = 1, self._size do
		local stack = self._slots[slot]
		if stack and stack.item == item_id then
			table.insert(out, slot)
		end
	end
	return out
end

-- Planning (no mutation) -------------------------------------------------------------------

type Placement = { slot: number, count: number }

local function fits_weight(self: Inventory, extra: number): (boolean, number)
	if self._max_weight == nil then
		return true, math.huge
	end
	local current = self:weight()
	local available = (self._max_weight :: number) - current
	return extra <= available + inventory.WEIGHT_EPSILON, available
end

-- Where `count` units of item would go, or nil if they do not fit in slots.
local function plan_add(self: Inventory, item_id: string, max_stack: number, count: number): { Placement }?
	local remaining = count
	local plan: { Placement } = {}
	for slot = 1, self._size do
		if remaining == 0 then
			break
		end
		local stack = self._slots[slot]
		if stack and stack.item == item_id and stack.count < max_stack then
			local put = math.min(max_stack - stack.count, remaining)
			table.insert(plan, { slot = slot, count = put })
			remaining -= put
		end
	end
	for slot = 1, self._size do
		if remaining == 0 then
			break
		end
		if self._slots[slot] == nil then
			local put = math.min(max_stack, remaining)
			table.insert(plan, { slot = slot, count = put })
			remaining -= put
		end
	end
	return if remaining == 0 then plan else nil
end

local function check_add(self: Inventory, item_id: any, count: any): (any, string?, string?)
	if not is_integer(count, 1, inventory.MAX_COUNT) then
		return nil, "invalid_count", "count must be an integer from 1 to " .. inventory.MAX_COUNT
	end
	local def = type(item_id) == "string" and self._registry:get(item_id) or nil
	if def == nil then
		return nil, "unknown_item", tostring(item_id) .. " is not a defined item"
	end
	local ok, available = fits_weight(self, def.weight * count)
	if not ok then
		return nil, "over_weight", string.format("%s x%d weighs %g, only %g left", item_id, count, def.weight * count, math.max(available, 0))
	end
	local plan = plan_add(self, item_id, def.max_stack, count)
	if plan == nil then
		return nil, "no_space", string.format("no room for %s x%d in %s", item_id, count, self.id)
	end
	return plan, nil, nil
end

-- Where `count` units would be taken from (highest slot first), or nil if not enough.
local function plan_remove(self: Inventory, item_id: string, count: number): { Placement }?
	local remaining = count
	local plan: { Placement } = {}
	for slot = self._size, 1, -1 do
		if remaining == 0 then
			break
		end
		local stack = self._slots[slot]
		if stack and stack.item == item_id then
			local take = math.min(stack.count, remaining)
			table.insert(plan, { slot = slot, count = take })
			remaining -= take
		end
	end
	return if remaining == 0 then plan else nil
end

local function check_remove(self: Inventory, item_id: any, count: any): (any, string?, string?)
	if not is_integer(count, 1, inventory.MAX_COUNT) then
		return nil, "invalid_count", "count must be an integer from 1 to " .. inventory.MAX_COUNT
	end
	if type(item_id) ~= "string" or self._registry:get(item_id) == nil then
		return nil, "unknown_item", tostring(item_id) .. " is not a defined item"
	end
	local plan = plan_remove(self, item_id, count)
	if plan == nil then
		return nil, "not_enough", string.format("%s has %d %s, %d requested", self.id, self:count(item_id), item_id, count)
	end
	return plan, nil, nil
end

-- Returns true, or false, code, detail. Never changes anything.
function Inventory.can_add(self: Inventory, item_id: string, count: number): (boolean, string?, string?)
	local plan, code, detail = check_add(self, item_id, count)
	return plan ~= nil, code, detail
end

function Inventory.can_remove(self: Inventory, item_id: string, count: number): (boolean, string?, string?)
	local plan, code, detail = check_remove(self, item_id, count)
	return plan ~= nil, code, detail
end

-- How many units of item_id could be added right now (weight and slots); 0 if unknown.
function Inventory.max_addable(self: Inventory, item_id: string): number
	local def = self._registry:get(item_id)
	if def == nil then
		return 0
	end
	local by_slots = 0
	for slot = 1, self._size do
		local stack = self._slots[slot]
		if stack == nil then
			by_slots += def.max_stack
		elseif stack.item == item_id then
			by_slots += math.max(def.max_stack - stack.count, 0)
		end
	end
	local limit = math.min(by_slots, inventory.MAX_COUNT)
	if self._max_weight ~= nil and def.weight > 0 then
		local _, available = fits_weight(self, 0)
		limit = math.min(limit, math.max(math.floor((available + inventory.WEIGHT_EPSILON) / def.weight), 0))
	end
	return limit
end

-- Mutation ---------------------------------------------------------------------------------

local function emit(self: Inventory, name: string, payload: any)
	if self._bus then
		self._bus:emit(name, payload)
	end
end

local function slots_of(plan: { Placement }): { number }
	local out = {}
	for _, p in plan do
		table.insert(out, p.slot)
	end
	table.sort(out)
	return out
end

local function apply_add(self: Inventory, item_id: string, plan: { Placement })
	for _, p in plan do
		local stack = self._slots[p.slot]
		if stack then
			stack.count += p.count
		else
			self._slots[p.slot] = { item = item_id, count = p.count }
		end
	end
end

local function apply_remove(self: Inventory, plan: { Placement })
	for _, p in plan do
		local stack = self._slots[p.slot]
		stack.count -= p.count
		if stack.count == 0 then
			self._slots[p.slot] = nil
		end
	end
end

-- Adds count units of item_id. Returns true, slots_changed; or false, code, detail.
function Inventory.add(self: Inventory, item_id: string, count: number): (boolean, any, string?)
	local plan, code, detail = check_add(self, item_id, count)
	if plan == nil then
		return false, code, detail
	end
	apply_add(self, item_id, plan)
	local slots = slots_of(plan)
	emit(self, "item_added", { inventory = self.id, item = item_id, count = count, reason = "add" })
	emit(self, "inventory_changed", { inventory = self.id, reason = "add", slots = table.clone(slots) })
	return true, slots, nil
end

-- Removes count units of item_id. Returns true, slots_changed; or false, code, detail.
function Inventory.remove(self: Inventory, item_id: string, count: number): (boolean, any, string?)
	local plan, code, detail = check_remove(self, item_id, count)
	if plan == nil then
		return false, code, detail
	end
	apply_remove(self, plan)
	local slots = slots_of(plan)
	emit(self, "item_removed", { inventory = self.id, item = item_id, count = count, reason = "remove" })
	emit(self, "inventory_changed", { inventory = self.id, reason = "remove", slots = table.clone(slots) })
	return true, slots, nil
end

local function check_slot(self: Inventory, slot: any): (boolean, string?, string?)
	if not is_integer(slot, 1, self._size) then
		return false, "invalid_slot", "slot " .. tostring(slot) .. " is outside 1.." .. self._size
	end
	return true, nil, nil
end

-- Removes count units (default: the whole stack) from one slot.
-- Returns true, { item, count }; or false, code, detail.
function Inventory.remove_from_slot(self: Inventory, slot: number, count: number?): (boolean, any, string?)
	local ok, code, detail = check_slot(self, slot)
	if not ok then
		return false, code, detail
	end
	local stack = self._slots[slot]
	if stack == nil then
		return false, "empty_slot", "slot " .. slot .. " is empty"
	end
	local amount = if count == nil then stack.count else count
	if not is_integer(amount, 1, inventory.MAX_COUNT) then
		return false, "invalid_count", "count must be an integer from 1 to " .. inventory.MAX_COUNT
	end
	if amount > stack.count then
		return false, "not_enough", string.format("slot %d holds %d, %d requested", slot, stack.count, amount)
	end
	local item_id = stack.item
	apply_remove(self, { { slot = slot, count = amount } })
	emit(self, "item_removed", { inventory = self.id, item = item_id, count = amount, reason = "remove" })
	emit(self, "inventory_changed", { inventory = self.id, reason = "remove", slots = { slot } })
	return true, { item = item_id, count = amount }, nil
end

-- Moves count units (default: the whole stack) from one slot to another.
-- Returns true; or false, code, detail.
function Inventory.move(self: Inventory, from: number, to: number, count: number?): (boolean, string?, string?)
	local ok, code, detail = check_slot(self, from)
	if not ok then
		return false, code, detail
	end
	ok, code, detail = check_slot(self, to)
	if not ok then
		return false, code, detail
	end
	if from == to then
		return false, "same_slot", "cannot move slot " .. from .. " onto itself"
	end
	local src = self._slots[from]
	if src == nil then
		return false, "empty_slot", "slot " .. from .. " is empty"
	end
	local amount = if count == nil then src.count else count
	if not is_integer(amount, 1, inventory.MAX_COUNT) then
		return false, "invalid_count", "count must be an integer from 1 to " .. inventory.MAX_COUNT
	end
	if amount > src.count then
		return false, "not_enough", string.format("slot %d holds %d, %d requested", from, src.count, amount)
	end
	local dst = self._slots[to]
	if dst == nil then
		if amount == src.count then
			self._slots[to] = src
			self._slots[from] = nil
		else
			src.count -= amount
			self._slots[to] = { item = src.item, count = amount }
		end
	elseif dst.item == src.item then
		local def = self._registry:get(src.item)
		local room = (def and def.max_stack or 0) - dst.count
		if amount > room then
			return false, "stack_full", string.format("slot %d can take %d more %s, %d requested", to, math.max(room, 0), src.item, amount)
		end
		dst.count += amount
		src.count -= amount
		if src.count == 0 then
			self._slots[from] = nil
		end
	elseif amount == src.count then
		self._slots[from], self._slots[to] = dst, src
	else
		return false, "slot_occupied", string.format("slot %d holds %s; only a whole stack can swap", to, dst.item)
	end
	emit(self, "inventory_changed", { inventory = self.id, reason = "move", slots = { math.min(from, to), math.max(from, to) } })
	return true, nil, nil
end

-- Moves count units of item_id from this inventory to target, all or nothing.
-- Returns true; or false, code, detail (code from the side that refused).
function Inventory.transfer(self: Inventory, target: Inventory, item_id: string, count: number): (boolean, string?, string?)
	if not inventory.is_inventory(target) then
		return false, "invalid_target", "target is not an inventory"
	end
	if rawequal(target, self) then
		return false, "same_inventory", "cannot transfer " .. self.id .. " into itself"
	end
	local take, code, detail = check_remove(self, item_id, count)
	if take == nil then
		return false, code, detail
	end
	local put
	put, code, detail = check_add(target, item_id, count)
	if put == nil then
		return false, code, detail
	end
	apply_remove(self, take)
	apply_add(target, item_id, put)
	emit(self, "item_removed", { inventory = self.id, item = item_id, count = count, reason = "transfer", peer = target.id })
	emit(self, "inventory_changed", { inventory = self.id, reason = "transfer", slots = slots_of(take) })
	emit(target, "item_added", { inventory = target.id, item = item_id, count = count, reason = "transfer", peer = self.id })
	emit(target, "inventory_changed", { inventory = target.id, reason = "transfer", slots = slots_of(put) })
	return true, nil, nil
end

-- Empties the inventory. Emits one item_removed per item id, then inventory_changed.
function Inventory.clear(self: Inventory): boolean
	if self:is_empty() then
		return true
	end
	local totals = self:totals()
	local slots = {}
	for slot in self._slots do
		table.insert(slots, slot)
	end
	table.sort(slots)
	table.clear(self._slots)
	local ids = {}
	for item_id in totals do
		table.insert(ids, item_id)
	end
	table.sort(ids)
	for _, item_id in ids do
		emit(self, "item_removed", { inventory = self.id, item = item_id, count = totals[item_id], reason = "clear" })
	end
	emit(self, "inventory_changed", { inventory = self.id, reason = "clear", slots = slots })
	return true
end

-- Replaces the whole contents with entries ({ slot, item, count }), all or nothing.
-- Every entry is checked against this inventory's size, the registry, max_stack and
-- max_weight. options.drop_unknown = true skips entries whose item is not defined (they are
-- returned in the report) instead of refusing the load.
-- Returns true, report { loaded, dropped = { Entry } }; or false, code, detail.
function Inventory.load_entries(self: Inventory, entries: any, options: any): (boolean, any, string?)
	local drop_unknown = options and options.drop_unknown == true
	if type(entries) ~= "table" then
		return false, "invalid_entries", "entries must be an array"
	end
	local staged: { [number]: Stack } = {}
	local dropped: { Entry } = {}
	local loaded = 0
	local total_weight = 0
	for index, entry in ipairs(entries) do
		if type(entry) ~= "table" then
			return false, "invalid_entries", "entry " .. index .. " is not a table"
		end
		local record = entry :: any
		local slot, item_id, count = record.slot, record.item, record.count
		if not is_integer(slot, 1, self._size) then
			return false, "invalid_entries", string.format("entry %d: slot %s is outside 1..%d", index, tostring(slot), self._size)
		end
		if staged[slot] ~= nil then
			return false, "invalid_entries", string.format("entry %d: slot %d appears twice", index, slot)
		end
		if not is_integer(count, 1, inventory.MAX_COUNT) then
			return false, "invalid_entries", string.format("entry %d: invalid count %s", index, tostring(count))
		end
		local def = type(item_id) == "string" and self._registry:get(item_id) or nil
		if def == nil then
			if not drop_unknown then
				return false, "unknown_item", string.format("entry %d: %s is not a defined item", index, tostring(item_id))
			end
			table.insert(dropped, { slot = slot, item = tostring(item_id), count = count })
		else
			if count > def.max_stack then
				return false, "invalid_entries", string.format("entry %d: %d %s is over max_stack %d", index, count, item_id, def.max_stack)
			end
			staged[slot] = { item = item_id, count = count }
			total_weight += def.weight * count
			loaded += 1
		end
	end
	if self._max_weight ~= nil and total_weight > (self._max_weight :: number) + inventory.WEIGHT_EPSILON then
		return false, "over_weight", string.format("loaded contents weigh %g, max_weight is %g", total_weight, self._max_weight :: number)
	end
	local touched = {}
	for slot in self._slots do
		touched[slot] = true
	end
	for slot in staged do
		touched[slot] = true
	end
	self._slots = staged
	local slots = {}
	for slot in touched do
		table.insert(slots, slot)
	end
	table.sort(slots)
	emit(self, "inventory_changed", { inventory = self.id, reason = "load", slots = slots })
	return true, { loaded = loaded, dropped = dropped }, nil
end

return table.freeze(inventory)
