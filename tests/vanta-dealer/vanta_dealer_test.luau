-- mods/vanta-dealer/vanta-dealer.luau: the trade model on its own, then the whole script on the
-- vise mock with the prompt_helpers stand-in, two scripted natives (PLAYER_PED_ID,
-- GET_ENTITY_COORDS), VISE::_CREATE_PED when a test scripts it, and a peer script standing in
-- for the inventory owner: it answers vanta_inventory:give / take on vanta_inventory:result with
-- the same payload as vanta-inventory (see vanta_inventory_test), synchronously.
local t = require("testkit")
local vise_mock = require("vise_mock")
local Prompt = require("prompt_helpers")

local PED = "\1" .. string.rep("\0", 15)
local world: any = { x = 100, y = 200, z = 30, natives_ok = true }

local KEY = tostring(0x35) -- top-row 5, as the mock names a numeric key
local NO_KEY = { "dealer_key = 0x35 :: number?,", "dealer_key = nil :: number?," }

local function boot(box: any?, bus: any?, edits: { any }?)
	vise = vise_mock.new({ runtime = true, storage_box = box, event_bus = bus })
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
	Prompt._reset()
	local mod = load_mod_script("vanta-dealer", edits)
	return mod, vise
end

local function has_log(fragment: string): boolean
	for _, line in vise.logs do
		if string.find(line, fragment, 1, true) then
			return true
		end
	end
	return false
end

local function count_log(fragment: string): number
	local n = 0
	for _, line in vise.logs do
		if string.find(line, fragment, 1, true) then
			n += 1
		end
	end
	return n
end

local function play(seconds: number, dt: number?)
	local step = dt or 0.25
	local left = seconds
	while left > 1e-9 do
		local d = math.min(step, left)
		vise._tick(d)
		left -= d
	end
end

-- The inventory owner stand-in. `held` is what the player carries; `refuse_give[item]` makes a
-- give of that item fail the way a full inventory does.
local function owner(bus: any, held: { [string]: number })
	local other = vise_mock.new({ runtime = true, event_bus = bus })
	local o = { held = held, refuse_give = {}, silent_give = {}, ops = {} }
	local function reply(op, req, ok, code)
		other.events.emit("vanta_inventory:result", {
			op = op, ok = ok, code = code, item = req.item, count = req.count, request = req.request,
		})
	end
	other.events.on("vanta_inventory:give", function(req)
		table.insert(o.ops, "give " .. req.item .. " " .. req.count)
		if o.silent_give[req.item] then
			return
		end
		if o.refuse_give[req.item] then
			reply("give", req, false, "too_heavy")
			return
		end
		o.held[req.item] = (o.held[req.item] or 0) + req.count
		reply("give", req, true, nil)
	end)
	other.events.on("vanta_inventory:take", function(req)
		table.insert(o.ops, "take " .. req.item .. " " .. req.count)
		if (o.held[req.item] or 0) < req.count then
			reply("take", req, false, "not_enough")
			return
		end
		o.held[req.item] -= req.count
		if o.held[req.item] == 0 then
			o.held[req.item] = nil
		end
		reply("take", req, true, nil)
	end)
	o.vise = other
	return o
end

