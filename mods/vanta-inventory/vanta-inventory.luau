-- Vanta Inventory — v0.4.0
-- The inventory owner script (decision: one VISE script owns the inventories and saving; other
-- mods talk to it through vise.events). First playable loop: search a loot container, take its
-- items, see them on the inventory page, use one.
--
-- Keys: with CONFIG.ui = true / "list" (default) the page opens from ui_kit's shared Mods page
-- (F10 / LB+RB) and the script binds no key; with "menu_overlay" F6 or pad RB + D-pad up opens a
-- list menu drawn on the VISE overlay (vanta_menu; needs enable_overlay=true, and without overlay
-- frames it falls back to the ui_kit list); with "menu" from vise-menu (F4 -> Extensions & Custom
-- Menus); with false there is no page. A page row places a test container where the player stands.
-- A container shows the game's interaction prompt within CONFIG.prompt_range.
--
-- Natives (see README "Natives used"): PLAYER::PLAYER_PED_ID and ENTITY::GET_ENTITY_COORDS,
-- called directly, inside vise.on_tick, each in pcall; with the overlay menu open and
-- CONFIG.menu_block_controls, PAD::DISABLE_CONTROL_ACTION on the tick (as VISE's ui_kit_game).
-- Prompts only through VISE's prompt_helpers; drawing through VISE's ui_kit (true / "list") or
-- the VISE overlay (vise.ui, "menu_overlay"); "menu" and false draw nothing. Ownership logic is
-- vanta_core (D-003).
--
-- Needs VISE 0.4.0: scripts\lib\vanta_core.luau, scripts\lib\vanta_core\*.luau, and VISE's own
-- prompt_helpers.luau, plus ui_kit*.luau (+ ui_kit_atlas.png) or menu_bridge.luau for the page,
-- in scripts\lib; for "menu_overlay" scripts\lib\vanta_menu.luau and scripts\vanta_icons\*.png.

local VERSION = "0.4.0"
local TAG = "[vanta-inventory]"

-- Settings. Risky features: none (the mod only adds prompts and a page).
local CONFIG = {
	-- The inventory page: true or "list" = ui_kit (F10 -> Mods), "menu_overlay" = list menu on the
	-- VISE overlay (T-403; needs enable_overlay=true in vise.ini; to become the default once
	-- validated in game), "menu" = vise-menu through menu_bridge (F4 -> Extensions & Custom Menus;
	-- no game UI calls), false = no page and ui_kit is never loaded. Containers, prompts, saving and
	-- the events API work the same in all of them.
	ui = true,
	-- With ui = true, ui_kit is required and ticked only once the player ped has been valid for
	-- this many seconds in a row (0 = on the first tick with a valid ped). Hypothesis (L-114..118):
	-- ui_kit's game-UI start-up crashed when it ran at game start, before the session was ready.
	-- With "menu_overlay", if no overlay frame arrived by then, the ui_kit list starts instead.
	ui_start_delay = 45,
	-- Overlay menu (ui = "menu_overlay"). Keys reach the game too; see docs/MODDING-NOTES.md §5b.
	menu_key = "F6", -- vise.input key name: open or close the menu
	menu_pad = { "RB", "DPAD_UP" } :: { string }?, -- hold the first, press the second; nil = none
	-- While the menu is open, disable game actions each tick with PAD::DISABLE_CONTROL_ACTION
	-- (VISE ui_kit_game's call and list, minus walking and sprinting; vanta_menu.BLOCK_ACTIONS).
	menu_block_controls = true,
	menu_scale = 1.0, -- 0.75, 1.0, 1.25 or 1.5 (the Settings submenu changes it for the session)
	menu_side = "left", -- "left" or "right"
	icon_dir = "vanta_icons/", -- relative to <scripts>: <item id>.png shown left of item rows
	banner_image = "vanta_icons/banner.png" :: string?, -- nil = a solid banner
	slots = 12,
	max_weight = 25, -- same unit as the item weights below
	-- Optional direct keys (nil = none; F10 -> Mods -> Vanta Inventory always works). Set one
	-- only to a key the Manager approves in the key map (docs/MODDING-NOTES.md §5b): keys
	-- reach the game too, and F6 is the overlay menu's key there (menu_key).
	inventory_key = nil, -- a vise.input key name: open or close the page
	place_key = nil, -- a vise.input key name: place a test container
	prompt_range = 2.5, -- metres: the prompt appears
	prompt_release = 4.0, -- metres: the prompt goes away (keeps it from flickering at the edge)
	scan_interval = 0.25, -- seconds between player-position reads
	max_containers = 32,
	world_seed = 1, -- changes every container's roll
	place_loot = "roadside", -- loot table of placed test containers
	retry_interval = 1.0, -- seconds between retries of a refused save
	max_item_rows = 10, -- the ui_kit page stays well under its 360-sprite budget
}

-- Item content for this loop. Weights: one unit for all items.
local ITEMS = {
	{ id = "water_bottle", name = "Water Bottle", weight = 0.5, max_stack = 5, tags = { "drink", "consumable" } },
	{ id = "canned_food", name = "Canned Food", weight = 0.4, max_stack = 5, tags = { "food", "consumable" } },
	{ id = "bandage", name = "Bandage", weight = 0.1, max_stack = 10, tags = { "medical", "consumable" } },
	{ id = "scrap", name = "Scrap Metal", weight = 1, max_stack = 20, tags = { "material" } },
	-- Crafting materials (T-503, vanta-crafting).
	{ id = "cloth", name = "Cloth", weight = 0.2, max_stack = 10, tags = { "material" } },
	{ id = "duct_tape", name = "Duct Tape", weight = 0.2, max_stack = 5, tags = { "material" } },
	-- For vanta-fuel (T-501, agreed with S3): used from this page they announce item_consumed;
	-- vanta-fuel applies them to a vehicle in range or gives them back.
	{ id = "jerry_can", name = "Jerry Can", weight = 4, max_stack = 2, tags = { "fuel", "consumable" } },
	{ id = "repair_kit", name = "Repair Kit", weight = 2, max_stack = 3, tags = { "vehicle_part", "consumable" } },
	-- Money (T-602, vanta-dealer): an item, so trades are inventory moves like any other.
	{ id = "cash", name = "Cash", weight = 0, max_stack = 9999, tags = { "currency" } },
}

-- Loot tables: `rolls` picks, each an entry chosen by weight, with min..max units.
local LOOT_TABLES = {
	roadside = {
		rolls = 2,
		entries = {
			{ item = "water_bottle", weight = 4, min = 1, max = 2 },
			{ item = "canned_food", weight = 3, min = 1, max = 2 },
			{ item = "bandage", weight = 2, min = 1, max = 3 },
			{ item = "scrap", weight = 3, min = 1, max = 4 },
			{ item = "cloth", weight = 3, min = 1, max = 3 },
			{ item = "duct_tape", weight = 2, min = 1, max = 1 },
			{ item = "jerry_can", weight = 1, min = 1, max = 1 },
			{ item = "repair_kit", weight = 1, min = 1, max = 1 },
			{ item = "cash", weight = 2, min = 2, max = 10 },
		},
	},
	-- Supply drops (T-601, vanta-drops through vanta_inventory:add_container).
	supply = {
		rolls = 3,
		entries = {
			{ item = "repair_kit", weight = 2, min = 1, max = 1 },
			{ item = "jerry_can", weight = 2, min = 1, max = 1 },
			{ item = "bandage", weight = 3, min = 2, max = 3 },
			{ item = "canned_food", weight = 3, min = 2, max = 2 },
			{ item = "water_bottle", weight = 3, min = 2, max = 2 },
			{ item = "duct_tape", weight = 2, min = 1, max = 2 },
			{ item = "cash", weight = 3, min = 10, max = 40 },
		},
	},
}

-- Containers that always exist: { id = "start_1", x = .., y = .., z = .., loot = "roadside" }.
-- Empty on purpose: no position near the player's start is recorded yet. Place one from the
-- page ("Place Test Container Here"); the log line gives its coordinates, which can be copied here.
local FIXED_CONTAINERS = {}

local STORAGE_CONTAINERS = "vi:containers"
local CRATE_SLOTS = 8

local function log(message: string)
	vise.log(TAG .. " " .. message)
end

local core = require("vanta_core")
local UI: any, Bridge: any, Menu: any = nil, nil, nil
-- For the ready line: pending (ui_kit, not started yet), on, overlay, menu or off.
local ui_mode = "off"
if CONFIG.ui == true or CONFIG.ui == "list" then
	ui_mode = "pending" -- required later, from the tick (start_ui below)
elseif CONFIG.ui == "menu_overlay" then
	local ok, m = pcall(require, "vanta_menu")
	if ok and vise.ui and vise.ui.on_hud then
		Menu, ui_mode = m, "overlay"
	else
		log("overlay menu not available (" .. (if ok then "no vise.ui" else tostring(m)) .. "), using the ui_kit list")
		ui_mode = "pending"
	end
elseif CONFIG.ui == "menu" then
	local ok, m = pcall(require, "menu_bridge")
	if ok then
		Bridge, ui_mode = m, "menu"
	else
		log("menu_bridge not available, no inventory page: " .. tostring(m))
	end
elseif CONFIG.ui ~= false then
	log("CONFIG.ui must be true, \"list\", \"menu_overlay\", \"menu\" or false; no inventory page")
end
local overlay: any = nil -- the vanta_menu controller, built below the tick helpers
local prompt_ok, Prompt = pcall(require, "prompt_helpers")

if not prompt_ok then
	log("prompt_helpers not available, no container prompts: " .. tostring(Prompt))
	Prompt = nil
end

-- Content -----------------------------------------------------------------------------------

local reg = core.items.new()
do
	local ok, code, detail = reg:define_many(ITEMS)
	assert(ok, TAG .. " bad ITEMS: " .. tostring(code) .. " " .. tostring(detail))
end

local function check_loot_tables()
	for name, loot in LOOT_TABLES do
		assert(type(loot.rolls) == "number" and loot.rolls >= 1 and loot.rolls == math.floor(loot.rolls),
			TAG .. " loot " .. name .. ": rolls must be a positive integer")
		assert(type(loot.entries) == "table" and #loot.entries > 0, TAG .. " loot " .. name .. ": no entries")
		for i, e in loot.entries do
			local where = TAG .. " loot " .. name .. " entry " .. i
			assert(reg:has(e.item), where .. ": unknown item " .. tostring(e.item))
			assert(type(e.weight) == "number" and e.weight > 0, where .. ": weight must be > 0")
			assert(type(e.min) == "number" and type(e.max) == "number" and e.min >= 1 and e.max >= e.min
				and e.min == math.floor(e.min) and e.max == math.floor(e.max), where .. ": need integers 1 <= min <= max")
		end
	end
	assert(LOOT_TABLES[CONFIG.place_loot], TAG .. " CONFIG.place_loot names no loot table")
end
check_loot_tables()

-- Seeded rolls: the same container always rolls the same loot (Park-Miller generator; all
-- products stay below 2^53, so the numbers are exact in Luau doubles).
local MODULUS = 2147483647

local function hash_text(text: string): number
	local h = 7
	for i = 1, #text do
		h = (h * 31 + string.byte(text, i)) % MODULUS
	end
	return h
end

local function make_rng(seed: number): () -> number
	local state = seed % (MODULUS - 1) + 1
	return function(): number
		state = (state * 48271) % MODULUS
		return (state - 1) / (MODULUS - 1)
	end
end

local function container_seed(id: string): number
	return (hash_text(id) + CONFIG.world_seed * 7919) % MODULUS
end

-- Returns { { item, count } } merged by item and sorted by item id.
local function roll_loot(loot: any, seed: number): { { item: string, count: number } }
	local rng = make_rng(seed)
	local total = 0
	for _, e in loot.entries do
		total += e.weight
	end
	local counts: { [string]: number } = {}
	for _ = 1, loot.rolls do
		local pick = rng() * total
		local chosen = loot.entries[#loot.entries]
		for _, e in loot.entries do
			if pick < e.weight then
				chosen = e
				break
			end
			pick -= e.weight
		end
		local n = chosen.min + math.floor(rng() * (chosen.max - chosen.min + 1))
		counts[chosen.item] = (counts[chosen.item] or 0) + n
	end
	local out = {}
	for item, count in counts do
		table.insert(out, { item = item, count = count })
	end
	table.sort(out, function(a, b)
		return a.item < b.item
	end)
	return out
end

-- "2 Water Bottle, 1 Bandage" from { [item] = count }, sorted by item id.
local function describe(totals: { [string]: number }): string
	local ids = {}
	for id in totals do
		table.insert(ids, id)
	end
	table.sort(ids)
	local parts = {}
	for _, id in ids do
		local def = reg:get(id)
		table.insert(parts, string.format("%d %s", totals[id], def and def.name or id))
	end
	return table.concat(parts, ", ")
end

local function fmt(n: number): string
	return string.format("%.1f", n)
end

-- State -------------------------------------------------------------------------------------

local pending_notices: { string } = {}

-- Notices are queued and shown from the tick: event handlers may run where the game UI is not
-- reachable, and the tick is where ui_kit runs. Without ui_kit they go to the log (and, with the
-- vise-menu page, to its first row).
local function notify(text: string)
	table.insert(pending_notices, text)
end

local bus = core.events.new({ on_error = function(message, name)
	log("handler error on " .. name .. ": " .. message)
end })

-- Every vanta_core event goes out to other mods as "vanta_core:<name>".
bus:on_any(function(payload, name)
	local ok, err = pcall(vise.events.emit, "vanta_core:" .. name, payload)
	if not ok then
		log("could not forward " .. name .. ": " .. tostring(err))
	end
end)

local store = core.persistence.vise_store(vise.storage)
local player = core.inventory.new(reg, { id = "player", slots = CONFIG.slots, max_weight = CONFIG.max_weight, bus = bus })

-- Containers: { id, x, y, z, loot, seed, rolled, fixed, inv, drop?, emptied_sent? }. A drop is made
-- by another mod (vanta_inventory:add_container), which owns its lifetime: it is not in the saved
-- list and "Remove Test Containers" leaves it alone.
local containers: { any } = {}
local prompts: { [string]: number } = {} -- container id -> prompt id
local prompt_errors: { [string]: string } = {}

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function find_container(id: string): any
	for _, c in containers do
		if c.id == id then
			return c
		end
	end
	return nil
end

-- Saving -----------------------------------------------------------------------------------
-- Saved keys: "crate:<id>" (a container's contents; its existence means "already searched"),
-- "containers" (the placed containers' positions) and "player". A change marks keys dirty and
-- flushes at once; a refused write stays dirty and is retried from the tick. Writes go in that
-- order and stop at the first failure, so a crash or a refusal between two writes can lose loot
-- but never duplicate it: the container is recorded as searched before the player's record
-- gains its items.
local dirty: { [string]: boolean } = {}
local save_errors: { [string]: string } = {} -- last failure per key: logged once, again after a success

local function report_save(key: string, ok: boolean, code: string?, detail: string?)
	if ok then
		if save_errors[key] then
			log("save of " .. key .. " works again")
		end
		save_errors[key] = nil
		return
	end
	if save_errors[key] ~= tostring(code) then
		save_errors[key] = tostring(code)
		log(string.format("save of %s failed: %s %s", key, tostring(code), tostring(detail or "")))
		notify("Could not save; retrying.")
	end
end

local function write(key: string): boolean
	local ok, code, detail
	if key == "player" then
		ok, code, detail = core.persistence.save_inventory(store, "player", player)
	elseif key == "containers" then
		local list = {}
		for _, c in containers do
			if not c.fixed and not c.drop then
				table.insert(list, { id = c.id, x = c.x, y = c.y, z = c.z, loot = c.loot })
			end
		end
		local called, result = pcall(vise.storage.set, STORAGE_CONTAINERS, list)
		ok = called and result == true
		code = if not called then "storage_error" elseif not ok then "storage_rejected" else nil
		detail = if not called then tostring(result) else nil
	else
		local c = find_container(string.sub(key, 7))
		if c == nil then
			return true -- removed meanwhile
		end
		ok, code, detail = core.persistence.save_inventory(store, key, c.inv)
	end
	report_save(key, ok, code, detail)
	return ok
end

local function flush()
	local order = {}
	for key in dirty do
		if string.sub(key, 1, 6) == "crate:" then
			table.insert(order, key)
		end
	end
	table.sort(order)
	for _, key in { "containers", "player" } do
		if dirty[key] then
			table.insert(order, key)
		end
	end
	for _, key in order do
		if not write(key) then
			return -- keep the order: nothing after a failed write
		end
		dirty[key] = nil
	end
end

local function save(key: string)
	dirty[key] = true
	flush()
end

local function save_player()
	save("player")
end

local function save_containers()
	save("containers")
end

local function save_container(c: any)
	save("crate:" .. c.id)
end

do
	local ok, result, detail = core.persistence.load_inventory(store, "player", player, { drop_unknown = true })
	if ok then
		for _, d in result.dropped do
			log(string.format("dropped unknown item %s x%d from slot %d", d.item, d.count, d.slot))
		end
	elseif result ~= "not_found" then
		log("player inventory not loaded (" .. tostring(result) .. "): " .. tostring(detail) .. "; starting empty")
	end
end

local function new_container(id: string, x: number, y: number, z: number, loot: string, fixed: boolean)
	local c = {
		id = id, x = x, y = y, z = z, loot = loot, fixed = fixed, rolled = false,
		seed = container_seed(id),
		inv = core.inventory.new(reg, { id = "crate:" .. id, slots = CRATE_SLOTS, bus = bus }),
	}
	table.insert(containers, c)
	return c
end

-- A container with a contents record was searched; an unreadable record counts as searched
-- and empty, so bad data never re-rolls loot.
local function load_container_contents(c: any)
	local ok, code, detail = core.persistence.load_inventory(store, "crate:" .. c.id, c.inv, { drop_unknown = true })
	if ok then
		c.rolled = true
	elseif code ~= "not_found" then
		c.rolled = true
		log(string.format("container %s contents not loaded (%s): %s; treating it as searched and empty", c.id, tostring(code), tostring(detail)))
	end
end

do
	local placed: { any } = {}
	local seen: { [string]: boolean } = {}
	for _, f in FIXED_CONTAINERS do
		seen[f.id] = true
	end
	local called, list = pcall(vise.storage.get, STORAGE_CONTAINERS)
	if called and type(list) == "table" then
		for i, rec in ipairs(list) do
			if type(rec) == "table" and type(rec.id) == "string" and #rec.id > 0 and #rec.id <= 32
				and string.match(rec.id, "^[a-z0-9_]+$") and string.sub(rec.id, 1, 5) ~= "drop_" and finite(rec.x) and finite(rec.y) and finite(rec.z)
				and type(rec.loot) == "string" and LOOT_TABLES[rec.loot] and not seen[rec.id]
				and #placed < CONFIG.max_containers then
				seen[rec.id] = true
				table.insert(placed, rec)
			else
				log("ignored saved container record " .. i .. " (malformed, duplicate, unknown loot table or over the cap)")
			end
		end
	elseif called and list ~= nil then
		log("ignored saved container list (not an array)")
	end
	for _, f in FIXED_CONTAINERS do
		new_container(f.id, f.x, f.y, f.z, f.loot, true)
	end
	for _, rec in placed do
		new_container(rec.id, rec.x, rec.y, rec.z, rec.loot, false)
	end
	for _, c in containers do
		load_container_contents(c)
	end
end

-- Moves everything that fits; returns { [item] = count moved }.
local function take_all(from: any, to: any): { [string]: number }
	local moved: { [string]: number } = {}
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

local function emit(name: string, payload: any)
	local ok, err = pcall(vise.events.emit, name, payload)
	if not ok then
		log("could not emit " .. name .. ": " .. tostring(err))
	end
end

local function broadcast_state(reason: string)
	emit("vanta_inventory:state", {
		inventory = "player",
		reason = reason,
		items = player:totals(),
		weight = player:weight(),
		max_weight = CONFIG.max_weight,
		slots = CONFIG.slots,
		free_slots = player:free_slots(),
	})
end

local function prompt_text(c: any): string
	if c.rolled and c.inv:is_empty() then
		return "EMPTY"
	end
	return "SEARCH"
end

-- Tells the mod that owns a drop, once, that it has nothing left.
local function announce_emptied(c: any)
	if c.drop and c.rolled and not c.emptied_sent and c.inv:is_empty() then
		c.emptied_sent = true
		log("drop " .. c.id .. " is empty")
		emit("vanta_inventory:container_emptied", { id = c.id })
	end
end

local function refresh_prompt(c: any)
	local pid = prompts[c.id]
	if Prompt and pid then
		Prompt.set_text(pid, prompt_text(c))
	end
end

local function open_container(c: any)
	if not c.rolled then
		for _, drop in roll_loot(LOOT_TABLES[c.loot], c.seed) do
			local ok, code = c.inv:add(drop.item, drop.count)
			if not ok then
				log(string.format("container %s could not hold %d %s: %s", c.id, drop.count, drop.item, tostring(code)))
			end
		end
		c.rolled = true
		log(string.format("container %s rolled %s: %s", c.id, c.loot, describe(c.inv:totals())))
	end
	if c.inv:is_empty() then
		log("container " .. c.id .. " searched: empty")
		notify("Empty.")
	else
		local moved = take_all(c.inv, player)
		if next(moved) == nil then
			log("container " .. c.id .. " searched: no room for " .. describe(c.inv:totals()))
			notify("No room in your inventory.")
		else
			local left = c.inv:is_empty() and "" or (" (left: " .. describe(c.inv:totals()) .. ")")
			log(string.format("container %s looted: took %s%s", c.id, describe(moved), left))
			notify("Took " .. describe(moved) .. (c.inv:is_empty() and "." or ". Some did not fit."))
		end
	end
	save_container(c) -- first: records the container as searched
	save_player()
	refresh_prompt(c)
	broadcast_state("loot")
	announce_emptied(c)
end

-- Uses one unit of a consumable. Effects belong to other mods: they listen for
-- vanta_inventory:item_consumed.
local function consume(item_id: string): (boolean, string?)
	local def = reg:get(item_id)
	if def == nil then
		return false, "unknown_item"
	end
	if not def.tag_set.consumable then
		notify(def.name .. " can't be used.")
		return false, "not_consumable"
	end
	local ok, code = player:remove(item_id, 1)
	if not ok then
		notify("No " .. def.name .. " left.")
		return false, code
	end
	log("used 1 " .. item_id .. " (" .. player:count(item_id) .. " left)")
	notify("Used " .. def.name .. ".")
	emit("vanta_inventory:item_consumed", { inventory = "player", item = item_id })
	save_player()
	broadcast_state("use")
	return true, nil
end

local function forget_prompt(c: any)
	local pid = prompts[c.id]
	if Prompt and pid then
		Prompt.remove(pid)
	end
	prompts[c.id] = nil
end

local scan_timer = 0 -- seconds to the next position read
local read_position: () -> (number?, number?, number?) -- defined with the tick, below

-- Places a test container at the player's position (read now; runs from the tick, where the
-- page's rows and keys are handled).
local function place_container()
	local x, y, z = read_position()
	if x == nil then
		notify("Position unknown; try again.")
		log("place refused: player position unknown")
		return
	end
	local placed = 0
	local n = 0
	for _, c in containers do
		if not c.fixed then
			placed += 1
			n = math.max(n, tonumber(string.match(c.id, "^p(%d+)$")) or 0)
		end
	end
	if placed >= CONFIG.max_containers then
		notify("Too many containers (test containers and drops).")
		log("place refused: " .. placed .. " containers already (test containers and drops)")
		return
	end
	local id = "p" .. (n + 1)
	-- A record left by an earlier removal would make the new container load as searched.
	local cleared, code = store:delete("crate:" .. id)
	if not cleared then
		notify("Could not place a container; see the log.")
		log(string.format("place refused: could not clear an old crate:%s record: %s", id, tostring(code)))
		return
	end
	local c = new_container(id, x :: number, y :: number, z :: number, CONFIG.place_loot, false)
	log(string.format("container %s placed at %.2f %.2f %.2f (loot %s)", c.id, c.x, c.y, c.z, c.loot))
	notify("Test container placed.")
	save_containers()
	scan_timer = 0 -- show its prompt on the next tick
end

local function remove_placed_containers(): number
	local kept, gone = {}, {}
	for _, c in containers do
		if c.fixed or c.drop then
			table.insert(kept, c)
		else
			forget_prompt(c)
			prompt_errors[c.id] = nil
			dirty["crate:" .. c.id] = nil
			table.insert(gone, c.id)
		end
	end
	local removed = #gone
	containers = kept
	-- The list first, then the crate records: a crash or refusal in between leaves stale crate
	-- records (a later container with the same id would load as searched), never a listed
	-- container without its record (which would roll its loot again).
	save_containers()
	if dirty.containers then
		log("crate records of the removed containers kept until the container list saves")
	else
		for _, id in gone do
			local ok, code = store:delete("crate:" .. id)
			if not ok then
				log(string.format("could not delete crate:%s: %s", id, tostring(code)))
			end
		end
	end
	log("removed " .. removed .. " test containers")
	notify("Removed " .. removed .. " test containers.")
	return removed
end

-- Other mods ------------------------------------------------------------------------------
-- Requests (vise.events), answered on vanta_inventory:result { op, ok, code?, item?, count?, request? }:
--   vanta_inventory:query {}                    -> also vanta_inventory:state
--   vanta_inventory:give  { item, count, request? }
--   vanta_inventory:take  { item, count, request? }
--   vanta_inventory:use   { item, request? }
--   vanta_inventory:add_container    { id, x, y, z, loot, request? }  (id "drop_…", ≤ 32 chars)
--   vanta_inventory:remove_container { id, request? }
-- Sent: vanta_inventory:container_emptied { id } once, when a drop has nothing left.

local function reply(op: string, req: any, ok: boolean, code: string?)
	emit("vanta_inventory:result", {
		op = op, ok = ok, code = code,
		item = type(req) == "table" and type(req.item) == "string" and req.item or nil,
		count = type(req) == "table" and type(req.count) == "number" and req.count or nil,
		request = type(req) == "table" and (type(req.request) == "string" or type(req.request) == "number") and req.request or nil,
	})
end

vise.events.on("vanta_inventory:query", function()
	broadcast_state("query")
end)

for _, op in { "give", "take" } do
	vise.events.on("vanta_inventory:" .. op, function(req)
		if type(req) ~= "table" or type(req.item) ~= "string" or type(req.count) ~= "number" then
			reply(op, req, false, "bad_request")
			return
		end
		local ok, code
		if op == "give" then
			ok, code = player:add(req.item, req.count)
		else
			ok, code = player:remove(req.item, req.count)
		end
		log(string.format("%s %s x%s from another mod: %s", op, req.item, tostring(req.count), ok and "ok" or tostring(code)))
		if ok then
			save_player()
			broadcast_state(op)
		end
		reply(op, req, ok == true, if ok then nil else code)
	end)
end

vise.events.on("vanta_inventory:use", function(req)
	if type(req) ~= "table" or type(req.item) ~= "string" then
		reply("use", req, false, "bad_request")
		return
	end
	local ok, code = consume(req.item)
	reply("use", req, ok, code)
end)

-- Drops (T-601): containers another mod adds and removes. Not saved in the container list (the
-- owning mod re-adds its live drops after a reload, with the same id); their contents are saved
-- as "crate:<id>" like any container, so a re-added drop keeps what is left and never re-rolls.
-- Counted with placed containers against CONFIG.max_containers. A removed drop's prompt goes on
-- the next tick (prompts are natives; handlers may run off the tick). A crate record whose delete
-- failed is retried from the tick, and its id is refused (busy) until the delete lands, so a
-- stale record can't come back into a new drop.
local pending_prompt_removals: { number } = {}
local pending_deletes: { [string]: boolean } = {}

-- Deletes a drop's crate record and reads it back: vise.storage.remove answers false both for a
-- missing key and for a refused delete (a frozen store), and vise_store counts both as done.
local function delete_crate(id: string): (boolean, string?)
	local ok, code = store:delete("crate:" .. id)
	if not ok then
		return false, code
	end
	local value, read_code = store:read("crate:" .. id) -- nil, nil: gone
	if value ~= nil or read_code ~= nil then
		return false, if value ~= nil then "still_there" else tostring(read_code)
	end
	return true, nil
end

local function retry_deletes()
	for id in table.clone(pending_deletes) do
		local ok = delete_crate(id)
		if ok then
			pending_deletes[id] = nil
			log("crate:" .. id .. " deleted on retry")
		end
	end
end

local function container_reply(op: string, req: any, ok: boolean, code: string?)
	emit("vanta_inventory:result", {
		op = op, ok = ok, code = code,
		id = type(req) == "table" and type(req.id) == "string" and req.id or nil,
		request = type(req) == "table" and (type(req.request) == "string" or type(req.request) == "number") and req.request or nil,
	})
end

vise.events.on("vanta_inventory:add_container", function(req)
	local op = "add_container"
	if type(req) ~= "table" or type(req.id) ~= "string" or #req.id > 32 or not string.match(req.id, "^drop_[a-z0-9_]+$")
		or not finite(req.x) or not finite(req.y) or not finite(req.z) or type(req.loot) ~= "string" then
		container_reply(op, req, false, "bad_request")
		return
	end
	if LOOT_TABLES[req.loot] == nil then
		container_reply(op, req, false, "unknown_loot")
		return
	end
	if find_container(req.id) then
		container_reply(op, req, false, "duplicate_id")
		return
	end
	if pending_deletes[req.id] then
		container_reply(op, req, false, "busy")
		return
	end
	local count = 0
	for _, c in containers do
		if not c.fixed then
			count += 1
		end
	end
	if count >= CONFIG.max_containers then
		container_reply(op, req, false, "too_many")
		return
	end
	local c = new_container(req.id, req.x, req.y, req.z, req.loot, false)
	c.drop = true
	load_container_contents(c)
	log(string.format("drop %s added at %.2f %.2f %.2f (loot %s%s)", c.id, c.x, c.y, c.z, c.loot,
		if c.rolled then ", already searched" else ""))
	scan_timer = 0
	container_reply(op, req, true, nil)
	announce_emptied(c)
end)

vise.events.on("vanta_inventory:remove_container", function(req)
	local op = "remove_container"
	if type(req) ~= "table" or type(req.id) ~= "string" then
		container_reply(op, req, false, "bad_request")
		return
	end
	local c = find_container(req.id)
	if c == nil or not c.drop then
		container_reply(op, req, false, "not_found")
		return
	end
	local pid = prompts[c.id]
	if pid then
		table.insert(pending_prompt_removals, pid)
	end
	prompts[c.id] = nil
	prompt_errors[c.id] = nil
	dirty["crate:" .. c.id] = nil
	table.remove(containers, table.find(containers, c) :: number)
	local ok, code = delete_crate(c.id)
	if not ok then
		pending_deletes[c.id] = true
		log(string.format("could not delete crate:%s: %s; retrying from the tick", c.id, tostring(code)))
	end
	log("drop " .. c.id .. " removed")
	container_reply(op, req, true, nil)
end)

-- Inventory page (ui_kit) -------------------------------------------------------------------

local function build_rows(): { any }
	local rows = {}
	table.insert(rows, UI.info("Weight", fmt(player:weight()) .. " / " .. fmt(CONFIG.max_weight)))
	table.insert(rows, UI.info("Slots", (CONFIG.slots - player:free_slots()) .. " / " .. CONFIG.slots))
	local totals = player:totals()
	local ids = {}
	for id in totals do
		table.insert(ids, id)
	end
	table.sort(ids, function(a, b)
		return (reg:get(a) :: any).name < (reg:get(b) :: any).name
	end)
	if #ids == 0 then
		table.insert(rows, UI.info("Nothing carried"))
	end
	for i, id in ids do
		if i > CONFIG.max_item_rows then
			table.insert(rows, UI.info("+" .. (#ids - CONFIG.max_item_rows) .. " more"))
			break
		end
		local def = reg:get(id) :: any
		local label = string.format("%s x%d  %s", def.name, totals[id], fmt(def.weight * totals[id]))
		table.insert(rows, UI.action(label, function(screen)
			consume(id)
			screen:set_rows(build_rows())
		end, { id = id }))
	end
	local placed = 0
	for _, c in containers do
		if not c.fixed and not c.drop then
			placed += 1
		end
	end
	table.insert(rows, UI.action("Place Test Container Here", function(screen)
		place_container()
		screen:set_rows(build_rows())
	end, { id = "place_container" }))
	if placed > 0 then
		table.insert(rows, UI.action("Remove Test Containers", function(screen)
			remove_placed_containers()
			screen:set_rows(build_rows())
		end, { id = "remove_containers" }))
	end
	return rows
end

local menu = nil

-- Requires ui_kit and builds the page; called once from the tick (see ui_wait in step). Until
-- then notices go to the log. ui_kit registers its own unload handler and Mods-page listener
-- here, from the tick (it does so under pcall).
local function start_ui(waited: number)
	ui_mode = "off"
	local ok, m = pcall(require, "ui_kit")
	if not ok then
		log("ui_kit not available, no inventory page: " .. tostring(m))
		return
	end
	UI = m
	menu = UI.menu("Inventory", {}, {
		on_open = function(screen)
			screen:set_rows(build_rows())
		end,
	})
	UI.register("Vanta Inventory", menu, { desc = "Your items. Pick water, food or a bandage to use it." })
	if CONFIG.inventory_key then
		UI.open_with(menu, { key = CONFIG.inventory_key })
	end
	ui_mode = "on"
	log(string.format("ui_kit started (player ped valid for %.1f s)", waited))
end

-- Inventory page (vise-menu, CONFIG.ui = "menu") ------------------------------------------
-- menu_bridge pages are fixed rows: one per item kind (count 0 included), relabelled every tick
-- (a sync happens only when a label changed). Rows run from bridge:poll() in the tick.
-- vise-menu shows one custom_menu.json: another script syncing its own bridge (vehicle-access's
-- Vanta Console) replaces this page until this one syncs again, and the other way round.
local bridge: any, bridge_page: any = nil, nil
local last_notice = "Nothing yet."

local function bridge_labels()
	bridge_page:set_label("notice", last_notice)
	bridge_page:set_label("summary", string.format("Weight %s / %s   Slots %d / %d", fmt(player:weight()),
		fmt(CONFIG.max_weight), CONFIG.slots - player:free_slots(), CONFIG.slots))
	for _, def in ITEMS do
		local n = player:count(def.id)
		bridge_page:set_label("item." .. def.id, string.format("%s x%d  %s", def.name, n, fmt(def.weight * n)))
	end
end

if Bridge then
	bridge = Bridge.new()
	bridge_page = bridge:add_menu("vanta_inventory", "Vanta Inventory", "Your items. Pick water, food or a bandage to use it.")
	bridge_page:add_action("notice", last_notice, "The last thing that happened.", nil)
	bridge_page:add_action("summary", "Weight", "Weight carried and slots used.", nil)
	for _, def in ITEMS do
		local id = def.id
		bridge_page:add_action("item." .. id, def.name, "Use one (consumables only).", function()
			consume(id)
		end)
	end
	bridge_page:add_action("place_container", "Place Test Container Here", "A loot container where you stand.", function()
		place_container()
	end)
	bridge_page:add_action("remove_containers", "Remove Test Containers", "Removes every placed test container.", function()
		remove_placed_containers()
	end)
	bridge_labels()
end

-- Tick ----------------------------------------------------------------------------------------

local position_ok = true
local reported_errors: { [string]: boolean } = {}

local function call(name: string, sig: string, ...: any): (boolean, ...any)
	return pcall(vise.native.call, name, sig, ...)
end

read_position = function(): (number?, number?, number?)
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not vise.native.handle_valid(ped) then
		return nil, nil, nil
	end
	local ok_pos, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok_pos or not finite(x) or not finite(y) or not finite(z) then
		return nil, nil, nil
	end
	return x, y, z
end

local ped_ready = false -- the last position read worked (ped valid)

local function scan()
	local x, y, z = read_position()
	ped_ready = x ~= nil
	if x == nil then
		if position_ok then
			position_ok = false
			log("player position unavailable; prompts paused")
		end
		return
	end
	if not position_ok then
		position_ok = true
		log("player position available again")
	end
	if not Prompt then
		return
	end
	for _, c in containers do
		local dx, dy, dz = c.x - x, c.y - y, c.z - (z :: number)
		local d = math.sqrt(dx * dx + dy * dy + dz * dz)
		local pid = prompts[c.id]
		if pid and not Prompt.exists(pid) then
			-- The game dropped it (a save load): make it again. Remove first, in case the check
			-- was wrong, so two prompts never stack on one container.
			forget_prompt(c)
			pid = nil
		end
		if pid == nil and d <= CONFIG.prompt_range then
			local id, why = Prompt.at(c.x, c.y, c.z, prompt_text(c))
			if id then
				prompts[c.id] = id
				prompt_errors[c.id] = nil
				if why then
					log("prompt for container " .. c.id .. ": " .. why)
				end
			elseif prompt_errors[c.id] ~= why then
				prompt_errors[c.id] = why
				log("prompt for container " .. c.id .. " not shown: " .. tostring(why))
			end
		elseif pid and d > CONFIG.prompt_release then
			forget_prompt(c)
		end
	end
end

local retry_timer = 0
local restore_requested = false

-- vise.mods.restore_all (VISE cookbook): put the game back in a clean state. Ours: our
-- prompts and our page. Handled on the next tick, where natives may run. A container still in
-- range gets a fresh prompt from the next scan; nothing else of ours changes the game.
vise.events.on("vise.mods.restore_all", function()
	restore_requested = true
end)

local function restore_all()
	restore_requested = false
	if Prompt then
		for _, c in containers do
			forget_prompt(c)
		end
	end
	if UI and menu and UI.is_open and UI.is_open(menu) then
		menu:close()
	end
	if overlay then
		overlay.open = false
	end
	log("restore_all: prompts removed, page closed") -- the vise-menu page is vise-menu's to close
end

local ui_waited = 0

-- Overlay menu (CONFIG.ui = "menu_overlay", T-403) -----------------------------------------
-- Input, actions and the control block run on the tick; vise.ui.on_hud (registered at load, as
-- VISE requires) only draws the state the tick left. Both run under VISE's runtime lock. An error
-- in a HUD callback makes VISE drop it, so drawing runs in pcall and the error is logged here.

local overlay_checked = false -- the fallback check ran (see ui_start_delay)
local hud_frames = 0
local hud_error: string? = nil
local toast: string? = nil
local toast_left = 0
local block_failed = false -- every call refused: no more calls this session
local block_partial_logged = false
local last_logged_error: string? = nil
local menu_bindings: any = nil
local overlay_settings = {
	block = CONFIG.menu_block_controls,
	scale = CONFIG.menu_scale,
	side = CONFIG.menu_side,
}
local SCALES = { "0.75x", "1.00x", "1.25x", "1.50x" }
local SCALE_VALUES = { 0.75, 1.0, 1.25, 1.5 }
local SIDES = { "Left", "Right" }

local function item_def(id: string): any
	return reg:get(id)
end

-- Destroys `count` units of an item (there is no world item to drop yet).
local function discard(item_id: string, count: number)
	local def = item_def(item_id)
	local name = if def then def.name else item_id
	local ok, code = player:remove(item_id, count)
	if not ok then
		notify("Could not discard " .. name .. " (" .. tostring(code) .. ").")
		return
	end
	log(string.format("discarded %d %s (destroyed; %d left)", count, item_id, player:count(item_id)))
	notify(string.format("Discarded %d %s.", count, name))
	emit("vanta_inventory:item_discarded", { inventory = "player", item = item_id, count = count })
	save_player()
	broadcast_state("discard")
end

local function confirm_discard(ctl: any, item_id: string, count: number)
	local def = item_def(item_id)
	local name = if def then def.name else item_id
	local m = Menu.new("INVENTORY", "DISCARD?")
	m.items = {
		Menu.info(string.format("Discard %d %s?", count, name), nil, { desc = "Discarded items are destroyed." }),
		Menu.action("Yes", function(_, c)
			discard(item_id, count)
			Menu.pop(c, if player:count(item_id) > 0 then 1 else 2)
		end, { desc = "Destroy them." }),
		Menu.action("No", function(_, c)
			Menu.pop(c)
		end),
	}
	Menu.push(ctl, m)
	m.index = 3 -- "No" is selected first
end

local function item_menu(item_id: string): any
	local def = item_def(item_id)
	local name = if def then def.name else item_id
	return Menu.new("INVENTORY", string.upper(name), {
		build = function()
			local count = player:count(item_id)
			local rows = {
				Menu.info("Carried", "x" .. count),
				Menu.info("Weight", fmt((if def then def.weight else 0) * count)),
			}
			if count == 0 then
				return rows
			end
			if def and def.tag_set.consumable then
				table.insert(rows, Menu.action("Use", function(_, ctl)
					consume(item_id)
					if player:count(item_id) == 0 then
						Menu.pop(ctl)
					end
				end, { id = "use", desc = "Use one. Other mods apply its effect." }))
			end
			table.insert(rows, Menu.action("Discard 1", function(_, ctl)
				confirm_discard(ctl, item_id, 1)
			end, { id = "discard_1", desc = "Destroy one (asks first)." }))
			if count > 1 then
				table.insert(rows, Menu.action("Discard All", function(_, ctl)
					confirm_discard(ctl, item_id, player:count(item_id))
				end, { id = "discard_all", desc = "Destroy all " .. count .. " (asks first)." }))
			end
			return rows
		end,
	})
end

local function settings_menu(): any
	local scale_index = table.find(SCALE_VALUES, overlay_settings.scale) or 2
	return Menu.new("INVENTORY", "SETTINGS", { items = {
		Menu.checkbox("Block Game Controls", overlay_settings.block, function(_, checked)
			overlay_settings.block = checked
		end, { desc = "While this menu is open, disable the game's actions (not walking). For this session." }),
		Menu.list("Menu Scale", SCALES, scale_index, function(_, i)
			overlay_settings.scale = SCALE_VALUES[i]
		end, { desc = "Size of this menu. For this session; the default is CONFIG.menu_scale." }),
		Menu.list("Menu Side", SIDES, if overlay_settings.side == "right" then 2 else 1, function(_, i)
			overlay_settings.side = if i == 2 then "right" else "left"
		end, { desc = "Screen side of this menu. For this session." }),
	} })
end

local function build_main(): { any }
	local rows = {
		Menu.info("Weight", fmt(player:weight()) .. " / " .. fmt(CONFIG.max_weight), { id = "weight" }),
		Menu.info("Slots", (CONFIG.slots - player:free_slots()) .. " / " .. CONFIG.slots, { id = "slots" }),
	}
	local totals = player:totals()
	local ids = {}
	for id in totals do
		table.insert(ids, id)
	end
	table.sort(ids, function(a, b)
		return (reg:get(a) :: any).name < (reg:get(b) :: any).name
	end)
	if #ids == 0 then
		table.insert(rows, Menu.info("Nothing carried", nil, { id = "empty" }))
	end
	for _, id in ids do
		local def = reg:get(id) :: any
		table.insert(rows, Menu.submenu(string.format("%s  x%d", def.name, totals[id]), function()
			return item_menu(id)
		end, {
			id = "item:" .. id,
			right = fmt(def.weight * totals[id]),
			icon = CONFIG.icon_dir .. id .. ".png",
			desc = if def.tag_set.consumable then "Use or discard." else "Discard.",
		}))
	end
	table.insert(rows, Menu.action("Place Test Container Here", function()
		place_container()
	end, { id = "place", desc = "A test container with roadside loot, where you stand." }))
	local placed = 0
	for _, c in containers do
		if not c.fixed and not c.drop then
			placed += 1
		end
	end
	if placed > 0 then
		table.insert(rows, Menu.action("Remove Test Containers", function()
			remove_placed_containers()
		end, { id = "remove", desc = placed .. " placed. Drops are left alone." }))
	end
	table.insert(rows, Menu.submenu("Settings", settings_menu, { id = "settings", desc = "Menu options." }))
	return rows
end

if Menu then
	overlay = Menu.controller(Menu.new("INVENTORY", "ITEMS", { build = build_main }))
	menu_bindings = table.clone(Menu.DEFAULT_BINDINGS)
	menu_bindings.toggle = { CONFIG.menu_key }
	menu_bindings.toggle_pad = CONFIG.menu_pad
end

-- Logs an error once until a different one comes (a draw error repeats every frame).
local function log_changed(prefix: string, err: string)
	if err ~= last_logged_error then
		last_logged_error = err
		log(prefix .. err)
	end
end

-- The menu opens only once the overlay has shown frames and the player ped has been valid for
-- ui_start_delay (the check below): before that it could be invisible, and the control block
-- would run at game start.
local function overlay_ready(): boolean
	return overlay_checked and hud_frames > 0
end

local function overlay_input(dt: number)
	for _, action in Menu.read_actions(vise.input, overlay, menu_bindings, dt) do
		if action == "toggle" and not overlay.open and not overlay_ready() then
			log("menu not ready yet (waiting for the overlay and a valid player ped)")
		else
			Menu.handle(overlay, action)
		end
	end
	if overlay.open then
		Menu.refresh(Menu.current(overlay)) -- loot taken or items used elsewhere show at once
		if overlay_settings.block and not block_failed then
			local done, err = Menu.block_controls(call)
			if done == 0 then
				block_failed = true
				log("DISABLE_CONTROL_ACTION failed, game controls stay live: " .. tostring(err))
			elseif err and not block_partial_logged then
				block_partial_logged = true
				log("DISABLE_CONTROL_ACTION refused for some actions: " .. tostring(err))
			end
		end
	end
end

local function overlay_tick(dt: number)
	if hud_error then
		log_changed("menu draw error: ", hud_error)
		hud_error = nil
	end
	toast_left -= math.clamp(dt, 0, 1)
	if toast_left <= 0 then
		toast = nil
	end
	-- In its own pcall: an error here must not stop the rest of the tick (prompts, saving).
	local ok, err = pcall(overlay_input, dt)
	if not ok then
		log_changed("menu error: ", tostring(err))
	end
end

local function overlay_check(waited: number)
	overlay_checked = true
	if hud_frames > 0 then
		log(string.format("overlay menu ready: %d overlay frames (player ped valid for %.1f s)", hud_frames, waited))
		return
	end
	log("no overlay frames yet (enable_overlay=true in vise.ini?); starting the ui_kit list instead")
	overlay.open = false
	start_ui(waited)
end

local function draw_hud()
	hud_frames += 1
	if not overlay.open and toast == nil then
		return
	end
	local ui = vise.ui
	local vw, vh = ui.viewport_size()
	if vw <= 0 or vh <= 0 then
		return
	end
	Menu.draw(ui, overlay, vw, vh, {
		scale = overlay_settings.scale,
		side = overlay_settings.side,
		banner_image = CONFIG.banner_image,
	})
	if toast then
		Menu.draw_toast(ui, vw, vh, toast)
	end
end

if Menu then
	vise.ui.on_hud(function()
		local ok, err = pcall(draw_hud)
		if not ok and hud_error == nil then
			hud_error = tostring(err)
		end
	end)
end

local function step(dt: number)

	if #pending_prompt_removals > 0 then
		local ids = pending_prompt_removals
		pending_prompt_removals = {}
		for _, pid in ids do
			if Prompt then
				pcall(Prompt.remove, pid)
			end
		end
	end
	if next(pending_deletes) then
		retry_deletes()
	end
	if restore_requested then
		restore_all()
	end
	if next(dirty) ~= nil then
		retry_timer -= dt
		if retry_timer <= 0 then
			retry_timer = CONFIG.retry_interval
			flush()
		end
	end
	scan_timer -= dt
	if scan_timer <= 0 then
		scan_timer = CONFIG.scan_interval
		scan()
	end
	if ui_mode == "pending" or (ui_mode == "overlay" and not overlay_checked) then
		if ped_ready then
			ui_waited += math.max(dt, 0)
			if ui_waited >= CONFIG.ui_start_delay then
				if ui_mode == "pending" then
					start_ui(ui_waited)
				else
					overlay_check(ui_waited)
				end
			end
		else
			ui_waited = 0 -- the delay counts from a ped that stays valid
		end
	end
	if ui_mode == "overlay" then
		overlay_tick(dt)
	end
	if CONFIG.place_key and vise.input.just_pressed(CONFIG.place_key) then
		place_container()
	end
	if Prompt then
		for _, c in table.clone(containers) do
			local pid = prompts[c.id]
			if pid and Prompt.pressed(pid) then
				open_container(c)
			end
		end
	end
end

local function report_once(where: string, err: any)
	local text = where .. ": " .. tostring(err)
	if not reported_errors[text] then
		reported_errors[text] = true
		log("error in " .. text)
	end
end

vise.on_tick(function(dt: number)
	if UI then
		local ok, err = pcall(UI.tick, dt)
		if not ok then
			report_once("ui_kit", err)
		end
	end
	if bridge then
		local polled, perr = pcall(bridge.poll, bridge) -- row actions run here, in the tick
		if not polled then
			report_once("menu poll", perr)
		end
	end
	local ok, err = pcall(step, dt)
	if not ok then
		report_once("tick", err)
	end
	if #pending_notices > 0 then
		local notices = pending_notices
		pending_notices = {}
		for _, text in notices do
			if UI then
				local shown, why = UI.notify(text)
				if not shown then
					report_once("notice", why)
				end
			elseif ui_mode == "overlay" then
				log("notice: " .. text)
				toast, toast_left = text, 3
			else
				log("notice: " .. text)
				last_notice = text
			end
		end
	end
	if bridge then
		local labelled, lerr = pcall(bridge_labels)
		if not labelled then
			report_once("menu labels", lerr)
		end
		local called, synced = pcall(bridge.sync, bridge)
		if not (called and synced) then
			report_once("menu sync", if called then "vise.menu.sync refused" else synced)
		end
	end
end)

-- VISE 0.4.0 runs "reload" and "removed" unload handlers on the script tick (natives work);
-- at "shutdown" natives are unavailable and the game is closing, so prompts are left alone.
vise.on_unload(function(reason: string)
	if Prompt and reason ~= "shutdown" then
		pcall(Prompt.remove_all)
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (player: %d items in %d slots, %d containers, ui %s, prompts %s)", VERSION,
	(function()
		local n = 0
		for _, count in player:totals() do
			n += count
		end
		return n
	end)(), CONFIG.slots - player:free_slots(), #containers, ui_mode, Prompt and "on" or "off"))

-- For the offline tests (VISE ignores what a script returns).
return setmetatable({
	VERSION = VERSION,
	CONFIG = CONFIG,
	LOOT_TABLES = LOOT_TABLES,
	roll_loot = roll_loot,
	container_seed = container_seed,
	player = player,
	containers = function()
		return containers
	end,
	prompts = prompts,
	bridge_page = bridge_page,
	consume = consume,
}, {
	__index = function(_, key)
		if key == "menu" then
			return menu -- built late (start_ui)
		elseif key == "ui_mode" then
			return ui_mode
		elseif key == "overlay" then
			return overlay
		elseif key == "hud_frames" then
			return hud_frames
		end
		return nil
	end,
})
