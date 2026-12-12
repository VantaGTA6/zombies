-- vanta_core/inventory: stacks, limits, atomic operations, events.
local t = require("testkit")
local inventory = require("vanta_core/inventory")
local events = require("vanta_core/events")
local sample = require("sample_items")

local function new_inv(options: { [string]: any }?)
	local opts = { id = "player", slots = 4, max_weight = 10 }
	for k, v in options or {} do
		opts[k] = v
	end
	if opts.unlimited then -- a nil in the overrides table cannot replace the default
		opts.max_weight = nil
		opts.unlimited = nil
	end
	return inventory.new(sample.registry(), opts)
end

-- Records every event of a bus as { name, payload }.
local function recorder()
	local bus = events.new({ on_error = function(message)
		error("handler failed: " .. message)
	end })
	local seen = {}
	bus:on_any(function(payload, name)
		table.insert(seen, { name = name, payload = payload })
	end)
	return bus, seen
end

-- Snapshot for "nothing changed" checks.
local function snapshot(inv)
	return { list = inv:list(), weight = inv:weight() }
end

t.test("constructor rejects bad options", function()
	local reg = sample.registry()
	t.raises("registry", function()
		inventory.new(nil, { slots = 1 })
	end)
	t.raises("slots", function()
		inventory.new(reg, { slots = 0 })
	end)
	t.raises("slots", function()
		inventory.new(reg, { slots = inventory.MAX_SLOTS + 1 })
	end)
	t.raises("slots", function()
		inventory.new(reg, { slots = 2.5 })
	end)
	t.raises("max_weight", function()
		inventory.new(reg, { slots = 1, max_weight = -1 })
	end)
	t.raises("bus", function()
		inventory.new(reg, { slots = 1, bus = {} })
	end)
end)

t.test("a new inventory is empty", function()
	local inv = new_inv()
	t.truthy(inv:is_empty())
	t.eq(inv:size(), 4)
	t.eq(inv:free_slots(), 4)
	t.eq(inv:weight(), 0)
	t.eq(inv:max_weight(), 10)
	t.eq(inv:list(), {})
	t.eq(inv:count("water_bottle"), 0)
end)

t.test("add stacks into existing stacks first, then empty slots", function()
	local inv = new_inv()
	t.eq((inv:add("water_bottle", 3)), true)
	t.eq(inv:list(), { { slot = 1, item = "water_bottle", count = 3 } })
	local ok, slots = inv:add("water_bottle", 4)
	t.eq(ok, true)
	t.eq(slots, { 1, 2 })
	t.eq(inv:list(), {
		{ slot = 1, item = "water_bottle", count = 5 },
		{ slot = 2, item = "water_bottle", count = 2 },
	})
	t.eq(inv:count("water_bottle"), 7)
	t.near(inv:weight(), 3.5)
	t.eq(inv:free_slots(), 2)
	t.truthy(inv:has("water_bottle", 7))
	t.falsy(inv:has("water_bottle", 8))
end)

t.test("add fills a gap left by a removed stack", function()
	local inv = new_inv()
	inv:add("scrap", 1)
	inv:add("bandage", 1)
	inv:remove("scrap", 1)
	inv:add("note", 1)
	t.eq(inv:get_slot(1), { item = "note", count = 1 })
	t.eq(inv:get_slot(2), { item = "bandage", count = 1 })
end)

t.test("a full stack spills into a new slot; no room means no_space and no change", function()
	local inv = new_inv({ slots = 2, unlimited = true })
	inv:add("jerry_can", 2) -- max_stack 1: two slots
	t.eq(inv:free_slots(), 0)
	local before = snapshot(inv)
	t.fails_with("no_space", inv:add("jerry_can", 1))
	t.fails_with("no_space", inv:add("note", 1))
	t.eq(snapshot(inv), before)
end)

t.test("add is all or nothing when only part would fit", function()
	local inv = new_inv({ slots = 1, unlimited = true })
	inv:add("water_bottle", 4)
	local before = snapshot(inv)
	t.fails_with("no_space", inv:add("water_bottle", 2)) -- only 1 more fits
	t.eq(snapshot(inv), before)
	t.eq((inv:add("water_bottle", 1)), true)
	t.eq(inv:count("water_bottle"), 5)
end)

t.test("weight limit: exactly at the limit is fine, one more is over_weight", function()
	local inv = new_inv({ slots = 10, max_weight = 8 })
	t.eq((inv:add("jerry_can", 2)), true) -- 8.0
	t.near(inv:weight(), 8)
	local before = snapshot(inv)
	t.fails_with("over_weight", inv:add("bandage", 1))
	t.eq(snapshot(inv), before)
	t.eq((inv:add("note", 1)), true, "weightless items still fit")
end)

