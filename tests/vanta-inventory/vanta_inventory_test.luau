-- mods/vanta-inventory/vanta-inventory.luau, the inventory owner script, run whole: the vise
-- mock (runtime pieces), the ui_kit and prompt_helpers stand-ins in tests/support, and two
-- scripted natives (PLAYER_PED_ID, GET_ENTITY_COORDS).
local t = require("testkit")
local vise_mock = require("vise_mock")
local UI = require("ui_kit")
local Prompt = require("prompt_helpers")
local MenuBridge = require("menu_bridge")

local PED = "\1" .. string.rep("\0", 15)
local ALLOWED_NATIVES = { ["PLAYER::PLAYER_PED_ID"] = true, ["ENTITY::GET_ENTITY_COORDS"] = true }

local world: any = { x = 100, y = 200, z = 30, natives_ok = true, calls_at_load = 0 }

-- Starts the script in a fresh VM. `box` keeps the storage file between loads (a reload);
-- `bus` is the cross-script event bus shared with `peer` scripts. Unless `real_delay` is set,
-- CONFIG.ui_start_delay is 0 and one zero-length tick runs after the load, so ui_kit is up
-- (natives called by the load itself are counted in world.calls_at_load first).
local function boot(box: any?, bus: any?, keep_ui: boolean?, edits: { any }?, real_delay: boolean?)
	vise = vise_mock.new({ runtime = true, storage_box = box, event_bus = bus, overlay = world.overlay,
		images = world.images })
	vise.natives["PLAYER::PLAYER_PED_ID"] = function(sig)
		assert(sig == "->h", "PLAYER_PED_ID signature")
		if not world.natives_ok then
			error("vise.native.call failed: unavailable")
		end
		return PED
	end
	vise.natives["ENTITY::GET_ENTITY_COORDS"] = function(sig, ped, flag)
		assert(sig == "h,b->v3" and ped == PED and flag == true, "GET_ENTITY_COORDS arguments")
		return world.x, world.y, world.z
	end
	if not keep_ui then
		UI._reset()
	end
	Prompt._reset()
	MenuBridge._reset()
	local all = table.clone(edits or {})
	if not real_delay then
		table.insert(all, { "ui_start_delay = 45,", "ui_start_delay = 0," })
	end
	local mod = load_mod_script("vanta-inventory", all)
	world.calls_at_load = #vise.native_calls
	if not real_delay then
		vise._tick(0)
	end
	return mod, vise
end

local function fresh()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	return boot(nil, nil)
end

local function tick(n: number?)
	for _ = 1, n or 1 do
		vise._tick(0.3) -- longer than scan_interval: every tick scans
	end
end

local function has_log(fragment: string): boolean
	for _, line in vise.logs do
		if string.find(line, fragment, 1, true) then
			return true
		end
	end
	return false
end