-- Places a test dealer at the player's position with the place key; returns it.
local function place(mod: any): any
	vise._press(KEY)
	vise._tick(0.25)
	local list = mod.dealers()
	return list[#list]
end

-- Places a dealer, then stands at its first offer (buy water).
local function place_and_face(mod: any): any
	local d = place(mod)
	local ox, oy = mod.offer_point(d, 1)
	world.x, world.y = d.x + (ox - d.x) * 1.2, d.y + (oy - d.y) * 1.2
	return d
end

-- Moves the player next to offer `i` of dealer `d` (just outside the ring, same side).
local function stand_at(mod: any, d: any, i: number)
	local ox, oy = mod.offer_point(d, i)
	world.x, world.y, world.z = d.x + (ox - d.x) * 1.2, d.y + (oy - d.y) * 1.2, d.z
end

local function find_side(mod: any, side: string, item: string): number
	for i, s in mod.SIDES do
		if s.side == side and s.item == item then
			return i
		end
	end
	error("no offer " .. side .. " " .. item)
end

local function prompt_text(id: number?): string?
	local p = id and Prompt._state.live[id]
	return p and p.text
end

local function reset_world()
	world.x, world.y, world.z, world.natives_ok = 100, 200, 30, true
end

-- Model ---------------------------------------------------------------------------------------

t.test("model: catalog checks refuse free money, the money item and bad stock", function()
	reset_world()
	local mod = boot()
	local M = mod.Model
	t.eq({ M.check(mod.CATALOG) }, { true, nil }, "shipped catalog is valid")
	local function why(cat)
		local ok, w = M.check(cat)
		t.eq(ok, false)
		return w
	end
	t.truthy(string.find(why({ { item = "scrap", buy = 1, sell = 2, stock = 0, max = 5 } }), "free money", 1, true))
	t.truthy(string.find(why({ { item = "cash", buy = 1, stock = 0, max = 5 } }), "money", 1, true))
	t.truthy(string.find(why({ { item = "scrap", stock = 0, max = 5 } }), "neither", 1, true))
	t.truthy(string.find(why({ { item = "scrap", buy = 2, stock = 6, max = 5 } }), "stock", 1, true))
	t.truthy(string.find(why({ { item = "scrap", buy = 1.5, stock = 0, max = 5 } }), "integer", 1, true))
	t.truthy(string.find(why({ { item = "a", buy = 1, stock = 0, max = 1 }, { item = "a", buy = 1, stock = 0, max = 1 } }), "duplicate", 1, true))
	t.truthy(why({}) ~= nil)
end)

t.test("model: quotes, stock limits, commit and restock toward the base level", function()
	reset_world()
	local mod = boot()
	local b = mod.Model.new({ { item = "water_bottle", buy = 5, sell = 2, stock = 2, max = 3 }, { item = "scrap", sell = 1, stock = 0, max = 2 } })
	t.eq({ b:quote("buy", "water_bottle", 2) }, { 10, nil })
	t.eq({ b:quote("buy", "water_bottle", 3) }, { nil, "no_stock" })
	t.eq({ b:quote("buy", "scrap", 1) }, { nil, "not_traded" })
	t.eq({ b:quote("sell", "scrap", 2) }, { 2, nil })
	t.eq({ b:quote("sell", "scrap", 3) }, { nil, "dealer_full" })
	t.eq({ b:quote("buy", "water_bottle", 0) }, { nil, "bad_count" })
	t.eq({ b:quote("buy", "bandage", 1) }, { nil, "not_traded" })
	b:commit("buy", "water_bottle", 2)
	b:commit("sell", "scrap", 2)
	t.eq({ b.offers.water_bottle.stock, b.offers.scrap.stock }, { 0, 2 })
	t.eq(b:restock(59, 60), false, "not a full period yet")
	t.eq(b:restock(1, 60), true)
	t.eq({ b.offers.water_bottle.stock, b.offers.scrap.stock }, { 1, 1 }, "one unit each toward base")
	b:restock(600, 60)
	t.eq({ b.offers.water_bottle.stock, b.offers.scrap.stock }, { 2, 0 }, "stops at base")
	t.eq(b:restock(0 / 0, 60), false, "NaN ignored")
end)

t.test("model: records round-trip; bad records refused; values clamped; unknown items ignored", function()
	reset_world()
	local mod = boot()
	local b = mod.Model.new(mod.CATALOG)
	b.offers.water_bottle.stock = 1
	local text = b:encode()
	t.eq(string.sub(text, 1, 4), "vd1|")
	local c = mod.Model.new(mod.CATALOG)
	t.eq({ c:decode(text) }, { true, nil })
	t.eq(c.offers.water_bottle.stock, 1)
	t.eq({ c:decode("vd2|water_bottle=1") }, { false, "unsupported_version" })
	t.eq({ c:decode("water_bottle=1") }, { false, "corrupt" })
	t.eq({ c:decode("vd1|water_bottle=x") }, { false, "corrupt" })
	t.eq({ c:decode(42) }, { false, "corrupt" })
	t.eq({ c:decode("vd1|water_bottle=999,gold=3") }, { true, nil })
	t.eq(c.offers.water_bottle.stock, 12, "clamped to max")
	t.eq(c.offers.gold, nil)
end)

-- Script --------------------------------------------------------------------------------------

t.test("script: loads with no dealer, no key, no ped, no native at load", function()
	reset_world()
	local mod = boot()
	t.truthy(has_log("[vanta-dealer] ready v0.1.0 (0 dealers, 11 offers, prompts on, peds off)"))
	t.eq(#vise.native_calls, 0, "no native at load")
	play(1)
	t.eq(#Prompt._live(), 0)
	for _, name in vise.native_calls do
		t.truthy(name == "PLAYER::PLAYER_PED_ID" or name == "ENTITY::GET_ENTITY_COORDS", "only the position natives: " .. tostring(name))
	end
	t.eq(mod.CONFIG.dealer_key, 0x35)
	vise._unload("reload")
	mod = boot(nil, nil, { NO_KEY })
	vise._press(KEY)
	vise._tick(0.25)
	t.eq(#mod.dealers(), 0, "dealer_key = nil binds nothing")
end)

t.test("script: placing a dealer shows the nearest offer; walking around changes it", function()
	reset_world()
	local box = { entries = {} }
	local mod = boot(box, nil, nil)
	local d = place_and_face(mod)
	t.truthy(d ~= nil and d.id == "d1")
	t.truthy(has_log("dealer d1 placed at 100.00 200.00 30.00"))
	t.truthy(has_log("notice: Test dealer placed."))
	play(0.5)
	local live = Prompt._live()
	t.eq(#live, 1, "one prompt per dealer")
	t.eq(prompt_text(live[1]), "BUY Water Bottle - 5 cash (6 left)")
	local i = find_side(mod, "sell", "scrap")
	stand_at(mod, d, i)
	play(0.5)
	live = Prompt._live()
	t.eq(#live, 1)
	t.eq(prompt_text(live[1]), "SELL Scrap Metal - 1 cash")
	local p = Prompt._state.live[live[1]]
	local ox, oy = mod.offer_point(d, i)
	t.truthy(math.abs(p.x - ox) < 1e-6 and math.abs(p.y - oy) < 1e-6, "the prompt sits on its offer point")
	world.x = d.x + 10
	play(0.5)
	t.eq(#Prompt._live(), 0, "walking away removes it")
end)

t.test("script: buying takes cash, gives the item, lowers stock and saves it", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local box = { entries = {} }
	local mod = boot(box, bus, nil)
	local o = owner(bus, { cash = 12 })
	local heard = {}
	o.vise.events.on("vanta_dealer:trade", function(p)
		table.insert(heard, p)
	end)
	local d = place_and_face(mod)
	play(0.5)
	local pid = Prompt._live()[1]
	Prompt._press(pid)
	vise._tick(0.25)
	t.eq(o.held, { cash = 7, water_bottle = 1 })
	t.eq(o.ops, { "take cash 5", "give water_bottle 1" })
	t.eq(d.book.offers.water_bottle.stock, 5)
	t.truthy(has_log("dealer d1: sold 1 water_bottle for 5 cash (stock 5)"))
	t.truthy(has_log("notice: Bought Water Bottle for 5 cash."))
	t.eq(prompt_text(pid), "BUY Water Bottle - 5 cash (5 left)", "prompt text refreshed")
	t.eq(#heard, 1)
	t.eq({ heard[1].dealer, heard[1].side, heard[1].item, heard[1].price }, { "d1", "buy", "water_bottle", 5 })
	-- reload: the dealer and its stock are back
	vise._unload("reload")
	local mod2 = boot(box, bus, nil)
	t.eq(#mod2.dealers(), 1)
	t.eq(mod2.dealers()[1].book.offers.water_bottle.stock, 5)
	t.truthy(has_log("ready v0.1.0 (1 dealers"))
end)

t.test("script: a buy without enough cash changes nothing", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, nil)
	local o = owner(bus, { cash = 4 })
	local d = place_and_face(mod)
	play(0.5)
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.eq(o.held, { cash = 4 })
	t.eq(d.book.offers.water_bottle.stock, 6)
	t.truthy(has_log("notice: You need 5 cash."))
	t.truthy(has_log("buy water_bottle refused: take cash: not_enough"))
end)

t.test("script: when the item can't be given, the cash goes back (all or nothing)", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, nil)
	local o = owner(bus, { cash = 10 })
	o.refuse_give.water_bottle = true
	local d = place_and_face(mod)
	play(0.5)
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.eq(o.held, { cash = 10 }, "refunded")
	t.eq(o.ops, { "take cash 5", "give water_bottle 1", "give cash 5" })
	t.eq(d.book.offers.water_bottle.stock, 6)
	t.truthy(has_log("give water_bottle: too_heavy (refunded)"))
	t.truthy(has_log("notice: No room in your inventory."))
	-- a refund that fails too is logged loudly
	o.refuse_give.cash = true
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.truthy(has_log("REFUND FAILED: cash x5 not given back (too_heavy)"))
end)

t.test("script: selling takes the item and pays; the dealer stops buying when full", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, { { "{ item = \"scrap\", buy = nil, sell = 1, stock = 0, max = 40 }", "{ item = \"scrap\", buy = nil, sell = 1, stock = 0, max = 1 }" } })
	local o = owner(bus, { scrap = 3 })
	local d = place(mod)
	stand_at(mod, d, find_side(mod, "sell", "scrap"))
	play(0.5)
	local pid = Prompt._live()[1]
	Prompt._press(pid)
	vise._tick(0.25)
	t.eq(o.held, { scrap = 2, cash = 1 })
	t.eq(d.book.offers.scrap.stock, 1)
	t.truthy(has_log("notice: Sold Scrap Metal for 1 cash."))
	t.eq(prompt_text(pid), "NOT BUYING Scrap Metal")
	Prompt._press(pid)
	vise._tick(0.25)
	t.eq(o.held, { scrap = 2, cash = 1 }, "nothing moved")
	t.truthy(has_log("notice: The dealer won't take more Scrap Metal."))
	-- selling what you don't have
	stand_at(mod, d, find_side(mod, "sell", "bandage"))
	play(0.5)
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.truthy(has_log("notice: You have no Bandage."))
end)

t.test("script: sold out, and stock comes back over time (saved)", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local box = { entries = {} }
	local mod = boot(box, bus, nil)
	local o = owner(bus, { cash = 100 })
	local d = place(mod)
	stand_at(mod, d, find_side(mod, "buy", "jerry_can"))
	play(0.5)
	local pid = Prompt._live()[1]
	Prompt._press(pid)
	vise._tick(0.25)
	t.eq(o.held.jerry_can, 1)
	t.eq(prompt_text(pid), "SOLD OUT Jerry Can")
	Prompt._press(pid)
	vise._tick(0.25)
	t.truthy(has_log("notice: Sold out."))
	t.eq(o.held.jerry_can, 1)
	play(mod.CONFIG.restock_seconds + 1, 1)
	t.eq(d.book.offers.jerry_can.stock, 1, "restocked")
	t.truthy(string.find(box.entries["vd:stock:d1"], "jerry_can=1", 1, true) ~= nil, "restock saved")
end)

t.test("script: no inventory owner on the bus: trading says so, nothing breaks", function()
	reset_world()
	local mod = boot(nil, nil, nil)
	local d = place_and_face(mod)
	play(0.5)
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.truthy(has_log("notice: Trading is unavailable (no inventory)."))
	t.eq(d.book.offers.water_bottle.stock, 6)
	t.eq(count_log("error in"), 0)
end)

t.test("script: the place key removes a dealer within 5 m, and its record", function()
	reset_world()
	local box = { entries = {} }
	local mod = boot(box, nil, nil)
	place(mod)
	play(0.5)
	t.truthy(box.entries["vd:stock:d1"] ~= nil)
	world.x += 3
	place(mod)
	t.eq(#mod.dealers(), 0)
	t.truthy(has_log("dealer d1 removed"))
	t.eq(box.entries["vd:stock:d1"], nil)
	t.eq(#Prompt._live(), 0)
	t.eq(box.entries["vd:dealers"], {})
end)

t.test("script: bad saved records are ignored with a log line", function()
	reset_world()
	local box = { entries = {
		["vd:dealers"] = { { id = "d1", x = 1, y = 2, z = 3 }, { id = "zz", x = 1, y = 2, z = 3 }, { id = "d2", x = 0 / 0, y = 0, z = 0 }, "x" },
		["vd:stock:d1"] = "garbage",
	} }
	local mod = boot(box, nil)
	t.eq(#mod.dealers(), 1)
	t.eq(count_log("ignored saved dealer record"), 3)
	t.truthy(has_log("stock of dealer d1 not loaded (corrupt); starting full"))
	box.entries["vd:dealers"] = "nope"
	boot(box, nil)
	t.truthy(has_log("ignored saved dealer list (not a table)"))
end)

t.test("script: player position lost pauses prompts; restore_all removes them", function()
	reset_world()
	local mod = boot(nil, nil, nil)
	place_and_face(mod)
	play(0.5)
	t.eq(#Prompt._live(), 1)
	vise.events.emit("vise.mods.restore_all", {})
	vise._tick(0.25)
	t.truthy(has_log("restore_all: prompts removed"))
	world.natives_ok = false
	play(0.5)
	t.truthy(has_log("player position unavailable; prompts paused"))
	t.eq(#Prompt._live(), 0)
	world.natives_ok = true
	play(0.5)
	t.truthy(has_log("player position available again"))
	t.eq(#Prompt._live(), 1)
	t.eq(count_log("error in"), 0)
end)

t.test("script: Shift+5 asks the owner for test cash", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, nil)
	local o = owner(bus, {})
	vise._press(KEY)
	vise._press("SHIFT")
	vise._tick(0.25)
	t.eq(o.held, { cash = 20 })
	t.truthy(has_log("TEST give 20 cash: ok"))
	t.eq(#mod.dealers(), 0, "Shift+5 does not place a dealer")
end)

t.test("script: an unanswered give is not refunded (its outcome is unknown)", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus, nil)
	local o = owner(bus, { cash = 10 })
	o.silent_give.water_bottle = true
	local d = place_and_face(mod)
	play(0.5)
	Prompt._press(Prompt._live()[1])
	vise._tick(0.25)
	t.eq(o.ops, { "take cash 5", "give water_bottle 1" }, "no refund attempted")
	t.truthy(has_log("TRADE UNKNOWN: cash x5 taken, give of water_bottle x1 not answered (no_answer); no refund"))
	t.eq(d.book.offers.water_bottle.stock, 6, "stock unchanged")
end)

t.test("script: a late take answer is given back", function()
	reset_world()
	local bus = vise_mock.new_event_bus()
	boot(nil, bus)
	local o = owner(bus, {})
	o.vise.events.emit("vanta_inventory:result", { op = "take", ok = true, item = "cash", count = 5, request = "vanta-dealer:99" })
	t.eq(o.held, { cash = 5 })
	t.truthy(has_log("late take of cash x5 (vanta-dealer:99) given back"))
	o.vise.events.emit("vanta_inventory:result", { op = "take", ok = true, item = "cash", count = 5, request = "someone-else" })
	t.eq(o.held, { cash = 5 }, "other scripts' answers are ignored")
end)

-- Dealer ped ----------------------------------------------------------------------------------

local SPAWN_ON = { "spawn_peds = false,", "spawn_peds = true," }
local MODEL = { "ped_model = nil :: string?,", 'ped_model = "0xB7431D4F0C0A634F" :: string?,' }

local function script_spawn(results: { any })
	local calls = {}
	vise.natives["VISE::_CREATE_PED"] = function(sig, model, x, y, z, heading)
		table.insert(calls, { sig = sig, model = model, x = x, y = y, z = z, heading = heading })
		local r = results[#calls] or results[#results]
		if r == "error" then
			error("vise.native.call failed: unavailable")
		end
		return r
	end
	return calls
end

t.test("ped: on with no model: logged once, never called", function()
	reset_world()
	local mod = boot(nil, nil, { SPAWN_ON })
	local calls = script_spawn({ 1 })
	place(mod)
	play(60, 1)
	t.eq(#calls, 0)
	t.eq(count_log("ped_model is not a 64-bit hex hash"), 1)
	t.truthy(has_log("peds on"))
end)

t.test("ped: waits for the start delay, then one call; never again once queued", function()
	reset_world()
	local mod = boot(nil, nil, { SPAWN_ON, MODEL })
	local calls = script_spawn({ 1 })
	place(mod)
	play(40, 0.25)
	t.eq(#calls, 0, "not before 45 s of valid position")
	world.natives_ok = false
	play(10, 0.25)
	world.natives_ok = true
	play(40, 0.25)
	t.eq(#calls, 0, "the delay restarts after the position is lost")
	play(10, 0.25)
	t.eq(#calls, 1)
	t.eq(calls[1], { sig = "u64,v3,f32->i32", model = "0xB7431D4F0C0A634F", x = 100, y = 200, z = 30, heading = 0 })
	t.truthy(has_log("dealer d1: ped spawn queued at 100.00 200.00 30.00 (no handle; check in game)"))
	play(60, 1)
	t.eq(#calls, 1, "never retried after a queued spawn")
end)

t.test("ped: a 0 is retried a few times; an error stops all spawns", function()
	reset_world()
	local mod = boot(nil, nil, { SPAWN_ON, MODEL })
	local calls = script_spawn({ 0 })
	place(mod)
	play(120, 0.25)
	t.eq(#calls, 4, "one try and three retries")
	t.truthy(has_log("ped spawn not queued (0), try 4 of 4"))
	vise._unload("reload")
	mod = boot(nil, nil, { SPAWN_ON, MODEL })
	calls = script_spawn({ "error" })
	place(mod)
	world.x += 20
	place(mod)
	play(120, 0.25)
	t.eq(#calls, 1, "one failure disables spawns for the load")
	t.truthy(has_log("ped spawn failed, no more spawns this load"))
	t.eq(count_log("error in"), 0)
end)

t.test("ped: only a dealer near the player gets its ped", function()
	reset_world()
	local mod = boot(nil, nil, { SPAWN_ON, MODEL })
	local calls = script_spawn({ 1 })
	place(mod)
	world.x += 100
	play(60, 0.5)
	t.eq(#calls, 0, "100 m away: no spawn")
	world.x -= 100
	play(1, 0.25)
	t.eq(#calls, 1, "back in range")
end)

return t.finish()