t.test("float weights sum without spurious over_weight", function()
	local inv = new_inv({ slots = 10, max_weight = 1 })
	t.eq((inv:add("bandage", 10)), true) -- 10 x 0.1 = 1.0 in floats
	t.fails_with("over_weight", inv:add("bandage", 1))
end)

t.test("no max_weight means no weight limit", function()
	local inv = new_inv({ slots = 2, unlimited = true })
	t.eq((inv:add("scrap", 100)), true)
	t.eq(inv:max_weight(), nil)
end)

t.test("invalid counts and unknown items are refused", function()
	local inv = new_inv()
	for _, count in { 0, -1, 1.5, 0 / 0, math.huge, "1", inventory.MAX_COUNT + 1 } do
		t.fails_with("invalid_count", inv:add("water_bottle", count :: any))
		t.fails_with("invalid_count", inv:remove("water_bottle", count :: any))
	end
	t.fails_with("unknown_item", inv:add("plutonium", 1))
	t.fails_with("unknown_item", inv:add(nil :: any, 1))
	t.fails_with("unknown_item", inv:remove("plutonium", 1))
	t.truthy(inv:is_empty())
end)

t.test("can_add and can_remove answer without changing anything", function()
	local inv = new_inv({ slots = 1, max_weight = 10 })
	t.eq((inv:can_add("water_bottle", 5)), true)
	t.fails_with("no_space", inv:can_add("water_bottle", 6))
	t.fails_with("over_weight", inv:can_add("jerry_can", 3))
	t.fails_with("not_enough", inv:can_remove("water_bottle", 1))
	t.truthy(inv:is_empty())
end)

t.test("max_addable takes slots, stack room and weight into account", function()
	local inv = new_inv({ slots = 2, max_weight = 2 })
	t.eq(inv:max_addable("water_bottle"), 4) -- weight: 2 / 0.5
	t.eq(inv:max_addable("bandage"), 20) -- slots: 2 x 10 (weight would allow 20)
	t.eq(inv:max_addable("jerry_can"), 0) -- 4 > 2
	t.eq(inv:max_addable("note"), 2) -- weightless, max_stack 1
	t.eq(inv:max_addable("plutonium"), 0)
	inv:add("water_bottle", 1)
	t.eq(inv:max_addable("water_bottle"), 3)
	t.eq(inv:max_addable("bandage"), 10, "one slot left")
end)

t.test("remove takes from the highest slot first", function()
	local inv = new_inv({ unlimited = true })
	inv:add("water_bottle", 12) -- 5, 5, 2
	local ok, slots = inv:remove("water_bottle", 3)
	t.eq(ok, true)
	t.eq(slots, { 2, 3 })
	t.eq(inv:list(), {
		{ slot = 1, item = "water_bottle", count = 5 },
		{ slot = 2, item = "water_bottle", count = 4 },
	})
end)

t.test("remove more than held is not_enough and changes nothing", function()
	local inv = new_inv()
	inv:add("bandage", 3)
	local before = snapshot(inv)
	t.fails_with("not_enough", inv:remove("bandage", 4))
	t.fails_with("not_enough", inv:remove("scrap", 1))
	t.eq(snapshot(inv), before)
	t.eq((inv:remove("bandage", 3)), true)
	t.truthy(inv:is_empty())
end)

t.test("remove_from_slot takes from one slot only", function()
	local inv = new_inv({ unlimited = true })
	inv:add("water_bottle", 7) -- 5, 2
	local ok, taken = inv:remove_from_slot(1, 2)
	t.eq(ok, true)
	t.eq(taken, { item = "water_bottle", count = 2 })
	t.eq(inv:get_slot(1), { item = "water_bottle", count = 3 })
	ok, taken = inv:remove_from_slot(2)
	t.eq(taken, { item = "water_bottle", count = 2 })
	t.eq(inv:get_slot(2), nil)
	t.fails_with("empty_slot", inv:remove_from_slot(2))
	t.fails_with("invalid_slot", inv:remove_from_slot(0))
	t.fails_with("invalid_slot", inv:remove_from_slot(5))
	t.fails_with("not_enough", inv:remove_from_slot(1, 4))
	t.fails_with("invalid_count", inv:remove_from_slot(1, 0))
	t.eq(inv:get_slot(1), { item = "water_bottle", count = 3 })
end)

t.test("move to an empty slot, whole or split", function()
	local inv = new_inv()
	inv:add("bandage", 6)
	t.eq((inv:move(1, 3)), true)
	t.eq(inv:get_slot(1), nil)
	t.eq(inv:get_slot(3), { item = "bandage", count = 6 })
	t.eq((inv:move(3, 4, 2)), true)
	t.eq(inv:get_slot(3), { item = "bandage", count = 4 })
	t.eq(inv:get_slot(4), { item = "bandage", count = 2 })
end)