local function last_notice(): string?
	local n = UI._state.notices
	return n[#n]
end

-- "Place Test Container Here" on the page (rows run inside UI.tick, so inside the tick),
-- then one tick for the prompt to appear.
local function place(mod: any)
	mod.menu:open()
	mod.menu:_pick("Place Test Container Here")
	mod.menu:close()
	tick()
end

-- A second script on the same bus, recording what it hears.
local function peer(bus: any, names: { string })
	local other = vise_mock.new({ runtime = true, event_bus = bus })
	local heard = {}
	for _, name in names do
		other.events.on(name, function(payload)
			table.insert(heard, { name = name, payload = payload })
		end)
	end
	return other, heard
end

t.test("loads, logs ready, registers the page, binds no key and touches no native at load", function()
	local mod = fresh()
	t.truthy(has_log("[vanta-inventory] ready v" .. mod.VERSION), "ready line")
	t.truthy(UI._state.registered["Vanta Inventory"], "on the Mods page")
	t.eq(#UI._state.bindings, 0, "no F-key by default (contract rule 6)")
	t.eq(world.calls_at_load, 0, "no native outside on_tick")
	t.eq(#mod.containers(), 0)
	t.truthy(mod.player:is_empty())
end)

t.test("loot rolls are seeded, valid and cover the table", function()
	local mod = fresh()
	local loot = mod.LOOT_TABLES.roadside
	local a = mod.roll_loot(loot, mod.container_seed("p1"))
	t.eq(mod.roll_loot(loot, mod.container_seed("p1")), a, "same container, same loot")
	local seen, different = {}, false
	for i = 1, 500 do
		local drops = mod.roll_loot(loot, mod.container_seed("p" .. i))
		local units = 0
		for _, d in drops do
			seen[d.item] = true
			units += d.count
		end
		t.truthy(units >= loot.rolls and units <= loot.rolls * 10, "units within rolls x (min..max)")
		if not t.deep_equal(drops, a) then
			different = true
		end
	end
	t.truthy(different, "different containers roll differently")
	t.eq(seen, { water_bottle = true, canned_food = true, bandage = true, scrap = true, jerry_can = true, repair_kit = true, cash = true, cloth = true, duct_tape = true })
end)

t.test("the page places a test container at the player and saves it", function()
	local mod = fresh()
	place(mod)
	local c = mod.containers()[1]
	t.eq({ c.id, c.x, c.y, c.z, c.loot }, { "p1", 100, 200, 30, "roadside" })
	t.truthy(has_log("container p1 placed at 100.00 200.00 30.00 (loot roadside)"))
	t.eq(vise.storage.get("vi:containers")[1].id, "p1")
	t.eq(last_notice(), "Test container placed.")
end)

t.test("placing without a player position is refused", function()
	local mod = fresh()
	world.natives_ok = false
	place(mod)
	t.eq(#mod.containers(), 0)
	t.truthy(has_log("player position unavailable"))
	t.truthy(has_log("place refused: player position unknown"))
	world.natives_ok = true
	tick()
	t.truthy(has_log("player position available again"))
end)

t.test("the prompt shows in range and goes away past the release distance", function()
	local mod = fresh()
	place(mod)
	t.eq(#Prompt._live(), 1, "in range after placing")
	local pid = mod.prompts.p1
	t.eq(Prompt._state.live[pid].text, "SEARCH")
	world.x = 103 -- 3 m: between range (2.5) and release (4): stays
	tick()
	t.eq(Prompt._live(), { pid })
	world.x = 105 -- 5 m: removed
	tick()
	t.eq(#Prompt._live(), 0)
	t.eq(mod.prompts.p1, nil)
	world.x = 101
	tick()
	t.eq(#Prompt._live(), 1, "back in range: a new prompt")
end)

t.test("a prompt the game dropped (save load) is made again", function()
	local mod = fresh()
	place(mod)
	local pid = mod.prompts.p1
	Prompt._vanish(pid)
	tick()
	t.truthy(mod.prompts.p1 ~= nil and mod.prompts.p1 ~= pid)
end)

t.test("a refused prompt is logged once per reason", function()
	local mod = fresh()
	Prompt._state.fail_next = true
	place(mod)
	t.truthy(has_log("prompt for container p1 not shown: the game made no interaction"))
	tick()
	t.eq(#Prompt._live(), 1, "the next scan tries again")
end)

t.test("pressing the prompt loots the container into the inventory and saves", function()
	local mod = fresh()
	local expected = mod.roll_loot(mod.LOOT_TABLES.roadside, mod.container_seed("p1"))
	place(mod)
	local pid = mod.prompts.p1
	Prompt._press(pid)
	tick()
	for _, d in expected do
		t.eq(mod.player:count(d.item), d.count, d.item)
	end
	local c = mod.containers()[1]
	t.truthy(c.rolled and c.inv:is_empty())
	t.eq(Prompt._state.live[pid].text, "EMPTY")
	t.truthy(has_log("container p1 rolled roadside: "))
	t.truthy(has_log("container p1 looted: took "))
	t.truthy(string.find(last_notice() or "", "^Took "), last_notice())
	t.eq(vise.storage.get("vc:crate:p1"), "vc1|")
	t.eq(vise.storage.get("vi:containers")[1].rolled, nil, "searched state lives in the crate record")
	t.eq(type(vise.storage.get("vc:player")), "string")

	Prompt._press(pid)
	tick()
	t.eq(last_notice(), "Empty.")
	t.truthy(has_log("container p1 searched: empty"))
end)

t.test("a full inventory leaves the loot in the container", function()
	local mod = fresh()
	mod.player:add("scrap", 25) -- 25 of 25 weight: nothing else fits
	place(mod)
	Prompt._press(mod.prompts.p1)
	tick()
	local c = mod.containers()[1]
	t.truthy(c.rolled)
	t.falsy(c.inv:is_empty(), "loot stays")
	t.eq(last_notice(), "No room in your inventory.")
	t.eq(Prompt._state.live[mod.prompts.p1].text, "SEARCH")
	-- make room and search again
	mod.player:remove("scrap", 25)
	Prompt._press(mod.prompts.p1)
	tick()
	t.truthy(c.inv:is_empty())
end)

t.test("inventory page lists items with count and weight within the sprite budget", function()
	local mod = fresh()
	local menu = mod.menu
	menu:open()
	t.eq(menu.rows[1].label, "Weight")
	t.eq(menu.rows[1].text, "0.0 / 25.0")
	t.eq(menu.rows[3].label, "Nothing carried")
	mod.player:add("water_bottle", 2)
	mod.player:add("scrap", 3)
	mod.player:add("bandage", 4)
	mod.player:add("canned_food", 1)
	menu:open()
	local labels = {}
	for _, r in menu.rows do
		table.insert(labels, r.label .. (r.text and (" = " .. r.text) or ""))
	end
	t.eq(labels, {
		"Weight = 4.8 / 25.0",
		"Slots = 4 / 12",
		"Bandage x4  0.4",
		"Canned Food x1  0.4",
		"Scrap Metal x3  3.0",
		"Water Bottle x2  1.0",
		"Place Test Container Here",
	})
	t.truthy(menu:_sprites() < 200, "about " .. menu:_sprites() .. " sprites, far under 360")
end)

t.test("using a consumable from the page removes one, notifies and tells other mods", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local _, heard = peer(bus, { "vanta_inventory:item_consumed", "vanta_inventory:state" })
	mod.player:add("water_bottle", 2)
	mod.player:add("scrap", 1)
	local menu = mod.menu
	menu:open()
	menu:_pick("Water Bottle")
	tick() -- notices are shown from the tick
	t.eq(mod.player:count("water_bottle"), 1)
	t.eq(last_notice(), "Used Water Bottle.")
	t.eq(heard[1], { name = "vanta_inventory:item_consumed", payload = { inventory = "player", item = "water_bottle" } })
	t.eq(heard[2].payload.reason, "use")
	t.eq(menu.rows[#menu.rows - 1].label, "Water Bottle x1  0.5", "page refreshed")
	t.eq(vise.storage.get("vc:player"), "vc1|1=water_bottle*1,2=scrap*1")

	menu:_pick("Scrap Metal")
	tick()
	t.eq(mod.player:count("scrap"), 1)
	t.eq(last_notice(), "Scrap Metal can't be used.")
end)

t.test("state survives a script reload", function()
	local mod = fresh()
	place(mod)
	Prompt._press(mod.prompts.p1)
	tick()
	world.x = 140
	place(mod) -- p2, not searched
	local before = mod.player:list()
	local box = vise._storage_box
	vise._unload("reload")
	t.eq(#Prompt._live(), 0, "prompts removed on unload")
	t.truthy(has_log("unloaded (reload)"))

	local again = boot(box, nil)
	t.eq(again.player:list(), before)
	local cs = again.containers()
	t.eq(#cs, 2)
	t.eq({ cs[1].id, cs[1].rolled, cs[1].inv:is_empty() }, { "p1", true, true })
	t.eq({ cs[2].id, cs[2].rolled, cs[2].x }, { "p2", false, 140 })
	t.truthy(has_log("ready v" .. again.VERSION .. " (player: "))
end)

t.test("corrupt saved data is logged and the script starts clean", function()
	local mod0, v0 = fresh()
	local _ = mod0
	local box = v0._storage_box
	v0.storage.set("vc:player", "garbage")
	v0.storage.set("vi:containers", { { id = "BAD ID", x = 1, y = 2, z = 3, loot = "roadside" }, { id = "p1", x = 1, y = 2, z = 3, loot = "no_such_table" } })
	local mod = boot(box, nil)
	t.truthy(mod.player:is_empty())
	t.eq(#mod.containers(), 0)
	t.truthy(has_log("player inventory not loaded (corrupt)"))
	t.truthy(has_log("ignored saved container record 1"))
	t.truthy(has_log("ignored saved container record 2"))
	place(mod)
	t.eq(#mod.containers(), 1, "still works")
end)

t.test("a refused save is logged and notified once, and again after a success", function()
	local mod = fresh()
	mod.player:add("water_bottle", 3)
	vise.storage_frozen = true
	mod.consume("water_bottle")
	mod.consume("water_bottle")
	local failures = 0
	for _, line in vise.logs do
		if string.find(line, "save of player failed: storage_rejected", 1, true) then
			failures += 1
		end
	end
	t.eq(failures, 1)
	vise.storage_frozen = false
	mod.consume("water_bottle")
	t.truthy(has_log("save of player works again"))
end)

t.test("other mods: give, take, use and query through vise.events", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, { "vanta_inventory:result", "vanta_inventory:state", "vanta_core:item_added" })
	other.events.emit("vanta_inventory:give", { item = "bandage", count = 3, request = "r1" })
	t.eq(mod.player:count("bandage"), 3)
	local results = {}
	for _, h in heard do
		if h.name == "vanta_inventory:result" then
			table.insert(results, h.payload)
		end
	end
	t.eq(results[1], { op = "give", ok = true, item = "bandage", count = 3, request = "r1" })

	other.events.emit("vanta_inventory:take", { item = "bandage", count = 5, request = 2 })
	other.events.emit("vanta_inventory:give", { item = "plutonium", count = 1 })
	other.events.emit("vanta_inventory:give", "nonsense")
	other.events.emit("vanta_inventory:use", { item = "bandage" })
	other.events.emit("vanta_inventory:query")
	table.clear(results)
	local state, forwarded = nil, 0
	for _, h in heard do
		if h.name == "vanta_inventory:result" then
			table.insert(results, h.payload)
		elseif h.name == "vanta_inventory:state" then
			state = h.payload
		elseif h.name == "vanta_core:item_added" then
			forwarded += 1
		end
	end
	t.eq(results[2], { op = "take", ok = false, code = "not_enough", item = "bandage", count = 5, request = 2 })
	t.eq(results[3], { op = "give", ok = false, code = "unknown_item", item = "plutonium", count = 1 })
	t.eq(results[4], { op = "give", ok = false, code = "bad_request" })
	t.eq(results[5], { op = "use", ok = true, item = "bandage" })
	t.eq(state.reason, "query")
	t.eq(state.items, { bandage = 2 })
	t.eq(state.max_weight, 25)
	t.eq(forwarded, 1, "vanta_core events are forwarded")
	t.truthy(has_log("give bandage x3 from another mod: ok"))
end)

t.test("remove test containers from the page", function()
	local mod = fresh()
	place(mod)
	world.x = 150
	place(mod)
	t.eq(#mod.containers(), 2)
	mod.menu:open()
	mod.menu:_pick("Remove Test Containers")
	t.eq(#mod.containers(), 0)
	t.eq(#Prompt._live(), 0)
	t.eq(vise.storage.get("vi:containers"), {})
	t.truthy(has_log("removed 2 test containers"))
end)

t.test("removing containers saves the list before deleting crate records", function()
	local mod = fresh()
	place(mod)
	Prompt._press(mod.prompts.p1)
	tick()
	t.eq(vise.storage.get("vc:crate:p1"), "vc1|")
	vise.storage_frozen = true
	mod.menu:open()
	mod.menu:_pick("Remove Test Containers")
	t.eq(vise.storage.get("vc:crate:p1"), "vc1|", "kept while the list is not saved")
	t.eq(#vise.storage.get("vi:containers"), 1)
	t.truthy(has_log("crate records of the removed containers kept until the container list saves"))
	vise.storage_frozen = false
	mod.menu:_pick("Place Test Container Here") -- a new p1: the stale record must not carry over
	t.eq(vise.storage.get("vc:crate:p1"), nil, "old record cleared")
	local box = vise._storage_box
	vise._unload("reload")
	local again = boot(box, nil)
	t.eq(#again.containers(), 1)
	t.falsy(again.containers()[1].rolled, "the new p1 is not searched")
end)

t.test("the number of placed containers is capped", function()
	local mod = fresh()
	mod.CONFIG.max_containers = 2
	place(mod)
	place(mod)
	place(mod)
	t.eq(#mod.containers(), 2)
	t.truthy(has_log("place refused: 2 containers already"))
end)

t.test("only the two documented natives are called, both from the tick", function()
	local mod = fresh()
	place(mod)
	Prompt._press(mod.prompts.p1)
	tick(5)
	for _, name in vise.native_calls do
		t.truthy(ALLOWED_NATIVES[name], "unexpected native " .. name)
	end
	t.truthy(#vise.native_calls > 0)
end)

t.test("a non-handle from PLAYER_PED_ID reads as no position", function()
	fresh()
	vise.natives["PLAYER::PLAYER_PED_ID"] = function()
		return 42
	end
	tick(3)
	t.truthy(has_log("player position unavailable"))
end)

t.test("an error in a tick is contained and logged once; ui_kit ticks with the script", function()
	local mod = fresh()
	place(mod)
	local real = Prompt.pressed
	Prompt.pressed = function()
		error("boom")
	end
	tick(3)
	Prompt.pressed = real
	local count = 0
	for _, line in vise.logs do
		if string.find(line, "error in tick:", 1, true) and string.find(line, "boom", 1, true) then
			count += 1
		end
	end
	t.eq(count, 1)
	t.eq(UI._state.ticks, 4, "UI.tick ran on every tick")
	Prompt._press(mod.prompts.p1)
	tick()
	t.truthy(mod.containers()[1].rolled, "the script keeps working")
end)

t.test("a refused save is retried from the tick until it works", function()
	local mod = fresh()
	mod.player:add("water_bottle", 3)
	vise.storage_frozen = true
	mod.consume("water_bottle")
	t.eq(vise.storage.get("vc:player"), nil, "refused")
	vise.storage_frozen = false
	tick(4) -- retry_interval 1.0 s at 0.3 s per tick
	t.eq(vise.storage.get("vc:player"), "vc1|1=water_bottle*2")
	t.truthy(has_log("save of player works again"))
end)

t.test("the searched container is saved before the player, so loot is never duplicated", function()
	local mod = fresh()
	place(mod)
	vise.storage_frozen = true -- the crate write is the first to be refused
	Prompt._press(mod.prompts.p1)
	tick()
	t.falsy(mod.player:is_empty(), "looted in memory")
	t.eq(vise.storage.get("vc:crate:p1"), nil)
	t.eq(vise.storage.get("vc:player"), nil, "the player is not saved after a failed crate write")
	t.truthy(has_log("save of crate:p1 failed: storage_rejected"))
	t.falsy(has_log("save of player failed"), "the flush stopped at the first failure")

	-- a reload now loses the loot (both records old) but cannot duplicate it
	local box = vise._storage_box
	vise._unload("reload")
	local again = boot(box, nil)
	t.truthy(again.player:is_empty())
	t.falsy(again.containers()[1].rolled)

	-- once storage works again, saving resumes
	vise.storage_frozen = false
	again.player:add("bandage", 1)
	again.consume("bandage")
	t.eq(vise.storage.get("vc:player"), "vc1|")
end)

t.test("vise.mods.restore_all removes our prompts and closes the page on the next tick", function()
	local mod = fresh()
	place(mod)
	local pid = mod.prompts.p1
	mod.menu:open()
	vise.events.emit("vise.mods.restore_all", nil)
	t.truthy(mod.menu.is_open, "nothing happens outside the tick")
	tick()
	t.falsy(mod.menu.is_open, "page closed")
	t.falsy(Prompt.exists(pid), "old prompt removed")
	t.truthy(has_log("restore_all: prompts removed, page closed"))
	t.eq(#Prompt._live(), 1, "still in range: the next scan shows a fresh prompt")
end)

t.test("unload at shutdown leaves the prompts alone (natives are gone by then)", function()
	local mod = fresh()
	place(mod)
	local _ = mod
	vise._unload("shutdown")
	t.eq(#Prompt._live(), 1)
	t.truthy(has_log("unloaded (shutdown)"))
end)

t.test("an optional place key places a container from the tick", function()
	local mod = fresh()
	mod.CONFIG.place_key = "F6"
	vise._press("F6")
	tick()
	t.eq(#mod.containers(), 1)
	t.eq(#UI._state.bindings, 0, "the page key is separate and still unset")
end)

-- CONFIG.ui (T-402) ------------------------------------------------------------------------

local function with_ui(value: string)
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	return boot(nil, nil, false, { { "\tui = true,", "\tui = " .. value .. "," } })
end

t.test("ui = false: no ui_kit at all, and the rest of the mod works", function()
	local bus = vise_mock.new_event_bus()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local mod = boot(nil, bus, false, { { "\tui = true,", "\tui = false," }, { "place_key = nil,", "place_key = \"F6\"," } })
	t.truthy(has_log("[vanta-inventory] ready v" .. mod.VERSION), "ready")
	t.truthy(has_log(", ui off, prompts on)"), "ready line says ui off")
	t.eq(mod.menu, nil)
	t.eq(mod.bridge_page, nil)
	t.eq(next(UI._state.registered), nil, "nothing registered with ui_kit")
	vise._press("F6")
	tick(3)
	t.eq(UI._state.ticks, 0, "UI.tick never runs")
	t.eq(#mod.containers(), 1, "placing still works (optional key)")
	t.truthy(has_log("notice: Test container placed."), "notices go to the log")
	Prompt._press(mod.prompts.p1)
	tick()
	t.falsy(mod.player:is_empty(), "looting still works")
	t.eq(type(vise.storage.get("vc:player")), "string", "saving still works")
	local other, heard = peer(bus, { "vanta_inventory:state" })
	other.events.emit("vanta_inventory:query")
	t.eq(heard[1].payload.reason, "query", "events still work")
	t.eq(#UI._state.notices, 0)
end)

t.test("ui = \"menu\": a vise-menu page through menu_bridge, no ui_kit", function()
	local mod = with_ui('"menu"')
	t.truthy(has_log(", ui menu, prompts on)"))
	t.eq(next(UI._state.registered), nil)
	tick()
	t.eq(UI._state.ticks, 0)
	t.eq(mod.bridge_page:_labels(), {
		"Nothing yet.",
		"Weight 0.0 / 25.0   Slots 0 / 12",
		"Water Bottle x0  0.0",
		"Canned Food x0  0.0",
		"Bandage x0  0.0",
		"Scrap Metal x0  0.0",
		"Cloth x0  0.0",
		"Duct Tape x0  0.0",
		"Jerry Can x0  0.0",
		"Repair Kit x0  0.0",
		"Cash x0  0.0",
		"Place Test Container Here",
		"Remove Test Containers",
	})
	t.truthy(string.find(vise._menu_json, '"title":"Vanta Inventory"', 1, true), "synced to vise-menu")
	local syncs = vise._menu_syncs
	tick(3)
	t.eq(vise._menu_syncs, syncs, "no sync while nothing changed")

	vise._menu_click("vanta_inventory", "place_container")
	tick() -- the click runs in the tick, then the prompt shows on the next scan
	t.eq(#mod.containers(), 1)
	t.eq(mod.bridge_page:_labels()[1], "Test container placed.")
	tick()
	Prompt._press(mod.prompts.p1)
	tick()
	local water = mod.player:count("water_bottle")
	mod.player:add("water_bottle", 1)
	vise._menu_click("vanta_inventory", "item.water_bottle")
	tick()
	t.eq(mod.player:count("water_bottle"), water)
	t.eq(mod.bridge_page:_labels()[1], "Used Water Bottle.")
	t.eq(mod.bridge_page:_labels()[3], string.format("Water Bottle x%d  %.1f", water, water * 0.5))
	t.truthy(vise._menu_syncs > syncs)

	vise._menu_click("vanta_inventory", "item.scrap")
	tick()
	t.eq(mod.bridge_page:_labels()[1], "Scrap Metal can't be used.")
	vise._menu_click("vanta_inventory", "remove_containers")
	tick()
	t.eq(#mod.containers(), 0)
	for _, name in vise.native_calls do
		t.truthy(ALLOWED_NATIVES[name], "unexpected native " .. name)
	end
end)

t.test("a wrong CONFIG.ui value is logged and means no page", function()
	local mod = with_ui('"yes"')
	t.truthy(has_log("CONFIG.ui must be true, \"list\", \"menu_overlay\", \"menu\" or false; no inventory page"))
	t.truthy(has_log(", ui off, prompts on)"))
	t.eq(mod.menu, nil)
	t.eq(mod.bridge_page, nil)
end)

-- ui_kit starts late (CONFIG.ui_start_delay) --------------------------------------------------

local function seconds(n: number)
	for _ = 1, n do
		vise._tick(1.0)
	end
end

t.test("ui_kit waits for a valid ped plus ui_start_delay; the inventory works meanwhile", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local mod = boot(nil, nil, false, { { "place_key = nil,", "place_key = \"F6\"," } }, true)
	t.truthy(has_log(", ui pending, prompts on)"), "ready line")
	t.eq(mod.ui_mode, "pending")
	t.eq(mod.menu, nil)
	t.eq(next(UI._state.registered), nil, "ui_kit not touched at load")
	vise._press("F6")
	seconds(2)
	t.eq(#mod.containers(), 1, "placing works before the page")
	t.truthy(has_log("notice: Test container placed."), "notices go to the log until ui_kit starts")
	Prompt._press(mod.prompts.p1)
	seconds(1)
	t.falsy(mod.player:is_empty(), "looting works before the page")
	seconds(40) -- 43 s with a valid ped
	t.eq(mod.ui_mode, "pending")
	t.eq(UI._state.ticks, 0)
	seconds(2) -- 45 s
	t.eq(mod.ui_mode, "on")
	t.truthy(has_log("ui_kit started (player ped valid for 45.0 s)"))
	t.truthy(UI._state.registered["Vanta Inventory"])
	t.truthy(mod.menu ~= nil)
	seconds(2)
	t.eq(UI._state.ticks, 2, "ticked from the next tick on")
	for _, name in vise.native_calls do
		t.truthy(ALLOWED_NATIVES[name], "unexpected native " .. name)
	end
end)

t.test("the ui_kit delay restarts when the ped stops being valid", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local mod = boot(nil, nil, false, nil, true)
	seconds(30)
	world.natives_ok = false -- a loading screen
	seconds(30)
	t.eq(mod.ui_mode, "pending")
	world.natives_ok = true
	seconds(44)
	t.eq(mod.ui_mode, "pending", "only 44 s since the ped came back")
	seconds(1)
	t.eq(mod.ui_mode, "on")
end)

t.test("ui = false and \"menu\" never wait for the delay", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local off = boot(nil, nil, false, { { "\tui = true,", "\tui = false," } }, true)
	seconds(60)
	t.eq(off.ui_mode, "off")
	t.eq(next(UI._state.registered), nil)
	local menu = boot(nil, nil, false, { { "\tui = true,", "\tui = \"menu\"," } }, true)
	t.eq(menu.ui_mode, "menu")
	t.truthy(menu.bridge_page ~= nil, "the vise-menu page exists from the load")
end)

-- Drops (T-601): containers another mod adds and removes through vise.events.

local function results_of(heard: { any }, op: string): { any }
	local out = {}
	for _, h in heard do
		if h.name == "vanta_inventory:result" and h.payload.op == op then
			table.insert(out, h.payload)
		end
	end
	return out
end

local function emptied(heard: { any }): { string }
	local out = {}
	for _, h in heard do
		if h.name == "vanta_inventory:container_emptied" then
			table.insert(out, h.payload.id)
		end
	end
	return out
end

local DROP_EVENTS = { "vanta_inventory:result", "vanta_inventory:container_emptied" }

t.test("drops: add_container checks its request and answers with a code", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, nil, { { "max_containers = 32,", "max_containers = 2," } })
	local other, heard = peer(bus, DROP_EVENTS)
	local function add(req)
		other.events.emit("vanta_inventory:add_container", req)
	end
	add({ id = "p1", x = 1, y = 2, z = 3, loot = "supply", request = "a" })
	add({ id = "drop_X", x = 1, y = 2, z = 3, loot = "supply", request = "b" })
	add({ id = "drop_" .. string.rep("a", 28), x = 1, y = 2, z = 3, loot = "supply", request = "c" })
	add({ id = "drop_1", x = "1", y = 2, z = 3, loot = "supply", request = "d" }) -- (VISE refuses NaN in a payload)
	add({ id = "drop_1", x = 1, y = 2, z = 3, loot = "gold", request = "e" })
	add("nonsense")
	add({ id = "drop_1", x = 1, y = 2, z = 3, loot = "supply", request = "f" })
	add({ id = "drop_1", x = 1, y = 2, z = 3, loot = "supply", request = "g" })
	add({ id = "drop_2", x = 1, y = 2, z = 3, loot = "supply", request = 7 })
	add({ id = "drop_3", x = 1, y = 2, z = 3, loot = "supply", request = "h" })
	local codes = {}
	for _, r in results_of(heard, "add_container") do
		table.insert(codes, tostring(r.request) .. "=" .. (if r.ok then "ok" else tostring(r.code)))
	end
	t.eq(codes, { "a=bad_request", "b=bad_request", "c=bad_request", "d=bad_request", "e=unknown_loot", "nil=bad_request",
		"f=ok", "g=duplicate_id", "7=ok", "h=too_many" })
	t.eq(results_of(heard, "add_container")[7], { op = "add_container", ok = true, id = "drop_1", request = "f" })
	t.eq(#mod.containers(), 2)
	t.truthy(has_log("drop drop_1 added at 1.00 2.00 3.00 (loot supply)"))
	t.eq(vise.storage.get("vi:containers"), nil, "drops are not in the saved container list")
end)

t.test("drops: searching a drop rolls supply loot, saves it, and announces it empty once", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, DROP_EVENTS)
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply" })
	tick()
	local pid = mod.prompts.drop_1
	t.truthy(pid ~= nil, "the SEARCH prompt shows near the drop")
	t.eq(Prompt._state.live[pid].text, "SEARCH")
	local expected = mod.roll_loot(mod.LOOT_TABLES.supply, mod.container_seed("drop_1"))
	t.eq(#expected >= 1, true)
	Prompt._press(pid)
	tick()
	for _, d in expected do
		t.truthy(mod.player:count(d.item) >= 1, d.item)
	end
	t.truthy(has_log("container drop_1 rolled supply: "))
	t.eq(vise.storage.get("vc:crate:drop_1"), "vc1|")
	t.eq(emptied(heard), { "drop_1" })
	t.truthy(has_log("drop drop_1 is empty"))
	Prompt._press(pid)
	tick()
	t.eq(emptied(heard), { "drop_1" }, "announced once")
	-- Remove Test Containers leaves drops alone
	place(mod)
	mod.menu:open()
	mod.menu:_pick("Remove Test Containers")
	t.eq(#mod.containers(), 1)
	t.eq(mod.containers()[1].id, "drop_1")
end)

t.test("drops: a re-added drop keeps what is left and never rolls again", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local bus = vise_mock.new_event_bus()
	local box = { entries = {} }
	local mod = boot(box, bus)
	local other, heard = peer(bus, DROP_EVENTS)
	mod.player:add("scrap", 25) -- full: the search rolls but nothing moves
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply" })
	tick()
	Prompt._press(mod.prompts.drop_1)
	tick()
	local left = mod.containers()[1].inv:totals()
	t.truthy(next(left) ~= nil, "loot stays in the drop")
	t.eq(emptied(heard), {})
	-- reload: the drop is gone until its owner adds it again
	vise._unload("reload")
	mod = boot(box, bus, true)
	t.eq(#mod.containers(), 0)
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply" })
	t.truthy(has_log("drop drop_1 added at 100.00 200.00 30.00 (loot supply, already searched)"))
	t.eq(mod.containers()[1].inv:totals(), left, "same contents, no new roll")
	-- an already-empty saved crate is announced as soon as it is added
	other.events.emit("vanta_inventory:remove_container", { id = "drop_1" })
	vise.storage.set("vc:crate:drop_9", "vc1|")
	other.events.emit("vanta_inventory:add_container", { id = "drop_9", x = 100, y = 200, z = 30, loot = "supply" })
	t.eq(emptied(heard), { "drop_9" })
end)

t.test("drops: a failed record delete is retried, and the id is busy until it lands", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, DROP_EVENTS)
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply" })
	tick()
	Prompt._press(mod.prompts.drop_1)
	tick()
	vise.storage_frozen = true
	other.events.emit("vanta_inventory:remove_container", { id = "drop_1", request = "r1" })
	t.truthy(has_log("could not delete crate:drop_1"))
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply", request = "r2" })
	t.eq(results_of(heard, "add_container")[2].code, "busy")
	tick()
	t.truthy(vise.storage.get("vc:crate:drop_1") ~= nil, "still there while storage refuses")
	vise.storage_frozen = false
	tick()
	t.eq(vise.storage.get("vc:crate:drop_1"), nil)
	t.truthy(has_log("crate:drop_1 deleted on retry"))
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply", request = "r3" })
	t.eq(results_of(heard, "add_container")[3].ok, true)
	t.eq(mod.containers()[1].rolled, false, "a fresh drop, not the stale record")
end)

t.test("drops: remove_container removes only drops, with their prompt and record", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, DROP_EVENTS)
	place(mod) -- p1, a test container
	other.events.emit("vanta_inventory:add_container", { id = "drop_1", x = 100, y = 200, z = 30, loot = "supply" })
	tick()
	Prompt._press(mod.prompts.drop_1)
	tick()
	t.truthy(vise.storage.get("vc:crate:drop_1") ~= nil)
	local pid = mod.prompts.drop_1
	other.events.emit("vanta_inventory:remove_container", { id = "p1", request = "r1" })
	other.events.emit("vanta_inventory:remove_container", { id = "drop_7", request = "r2" })
	other.events.emit("vanta_inventory:remove_container", { request = "r3" })
	other.events.emit("vanta_inventory:remove_container", { id = "drop_1", request = "r4" })
	local codes = {}
	for _, r in results_of(heard, "remove_container") do
		table.insert(codes, r.request .. "=" .. (if r.ok then "ok" else tostring(r.code)))
	end
	t.eq(codes, { "r1=not_found", "r2=not_found", "r3=bad_request", "r4=ok" })
	t.eq(#mod.containers(), 1, "p1 stays")
	t.eq(mod.prompts.drop_1, nil)
	t.truthy(Prompt._state.live[pid] ~= nil, "no prompt native in the handler")
	tick()
	t.eq(Prompt._state.live[pid], nil, "its prompt is gone on the next tick")
	t.eq(vise.storage.get("vc:crate:drop_1"), nil, "its record is deleted")
	t.truthy(has_log("drop drop_1 removed"))
end)

-- Overlay menu (CONFIG.ui = "menu_overlay", T-403) ---------------------------------------------

local BLOCK = "PAD::DISABLE_CONTROL_ACTION"
local OVERLAY = { "\tui = true,", "\tui = \"menu_overlay\"," }

-- Loads with the overlay on and the real start delay, runs one HUD frame and 45 s (so the check
-- at ui_start_delay sees frames and the menu may open). Records DISABLE_CONTROL_ACTION calls.
local function overlay_boot(bus: any?, edits: { any }?, images: boolean?)
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	world.overlay, world.images = true, images
	local all = { OVERLAY }
	for _, e in edits or {} do
		table.insert(all, e)
	end
	local mod = boot(nil, bus, false, all, true)
	world.overlay, world.images = nil, nil
	local blocked = {}
	vise.natives[BLOCK] = function(sig, pad, action, flag)
		assert(sig == "i32,u32,b->" and pad == 0 and type(action) == "number" and flag == false, "block arguments")
		table.insert(blocked, action)
	end
	vise._hud()
	seconds(45)
	return mod, blocked
end

local function drawn_text(s: string): number
	local n = 0
	for _, c in vise._draws do
		if c[1] == "draw_text" and c[4] == s then
			n += 1
		end
	end
	return n
end

local function press(key: string)
	vise._press(key)
	tick()
end

local function current(mod: any): any
	return mod.overlay.stack[#mod.overlay.stack]
end

-- Selects the row whose label starts with `prefix` in the current menu, then presses Enter.
local function choose(mod: any, prefix: string)
	local m = current(mod)
	for i, r in m.items do
		if string.sub(r.label, 1, #prefix) == prefix then
			m.index = i
			press("ENTER")
			return
		end
	end
	error("no row " .. prefix)
end

t.test("overlay menu: F6 opens it; banner, rows with counts and weights; F6 closes", function()
	local mod = overlay_boot()
	t.eq(mod.ui_mode, "overlay")
	t.truthy(has_log(", ui overlay, prompts on)"), "ready line")
	t.eq(next(UI._state.registered), nil, "no ui_kit")
	mod.player:add("canned_food", 3)
	vise._hud()
	t.eq(#vise._draws, 0, "closed: nothing drawn")
	press("F6")
	t.eq(mod.overlay.open, true)
	vise._hud()
	t.eq(drawn_text("INVENTORY"), 1)
	t.eq(drawn_text("Canned Food  x3"), 1)
	t.eq(drawn_text("1.2  >"), 1, "weight on the right, with the submenu arrow")
	t.eq(drawn_text("1.2 / 25.0"), 1, "weight row")
	local images = {}
	for _, c in vise._draws do
		if c[1] == "draw_image" then
			images[c[2]] = true
		end
	end
	t.truthy(images["vanta_icons/banner.png"] and images["vanta_icons/canned_food.png"])
	press("F6")
	t.eq(mod.overlay.open, false)
end)

t.test("overlay menu: an item submenu uses one; Discard asks, No keeps, Yes destroys and saves", function()
	local bus = vise_mock.new_event_bus()
	local mod = overlay_boot(bus)
	local _, heard = peer(bus, { "vanta_inventory:item_consumed", "vanta_inventory:item_discarded" })
	mod.player:add("canned_food", 3)
	mod.player:add("scrap", 2)
	press("F6")
	choose(mod, "Canned Food")
	t.eq(current(mod).subtitle, "CANNED FOOD")
	choose(mod, "Use")
	t.eq(mod.player:count("canned_food"), 2)
	t.eq(heard[1].name, "vanta_inventory:item_consumed")
	choose(mod, "Discard All")
	t.eq(current(mod).subtitle, "DISCARD?")
	t.eq(current(mod).index, 3, "No is selected first")
	vise._hud()
	t.eq(drawn_text("Discard 2 Canned Food?"), 1)
	press("ENTER") -- No
	t.eq(mod.player:count("canned_food"), 2)
	t.eq(current(mod).subtitle, "CANNED FOOD")
	choose(mod, "Discard All")
	choose(mod, "Yes")
	t.eq(mod.player:count("canned_food"), 0)
	t.truthy(has_log("discarded 2 canned_food (destroyed; 0 left)"))
	t.eq(heard[2].payload, { inventory = "player", item = "canned_food", count = 2 })
	t.eq(current(mod).subtitle, "ITEMS", "back to the main menu when none are left")
	choose(mod, "Scrap Metal")
	choose(mod, "Discard 1")
	choose(mod, "Yes")
	t.eq(mod.player:count("scrap"), 1)
	t.eq(current(mod).subtitle, "SCRAP METAL", "stays on the item while some are left")
	t.eq(#current(mod).items, 3, "Carried, Weight, Discard 1 (no Use for scrap, no Discard All for 1)")
	press("BACKSPACE")
	press("BACKSPACE")
	t.eq(mod.overlay.open, false, "Backspace at the main menu closes")
	tick(2)
	local again = boot(vise._storage_box, nil)
	t.eq({ again.player:count("canned_food"), again.player:count("scrap") }, { 0, 1 }, "saved")
end)

t.test("overlay menu: game controls are disabled each tick only while it is open", function()
	local mod, blocked = overlay_boot()
	tick(2)
	t.eq(#blocked, 0, "closed: no call")
	press("F6")
	t.eq(#blocked, 37, "vanta_menu.BLOCK_ACTIONS: ui_kit_game's list minus move and sprint")
	tick()
	t.eq(#blocked, 74)
	press("F6")
	tick()
	t.eq(#blocked, 74)
	-- the Settings checkbox turns it off for the session
	press("F6")
	choose(mod, "Settings")
	choose(mod, "Block Game Controls")
	local n = #blocked
	tick()
	t.eq(#blocked, n, "unticked: no calls")
	local _, none = overlay_boot(nil, { { "menu_block_controls = true,", "menu_block_controls = false," } })
	press("F6")
	t.eq(#none, 0, "CONFIG.menu_block_controls = false")
	for _, name in vise.native_calls do
		t.truthy(ALLOWED_NATIVES[name] or name == BLOCK, "unexpected native " .. name)
	end
end)

t.test("overlay menu: refused block calls: all refused stops them, some refused is logged once", function()
	overlay_boot()
	local calls = 0
	vise.natives[BLOCK] = function()
		calls += 1
		error("vise.native.call failed: not_found")
	end
	press("F6")
	tick(3)
	t.eq(calls, 37, "one tick of tries, then none")
	t.truthy(has_log("DISABLE_CONTROL_ACTION failed, game controls stay live"))
	overlay_boot()
	local done = 0
	vise.natives[BLOCK] = function(_, _, action)
		if action == 0x4CF871D0 then
			error("vise.native.call failed: refused")
		end
		done += 1
	end
	press("F6")
	tick(2)
	t.eq(done, 36 * 3, "the other actions keep being disabled")
	local n = 0
	for _, line in vise.logs do
		if string.find(line, "refused for some actions", 1, true) then
			n += 1
		end
	end
	t.eq(n, 1)
end)

t.test("overlay menu: does not open before the overlay check; a menu error does not stop the tick", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	world.overlay = true
	local mod = boot(nil, nil, false, { OVERLAY, { "place_key = nil,", "place_key = \"F7\"," } }, true)
	world.overlay = nil
	vise._hud()
	press("F6")
	t.eq(mod.overlay.open, false)
	t.truthy(has_log("menu not ready yet"))
	t.eq(#vise.native_calls > 0, true)
	for _, name in vise.native_calls do
		t.truthy(name ~= BLOCK, "no control block before the check")
	end
	seconds(45)
	press("F6")
	t.eq(mod.overlay.open, true)
	mod.overlay.root.build = function()
		error("bad rows")
	end
	press("F7") -- place_key still works in the same tick
	t.truthy(has_log("menu error: "))
	t.eq(#mod.containers(), 1)
	local n = 0
	tick(3)
	for _, line in vise.logs do
		if string.find(line, "menu error: ", 1, true) then
			n += 1
		end
	end
	t.eq(n, 1, "logged once while it repeats")
end)

t.test("overlay menu: pad RB + d-pad up opens it, d-pad and A/B navigate", function()
	local mod = overlay_boot()
	mod.player:add("bandage", 2)
	vise._pad_press("DPAD_UP")
	tick()
	t.eq(mod.overlay.open, false, "d-pad up alone does nothing")
	vise._pad_hold("RB", true)
	vise._pad_press("DPAD_UP")
	tick()
	vise._pad_hold("RB", false)
	t.eq(mod.overlay.open, true)
	vise._pad_press("DPAD_DOWN")
	tick()
	vise._pad_press("DPAD_DOWN")
	tick()
	t.eq(current(mod).items[current(mod).index].label, "Bandage  x2")
	vise._pad_press("A")
	tick()
	t.eq(current(mod).subtitle, "BANDAGE")
	vise._pad_press("B")
	tick()
	vise._pad_press("B")
	tick()
	t.eq(mod.overlay.open, false)
end)

t.test("overlay menu: settings change the scale and side; rows update while open", function()
	local mod = overlay_boot()
	press("F6")
	vise._hud()
	local x_left
	for _, c in vise._draws do
		if c[1] == "draw_rect" then
			x_left = c[2]
			break
		end
	end
	choose(mod, "Settings")
	current(mod).index = 3
	press("RIGHT") -- Menu Side: Right
	vise._hud()
	local x_right
	for _, c in vise._draws do
		if c[1] == "draw_rect" then
			x_right = c[2]
			break
		end
	end
	t.truthy(x_left < 100 and x_right > 1000, "moved to the right side")
	press("BACKSPACE")
	mod.player:add("cloth", 2) -- e.g. looted while the menu is open
	tick()
	vise._hud()
	t.eq(drawn_text("Cloth  x2"), 1)
end)

t.test("overlay menu: notices show as a toast, open or closed", function()
	local mod = overlay_boot(nil, { { "place_key = nil,", "place_key = \"F6\"," } })
	-- F6 is both keys here: it places a container and opens the menu
	press("F6")
	tick()
	vise._hud()
	t.eq(drawn_text("Test container placed."), 1, "toast")
	t.truthy(has_log("notice: Test container placed."))
	t.eq(mod.overlay.open, true)
	seconds(4)
	vise._hud()
	t.eq(drawn_text("Test container placed."), 0, "expired")
end)

t.test("overlay menu: a draw error is contained and logged from the tick; the HUD keeps drawing", function()
	local mod = overlay_boot()
	press("F6")
	local real = vise.ui.draw_rect
	vise.ui.draw_rect = function()
		error("boom")
	end
	vise._hud()
	tick()
	t.truthy(has_log("menu draw error"))
	vise._hud()
	tick()
	local n = 0
	for _, line in vise.logs do
		if string.find(line, "menu draw error", 1, true) then
			n += 1
		end
	end
	t.eq(n, 1, "a repeating draw error is logged once")
	vise.ui.draw_rect = real
	vise._hud()
	t.eq(drawn_text("INVENTORY"), 1, "the callback was not dropped")
	t.eq(mod.overlay.open, true)
end)

t.test("overlay menu: without overlay frames by ui_start_delay, the ui_kit list starts", function()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
	local mod = boot(nil, nil, false, { OVERLAY }, true) -- overlay off: no HUD frames
	t.eq(mod.ui_mode, "overlay")
	seconds(45)
	t.truthy(has_log("no overlay frames yet"))
	t.eq(mod.ui_mode, "on")
	t.truthy(UI._state.registered["Vanta Inventory"])
	press("F6")
	t.eq(mod.overlay.open, false, "F6 does nothing after the fallback")
	local ok_mod = overlay_boot()
	seconds(45)
	t.truthy(has_log("overlay menu ready: 1 overlay frames"))
	t.eq(ok_mod.ui_mode, "overlay")
end)

t.test("overlay menu: restore_all closes it; a failed banner image draws a solid banner", function()
	local mod = overlay_boot(nil, nil, false)
	press("F6")
	vise._hud()
	t.eq(drawn_text("INVENTORY"), 1)
	t.eq({ vise._draws[1][1], vise._draws[1][2] }, { "draw_image", "vanta_icons/banner.png" })
	t.eq(vise._draws[2][1], "draw_rect", "the solid banner after the refused image")
	vise.events.emit("vise.mods.restore_all", {})
	tick()
	t.eq(mod.overlay.open, false)
end)

return t.finish()
