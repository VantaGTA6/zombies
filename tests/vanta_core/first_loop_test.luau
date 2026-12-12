-- The first playable loop, end to end, through the public facade: a loot container hands
-- items to the player, the player consumes one, the state is saved to vise.storage and read
-- back by a fresh copy of the mod (what a script reload does). The code under "mod" mirrors
-- the example in mods/lib/vanta_core/README.md.
local t = require("testkit")
local core = require("vanta_core")

-- mod -------------------------------------------------------------------------------------
local function start_mod()
	local reg = core.items.new()
	assert(reg:define_many({
		{ id = "water_bottle", name = "Water bottle", weight = 0.5, max_stack = 5, tags = { "drink", "consumable" } },
		{ id = "bandage", name = "Bandage", weight = 0.1, max_stack = 10, tags = { "medical", "consumable" } },
		{ id = "scrap", name = "Scrap metal", weight = 1, max_stack = 50 },
	}))

	local bus = core.events.new({ on_error = function(message, name)
		vise.log("[survival] handler error on " .. name .. ": " .. message)
	end })
	bus:on("item_added", function(e)
		vise.log(string.format("[survival] +%d %s into %s (%s)", e.count, e.item, e.inventory, e.reason))
	end)

	local store = core.persistence.vise_store(vise.storage)
	local player = core.inventory.new(reg, { id = "player", slots = 12, max_weight = 25, bus = bus })
	local ok, code = core.persistence.load_inventory(store, "player", player)
	if not ok and code ~= "not_found" then
		vise.log("[survival] player inventory not loaded: " .. tostring(code))
	end

	-- Moves everything that fits from one inventory to another; returns what moved.
	local function take_all(from, to)
		local moved = {}
		local totals = from:totals()
		local ids = {}
		for id in totals do
			table.insert(ids, id)
		end
		table.sort(ids)
		for _, id in ids do
			local n = math.min(totals[id], to:max_addable(id))
			if n > 0 and from:transfer(to, id, n) then
				moved[id] = n
			end
		end
		return moved
	end

	local function consume(inv, item_id)
		if not reg:has_tag(item_id, "consumable") then
			return false, "not_consumable"
		end
		local removed, why = inv:remove(item_id, 1)
		if not removed then
			return false, why
		end
		bus:emit("item_consumed", { inventory = inv.id, item = item_id })
		return true
	end

	return {
		reg = reg,
		bus = bus,
		store = store,
		player = player,
		take_all = take_all,
		consume = consume,
		save = function()
			return core.persistence.save_inventory(store, "player", player)
		end,
	}
end
-- end of mod ------------------------------------------------------------------------------

t.test("facade exposes the four modules and a version", function()
	t.eq(type(core.VERSION), "string")
	t.eq(type(core.items.new), "function")
	t.eq(type(core.inventory.new), "function")
	t.eq(type(core.events.new), "function")
	t.eq(type(core.persistence.vise_store), "function")
end)

t.test("loot -> take -> consume -> save -> reload", function()
	local mod = start_mod()
	t.truthy(mod.player:is_empty(), "a new player starts empty")

	-- a loot container spawns with items
	local crate = core.inventory.new(mod.reg, { id = "crate_1", slots = 6, bus = mod.bus })
	t.eq((crate:add("water_bottle", 2)), true)
	t.eq((crate:add("bandage", 3)), true)

	local consumed = {}
	mod.bus:on("item_consumed", function(e)
		table.insert(consumed, e.item)
	end)

	-- the player takes everything
	t.eq(mod.take_all(crate, mod.player), { bandage = 3, water_bottle = 2 })
	t.truthy(crate:is_empty())
	t.eq(mod.player:totals(), { bandage = 3, water_bottle = 2 })

	-- and drinks one bottle
	t.eq(mod.consume(mod.player, "water_bottle"), true)
	t.eq(mod.player:count("water_bottle"), 1)
	t.eq(consumed, { "water_bottle" })

	-- non-consumables and missing items are refused without changes
	mod.player:add("scrap", 1)
	t.fails_with("not_consumable", mod.consume(mod.player, "scrap"))
	mod.player:remove("scrap", 1)
	mod.consume(mod.player, "water_bottle")
	t.fails_with("not_enough", mod.consume(mod.player, "water_bottle"))

	t.eq((mod.save()), true)
	t.eq(vise.storage.get("vc:player"), "vc1|1=bandage*3")
	t.truthy(table.find(vise.logs, "[survival] +3 bandage into player (transfer)"), "transfer logged")

	-- a script reload builds everything again from storage
	local reloaded = start_mod()
	t.eq(reloaded.player:list(), mod.player:list())
end)

t.test("take_all leaves behind what does not fit", function()
	vise.storage.clear() -- the previous test saved a player with 3 bandages (0.3 weight)
	local mod = start_mod()
	local crate = core.inventory.new(mod.reg, { id = "crate_2", slots = 4 })
	crate:add("scrap", 30) -- 30 > max_weight 25
	t.eq(mod.take_all(crate, mod.player), { scrap = 25 })
	t.eq(crate:count("scrap"), 5)
	t.near(mod.player:weight(), 25)
end)

t.test("a corrupt save is reported and the player starts empty", function()
	vise.storage.set("vc:player", "not a record")
	local mod = start_mod()
	t.truthy(mod.player:is_empty())
	t.truthy(table.find(vise.logs, "[survival] player inventory not loaded: corrupt"), "corruption logged")
end)

return t.finish()