t.test("move merges the same item only when it fits whole", function()
	local inv = new_inv({ unlimited = true })
	inv:add("water_bottle", 5)
	inv:move(1, 2, 2) -- 3 | 2
	t.eq((inv:move(2, 1, 1)), true) -- 4 | 1
	t.eq(inv:get_slot(1), { item = "water_bottle", count = 4 })
	t.eq(inv:get_slot(2), { item = "water_bottle", count = 1 })
	inv:add("water_bottle", 4) -- slot1 5, slot2 4
	local before = snapshot(inv)
	t.fails_with("stack_full", inv:move(2, 1))
	t.eq(snapshot(inv), before)
	t.eq((inv:move(1, 2, 1)), true) -- 4 | 5
	t.eq(inv:get_slot(2), { item = "water_bottle", count = 5 })
end)

t.test("moving a whole stack onto another item swaps; a partial one is refused", function()
	local inv = new_inv()
	inv:add("bandage", 4)
	inv:add("scrap", 2)
	t.eq((inv:move(1, 2)), true)
	t.eq(inv:get_slot(1), { item = "scrap", count = 2 })
	t.eq(inv:get_slot(2), { item = "bandage", count = 4 })
	local before = snapshot(inv)
	t.fails_with("slot_occupied", inv:move(2, 1, 1))
	t.eq(snapshot(inv), before)
end)

t.test("move validates slots and counts", function()
	local inv = new_inv()
	inv:add("bandage", 2)
	t.fails_with("same_slot", inv:move(1, 1))
	t.fails_with("empty_slot", inv:move(2, 1))
	t.fails_with("invalid_slot", inv:move(1, 9))
	t.fails_with("invalid_slot", inv:move(0, 1))
	t.fails_with("invalid_slot", inv:move(1.5 :: any, 1))
	t.fails_with("not_enough", inv:move(1, 2, 3))
	t.fails_with("invalid_count", inv:move(1, 2, 0))
	t.eq(inv:list(), { { slot = 1, item = "bandage", count = 2 } })
end)

t.test("query results are copies", function()
	local inv = new_inv()
	inv:add("bandage", 2)
	local slot = inv:get_slot(1) :: any
	slot.count = 99
	local list = inv:list()
	list[1].count = 99
	t.eq(inv:count("bandage"), 2)
	t.eq(inv:totals(), { bandage = 2 })
	t.eq(inv:find("bandage"), { 1 })
end)

t.test("transfer moves items between inventories atomically", function()
	local reg = sample.registry()
	local crate = inventory.new(reg, { id = "crate", slots = 6 })
	local player = inventory.new(reg, { id = "player", slots = 2, max_weight = 5 })
	crate:add("water_bottle", 3)
	crate:add("jerry_can", 2)
	t.eq((crate:transfer(player, "water_bottle", 2)), true)
	t.eq(crate:count("water_bottle"), 1)
	t.eq(player:count("water_bottle"), 2)

	local crate_before, player_before = snapshot(crate), snapshot(player)
	t.fails_with("over_weight", crate:transfer(player, "jerry_can", 2)) -- 8 > 4 left
	t.fails_with("not_enough", crate:transfer(player, "water_bottle", 5))
	t.fails_with("unknown_item", crate:transfer(player, "plutonium", 1))
	t.fails_with("same_inventory", crate:transfer(crate, "water_bottle", 1))
	t.fails_with("invalid_target", crate:transfer({} :: any, "water_bottle", 1))
	t.eq(snapshot(crate), crate_before)
	t.eq(snapshot(player), player_before)
end)

t.test("transfer refuses when the target has no slot", function()
	local reg = sample.registry()
	local crate = inventory.new(reg, { id = "crate", slots = 2 })
	local player = inventory.new(reg, { id = "player", slots = 1 })
	crate:add("note", 1)
	player:add("scrap", 1)
	t.fails_with("no_space", crate:transfer(player, "note", 1))
	t.eq(crate:count("note"), 1)
end)

t.test("clear empties everything", function()
	local inv = new_inv()
	inv:add("bandage", 2)
	inv:add("scrap", 1)
	t.eq(inv:clear(), true)
	t.truthy(inv:is_empty())
	t.eq(inv:clear(), true, "clearing an empty inventory is fine")
end)

t.test("events: add, remove, move and transfer emit in order with plain payloads", function()
	local reg = sample.registry()
	local bus, seen = recorder()
	local crate = inventory.new(reg, { id = "crate", slots = 4, bus = bus })
	local player = inventory.new(reg, { id = "player", slots = 4, bus = bus })
	crate:add("water_bottle", 7)
	t.eq(seen[1], { name = "item_added", payload = { inventory = "crate", item = "water_bottle", count = 7, reason = "add" } })
	t.eq(seen[2], { name = "inventory_changed", payload = { inventory = "crate", reason = "add", slots = { 1, 2 } } })
	table.clear(seen)

	crate:move(2, 4)
	t.eq(seen, { { name = "inventory_changed", payload = { inventory = "crate", reason = "move", slots = { 2, 4 } } } })
	table.clear(seen)

	crate:transfer(player, "water_bottle", 1)
	t.eq(#seen, 4)
	t.eq(seen[1].payload, { inventory = "crate", item = "water_bottle", count = 1, reason = "transfer", peer = "player" })
	t.eq(seen[3].payload, { inventory = "player", item = "water_bottle", count = 1, reason = "transfer", peer = "crate" })
	table.clear(seen)

	player:remove("water_bottle", 1)
	t.eq(seen[1], { name = "item_removed", payload = { inventory = "player", item = "water_bottle", count = 1, reason = "remove" } })
	table.clear(seen)

	crate:clear()
	t.eq(seen[1].name, "item_removed")
	t.eq(seen[1].payload.count, 6)
	t.eq(seen[1].payload.reason, "clear")
	t.eq(seen[2].payload.slots, { 1, 4 })
end)

t.test("events: a failed operation emits nothing", function()
	local bus, seen = recorder()
	local inv = new_inv({ bus = bus, slots = 1 })
	inv:add("jerry_can", 1)
	table.clear(seen)
	inv:add("jerry_can", 1)
	inv:remove("bandage", 1)
	inv:move(1, 1)
	t.eq(#seen, 0)
end)

t.test("events: a failing handler does not undo or block the operation", function()
	local errors = {}
	local bus = events.new({ on_error = function(message)
		table.insert(errors, message)
	end })
	bus:on("item_added", function()
		error("ui crashed")
	end)
	local inv = new_inv({ bus = bus })
	t.eq((inv:add("bandage", 1)), true)
	t.eq(inv:count("bandage"), 1)
	t.eq(#errors, 1)
	t.truthy(string.find(errors[1], "ui crashed", 1, true))
end)

t.test("events: a handler cannot change the inventory through the payload", function()
	local bus = events.new()
	local mutated = false
	bus:on("inventory_changed", function(payload)
		mutated = pcall(function()
			payload.slots[1] = 99
		end)
	end)
	local inv = new_inv({ bus = bus })
	inv:add("bandage", 1)
	t.falsy(mutated, "payload is frozen")
	t.eq(inv:find("bandage"), { 1 })
end)

t.test("load_entries replaces contents atomically and validates every entry", function()
	local bus, seen = recorder()
	local inv = new_inv({ bus = bus, max_weight = 5 })
	inv:add("scrap", 1)
	table.clear(seen)
	local ok, report = inv:load_entries({ { slot = 3, item = "bandage", count = 4 }, { slot = 1, item = "note", count = 1 } })
	t.eq(ok, true)
	t.eq(report, { loaded = 2, dropped = {} })
	t.eq(inv:list(), { { slot = 1, item = "note", count = 1 }, { slot = 3, item = "bandage", count = 4 } })
	t.eq(seen, { { name = "inventory_changed", payload = { inventory = "player", reason = "load", slots = { 1, 3 } } } })

	local before = snapshot(inv)
	local bad = {
		{ { { slot = 5, item = "note", count = 1 } }, "invalid_entries" },
		{ { { slot = 1, item = "note", count = 1 }, { slot = 1, item = "note", count = 1 } }, "invalid_entries" },
		{ { { slot = 1, item = "note", count = 0 } }, "invalid_entries" },
		{ { { slot = 1, item = "note", count = 2 } }, "invalid_entries" }, -- over max_stack
		{ { { slot = 1, item = "plutonium", count = 1 } }, "unknown_item" },
		{ { { slot = 1, item = "jerry_can", count = 1 }, { slot = 2, item = "jerry_can", count = 1 } }, "over_weight" },
		{ { "junk" }, "invalid_entries" },
		{ "junk", "invalid_entries" },
	}
	for index, case in bad do
		local failed, code = inv:load_entries(case[1] :: any)
		t.eq(failed, false, "case " .. index)
		t.eq(code, case[2], "case " .. index)
	end
	t.eq(snapshot(inv), before)
end)

t.test("load_entries can drop unknown items and report them", function()
	local inv = new_inv()
	local ok, report = inv:load_entries({
		{ slot = 1, item = "bandage", count = 2 },
		{ slot = 2, item = "removed_item", count = 3 },
	}, { drop_unknown = true })
	t.eq(ok, true)
	t.eq(report.loaded, 1)
	t.eq(report.dropped, { { slot = 2, item = "removed_item", count = 3 } })
	t.eq(inv:list(), { { slot = 1, item = "bandage", count = 2 } })
end)

return t.finish()
