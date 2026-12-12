-- mods/vanta-fuel/vanta-fuel.luau run whole: the vise mock (runtime pieces), the prompt_helpers
-- stand-in, a scripted world of natives, and a fake vanta-inventory on the event bus.
local t = require("testkit")
local vise_mock = require("vise_mock")
local Prompt = require("prompt_helpers")

local PED = "\1" .. string.rep("\0", 15)
local CAR = "\2" .. string.rep("\0", 15)
local NPC = "\3" .. string.rep("\0", 15)
local NULL = string.rep("\0", 16)

local ALLOWED = {
	["PLAYER::PLAYER_PED_ID"] = true,
	["PED::GET_VEHICLE_PED_IS_USING"] = true,
	["ENTITY::DOES_ENTITY_EXIST"] = true,
	["VEHICLE::GET_PED_IN_VEHICLE_SEAT"] = true,
	["VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING"] = true,
	["ENTITY::GET_ENTITY_SPEED"] = true,
	["ENTITY::GET_ENTITY_COORDS"] = true,
	["VEHICLE::SET_VEHICLE_ENGINE_ON"] = true,
	["VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED"] = true,
	["VEHICLE::GET_VEHICLE_ENGINE_HEALTH"] = true,
	["VEHICLE::SET_VEHICLE_ENGINE_HEALTH"] = true,
}

local world: any
local engine_calls: { any }
local hotwire_calls: { any }
local health_writes: { number }
local notices: { string }
local inv: any -- fake inventory: { items = {}, alive = true, refuse = false, requests = {} }

local function reset_world()
	world = {
		in_car = false, driver = PED, running = false, speed = 0,
		px = 100, py = 200, pz = 30, cx = 101, cy = 200, cz = 30,
		car_exists = true, health = 1.0, natives_ok = true,
	}
	engine_calls, hotwire_calls, health_writes, notices = {}, {}, {}, {}
	inv = { items = { jerry_can = 2, repair_kit = 1 }, alive = true, refuse = false, requests = {} }
end

local function script_natives(v: any)
	local function guard()
		if not world.natives_ok then
			error("vise.native.call failed: unavailable")
		end
	end
	v.natives["PLAYER::PLAYER_PED_ID"] = function(sig)
		assert(sig == "->h")
		guard()
		return PED
	end
	v.natives["PED::GET_VEHICLE_PED_IS_USING"] = function(sig, ped, flag)
		assert(sig == "h,b->h" and ped == PED and flag == false)
		return if world.in_car then CAR else NULL
	end
	v.natives["ENTITY::DOES_ENTITY_EXIST"] = function(sig, h)
		assert(sig == "h->b")
		return h == PED or (h == CAR and world.car_exists)
	end
	v.natives["VEHICLE::GET_PED_IN_VEHICLE_SEAT"] = function(sig, h, seat)
		assert(sig == "h,i32->h" and h == CAR and seat == -1)
		return world.driver
	end
	v.natives["VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING"] = function(sig, h)
		assert(sig == "h->b" and h == CAR)
		return world.running
	end
	v.natives["ENTITY::GET_ENTITY_SPEED"] = function(sig, h)
		assert(sig == "h->f32" and h == CAR)
		return world.speed
	end
	v.natives["ENTITY::GET_ENTITY_COORDS"] = function(sig, h, flag)
		assert(sig == "h,b->v3" and flag == true)
		if h == PED then
			if world.in_car then
				return world.cx, world.cy, world.cz
			end
			return world.px, world.py, world.pz
		end
		assert(h == CAR)
		return world.cx, world.cy, world.cz
	end
	v.natives["VEHICLE::SET_VEHICLE_ENGINE_ON"] = function(sig, h, on, instantly, flag)
		assert(sig == "h,b,b,b->" and h == CAR)
		table.insert(engine_calls, { on, instantly, flag })
		if on == false then
			world.running = false
		end
	end
	v.natives["VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED"] = function(sig, h, on)
		assert(sig == "h,b->" and h == CAR)
		table.insert(hotwire_calls, on)
	end
	v.natives["VEHICLE::GET_VEHICLE_ENGINE_HEALTH"] = function(sig, h)
		assert(sig == "h->f32" and h == CAR)
		return world.health
	end
	v.natives["VEHICLE::SET_VEHICLE_ENGINE_HEALTH"] = function(sig, h, value)
		assert(sig == "h,f32->" and h == CAR)
		table.insert(health_writes, value)
		world.health = value
	end
end

-- The fake vanta-inventory, on the same bus as the mod (registered through the mod's own mock:
-- the bus delivers to every subscriber).
local function install_inventory(v: any)
	for _, op in { "take", "give" } do
		v.events.on("vanta_inventory:" .. op, function(req)
			if not inv.alive then
				return
			end
			table.insert(inv.requests, { op = op, item = req.item, count = req.count, request = req.request })
			local ok = not inv.refuse
			if op == "take" then
				ok = ok and (inv.items[req.item] or 0) >= req.count
				if ok then
					inv.items[req.item] -= req.count
				end
			elseif ok then
				inv.items[req.item] = (inv.items[req.item] or 0) + req.count
			end
			v.events.emit("vanta_inventory:result", { op = op, ok = ok, code = if ok then nil else "not_enough",
				item = req.item, count = req.count, request = req.request })
			v.events.emit("vanta_inventory:state", { inventory = "player", reason = op, items = table.clone(inv.items) })
		end)
	end
	v.events.on("vanta_inventory:query", function()
		v.events.emit("vanta_inventory:state", { inventory = "player", reason = "query", items = table.clone(inv.items) })
	end)
end

local mod: any

local function boot(box: any?, keep_world: boolean?, no_inventory: boolean?)
	if not keep_world then
		reset_world()
	end
	vise = vise_mock.new({ runtime = true, storage_box = box })
	vise.gameui = {
		notice = function(kind, title, body, pic, seconds)
			table.insert(notices, body)
			return #notices
		end,
	}
	script_natives(vise)
	Prompt._reset()
	if not no_inventory then
		install_inventory(vise)
	end
	mod = load_mod_script("vanta-fuel")
	return mod
end

local function tick(n: number?, dt: number?)
	for _ = 1, n or 1 do
		vise._tick(dt or 0.25)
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

local function has_notice(fragment: string): boolean
	for _, n in notices do
		if string.find(n, fragment, 1, true) then
			return true
		end
	end
	return false
end

local function car(): any
	return mod.vehicles[CAR]
end

local function drive(seconds: number, speed: number)
	world.in_car, world.running, world.speed = true, true, speed
	tick(math.floor(seconds / 0.25))
end

local function get_out()
	world.in_car, world.running, world.speed = false, false, 0
	tick(2)
end

local function press_prompt(key: string)
	local id = mod.prompts[key]
	assert(id, "no prompt " .. key)
	Prompt._press(id)
	tick(1) -- press seen, request sent, answer queued
	tick(1) -- answer handled
end

t.test("loads with no native call and logs ready", function()
	boot()
	t.eq(#vise.native_calls, 0)
	t.truthy(has_log("[vanta-fuel] ready v" .. mod.VERSION))
end)

t.test("entering a car tracks it and shows its fuel", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	t.truthy(v ~= nil)
	t.truthy(has_log("ENTER v1"))
	t.truthy(has_notice("Your car: fuel"))
	t.truthy(v.fuel >= 50 * 0.35 and v.fuel <= 50 * 0.9)
end)

t.test("driving drains fuel and wears the engine; a stopped engine burns nothing", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 40
	drive(60, 20)
	local burned = 40 - v.fuel
	t.near(burned, 0.034 * 60, 0.1)
	t.near(v.wear, 0.02 * 1.2, 0.002)
	world.running = false
	local before = v.fuel
	tick(40)
	t.eq(v.fuel, before)
end)

t.test("a passenger's car is not drained", function()
	boot()
	world.in_car, world.running, world.speed, world.driver = true, true, 20, NPC
	tick(40)
	t.eq(car(), nil)
	t.eq(#engine_calls, 0)
end)

t.test("an empty tank stops the engine and keeps it off", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 0.05
	drive(10, 20)
	t.eq(v.fuel, 0)
	t.truthy(#engine_calls >= 1)
	t.eq(engine_calls[1], { false, true, true })
	t.falsy(world.running)
	t.truthy(has_notice("Out of fuel"))
	t.truthy(has_log("STOP v1 needed (empty)"))
	-- the game starts it again: the mod cuts it again within a few ticks
	local n = #engine_calls
	world.running = true
	tick(2, 0.1)
	t.truthy(#engine_calls > n)
	t.falsy(world.running)
end)

t.test("low-fuel warnings come once per level", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 12.6 -- 25.2 %
	v.fuel_level = 0
	drive(20, 20)
	local count = 0
	for _, n in notices do
		if string.find(n, "Fuel low", 1, true) then
			count += 1
		end
	end
	t.eq(count, 1)
end)

t.test("jerry can from the prompt: take, refuel, engine released", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 0.01
	drive(2, 10)
	t.eq(v.fuel, 0)
	get_out()
	t.truthy(mod.prompts.jerry ~= nil, "jerry prompt shown next to the car")
	t.truthy(string.find(Prompt._state.live[mod.prompts.jerry].text, "JERRY CAN x2", 1, true))
	press_prompt("jerry")
	t.eq(inv.requests[1], { op = "take", item = "jerry_can", count = 1, request = "vanta-fuel:1" })
	t.eq(inv.items.jerry_can, 1)
	t.near(v.fuel, 10, 1e-9)
	t.truthy(has_log("REFUEL v1 jerry can +10.0 L"))
	t.eq(engine_calls[#engine_calls], { false, true, false })
	t.truthy(has_log("RELEASE v1 (refuelled)"))
	t.falsy(v.stopped)
end)

t.test("no jerry can: refused by the inventory, nothing changes", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 5
	get_out()
	inv.refuse = true
	press_prompt("jerry")
	t.near(v.fuel, 5, 1e-9)
	t.truthy(has_notice("You have no jerry can."))
	t.eq(next(mod.pending), nil)
end)

t.test("the prompt hides when the inventory says there are no cans", function()
	boot()
	inv.items.jerry_can = 0
	world.in_car = true
	tick(1)
	car().fuel = 5
	get_out()
	t.eq(mod.prompts.jerry, nil)
end)

t.test("vanta-inventory not running: told at once, no pending request", function()
	boot(nil, false, true)
	world.in_car = true
	tick(1)
	car().fuel = 5
	get_out()
	-- counts unknown (no state ever came): the prompt shows; pressing it reports the missing inventory
	press_prompt("jerry")
	t.truthy(has_notice("Vanta Inventory is not running."))
	t.eq(next(mod.pending), nil)
	t.near(car().fuel, 5, 1e-9)
end)

t.test("inventory silent: the request times out", function()
	boot()
	world.in_car = true
	tick(1)
	car().fuel = 5
	get_out()
	inv.alive = false -- handlers still registered, but they do not answer
	press_prompt("jerry")
	t.truthy(next(mod.pending) ~= nil)
	tick(16)
	t.eq(next(mod.pending), nil)
	t.truthy(has_notice("Vanta Inventory did not answer."))
end)

t.test("fuel point: key 0 places it, the prompt fills the parked car, key 0 removes it", function()
	local box = { entries = {} }
	boot(box)
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 10
	get_out()
	vise._press(tostring(0x30))
	tick(1)
	t.eq(#mod.stations(), 1)
	t.eq(mod.stations()[1].id, "t1")
	t.truthy(has_log("STATION t1 placed at 100.00 200.00 30.00"))
	t.eq(vise.storage.get("stations"), { { id = "t1", x = 100, y = 200, z = 30 } })
	tick(1)
	t.truthy(mod.prompts["station:t1"] ~= nil)
	press_prompt("station:t1")
	t.near(v.fuel, 50, 1e-9)
	t.truthy(has_log("REFUEL v1 station t1"))
	-- reload keeps the point
	vise._unload("reload")
	boot(box, true)
	t.eq(#mod.stations(), 1)
	tick(1)
	vise._press(tostring(0x30))
	tick(1)
	t.eq(#mod.stations(), 0)
	t.eq(vise.storage.get("stations"), {})
end)

t.test("fuel point: a car parked too far is not filled", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 10
	get_out()
	vise._press(tostring(0x30))
	tick(2)
	world.cx = 130
	press_prompt("station:t1")
	t.near(v.fuel, 10, 1e-9)
	t.truthy(has_notice("Park your car within 10 m"))
end)

t.test("repair kit: engine health written 1.0 once and read back later", function()
	boot()
	world.health = 0.5 -- as after vehicle-access key 9 (L-020)
	world.in_car = true
	tick(1)
	local v = car()
	t.near(mod.Model.condition(v), 0.5)
	t.truthy(has_notice("Engine worn: 50%"))
	get_out()
	t.truthy(mod.prompts.kit ~= nil)
	press_prompt("kit")
	t.eq(health_writes, { 1.0 })
	t.eq(inv.items.repair_kit, 0)
	t.eq(v.wear, 0)
	tick(2)
	t.truthy(has_log("REPAIR READBACK v1 wrote 1.00 read 1.00 (before 0.50)"))
	t.near(mod.Model.condition(v), 1)
	t.eq(health_writes, { 1.0 }, "no other engine-health write")
end)

t.test("engine health is never written while driving", function()
	boot()
	world.health = 0.7
	world.in_car = true
	tick(1)
	drive(120, 30)
	t.eq(health_writes, {})
end)

t.test("a worn-out engine stops like an empty tank", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 40
	v.wear = 0.9999
	drive(5, 30)
	t.eq(v.wear, 1)
	t.truthy(#engine_calls >= 1)
	t.truthy(has_notice("Engine worn out"))
end)

t.test("jerry can used from the inventory page with no car nearby is given back", function()
	boot()
	tick(1)
	vise.events.emit("vanta_inventory:item_consumed", { inventory = "player", item = "jerry_can" })
	tick(1)
	t.eq(inv.requests[1].op, "give")
	t.eq(inv.requests[1].item, "jerry_can")
	t.truthy(has_notice("No car nearby; item returned."))
end)

t.test("jerry can used from the inventory page while in the car refuels it", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 5
	vise.events.emit("vanta_inventory:item_consumed", { inventory = "player", item = "jerry_can" })
	tick(1)
	t.near(v.fuel, 15, 0.1)
	t.eq(#inv.requests, 0)
end)

t.test("a repair kit used from the inventory on a healthy car is given back", function()
	boot()
	world.in_car = true
	tick(1)
	vise.events.emit("vanta_inventory:item_consumed", { inventory = "player", item = "repair_kit" })
	tick(1)
	t.eq(health_writes, {})
	t.eq(inv.requests[1].op, "give")
	t.eq(inv.requests[1].item, "repair_kit")
	t.truthy(has_notice("kit returned"))
end)

t.test("item_consumed from another inventory is ignored", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 5
	vise.events.emit("vanta_inventory:item_consumed", { inventory = "crate:p1", item = "jerry_can" })
	tick(1)
	t.near(v.fuel, 5, 1e-9)
	t.eq(#inv.requests, 0)
end)

t.test("hotwire method: throttle disabled once, restored on refuel", function()
	boot()
	mod.CONFIG.stop_method = "hotwire"
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 0
	tick(4)
	t.eq(hotwire_calls, { true })
	t.eq(#engine_calls, 0)
	get_out()
	press_prompt("jerry")
	t.eq(hotwire_calls, { true, false })
end)

t.test("test keys: Shift+3 drains to 1 L, 3 shows the status, Shift+0 asks for test items", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 30
	vise._press(tostring(0x33))
	vise._press("SHIFT")
	tick(1)
	t.eq(v.fuel, 1)
	vise._press(tostring(0x33))
	tick(1)
	t.truthy(has_log("STATUS v1"))
	vise._press(tostring(0x30))
	vise._press("SHIFT")
	tick(1)
	t.eq(inv.items.jerry_can, 3)
	t.eq(inv.items.repair_kit, 2)
end)

t.test("unload: prompts removed and a held engine released; shutdown calls nothing", function()
	boot()
	world.in_car = true
	tick(1)
	car().fuel = 0
	world.running = true
	tick(2)
	t.truthy(car().stopped)
	get_out()
	t.truthy(#Prompt._live() > 0)
	local n = #engine_calls
	vise._unload("reload")
	t.eq(#Prompt._live(), 0)
	t.eq(engine_calls[n + 1], { false, true, false })
	t.truthy(has_log("unloaded (reload)"))

	boot()
	world.in_car = true
	tick(1)
	car().fuel = 0
	world.running = true
	tick(2)
	local calls = #vise.native_calls
	vise._unload("shutdown")
	t.eq(#vise.native_calls, calls)
end)

t.test("restore_all removes prompts and releases engines on the next tick", function()
	boot()
	world.in_car = true
	tick(1)
	car().fuel = 0
	world.running = true
	tick(2)
	get_out()
	vise.events.emit("vise.mods.restore_all", nil)
	tick(1)
	t.truthy(has_log("restore_all: prompts removed, engines released"))
	t.truthy(has_log("RELEASE v1 (restore_all)"))
end)

t.test("restore_all while driving an empty car: not stopped again until refuelled", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 0
	world.running = true
	tick(2)
	t.truthy(v.stopped)
	vise.events.emit("vise.mods.restore_all", nil)
	tick(1)
	local n = #engine_calls
	world.running = true
	tick(8, 0.1)
	t.eq(#engine_calls, n, "no engine-off call after restore_all")
	t.truthy(v.suspended)
	-- a refuel ends the suspension; a later empty tank stops it again
	vise.events.emit("vanta_inventory:item_consumed", { inventory = "player", item = "jerry_can" })
	tick(1)
	t.falsy(v.suspended)
	v.fuel = 0
	world.running = true
	tick(2)
	t.truthy(#engine_calls > n)
end)

t.test("a second press while a request is pending sends nothing", function()
	boot()
	world.in_car = true
	tick(1)
	car().fuel = 5
	get_out()
	inv.alive = false -- no answer: the first request stays pending
	local id = mod.prompts.jerry
	Prompt._press(id)
	tick(1)
	Prompt._press(id)
	tick(1)
	local pending_count = 0
	for _ in mod.pending do
		pending_count += 1
	end
	t.eq(pending_count, 1)
end)

t.test("an answer after the timeout gives the item back", function()
	boot()
	world.in_car = true
	tick(1)
	local v = car()
	v.fuel = 5
	get_out()
	inv.alive = false
	press_prompt("jerry")
	tick(16) -- times out
	t.truthy(has_notice("Vanta Inventory did not answer."))
	inv.alive = true
	inv.items.jerry_can -= 1 -- what the slow inventory took
	vise.events.emit("vanta_inventory:result", { op = "take", ok = true, item = "jerry_can", count = 1, request = "vanta-fuel:1" })
	tick(1)
	t.near(v.fuel, 5, 1e-9)
	t.truthy(has_log("late answer to take jerry_can: true"))
	t.eq(inv.requests[#inv.requests].op, "give")
	t.eq(inv.items.jerry_can, 2)
end)

t.test("game damage at 0 is reported as failing, not as stopped by the mod", function()
	boot()
	world.health = 0
	world.in_car, world.running = true, true
	tick(2)
	t.truthy(has_notice("Engine failing"))
	t.falsy(has_notice("Engine worn out"))
	t.eq(#engine_calls, 0)
end)

t.test("natives failing: the script keeps running and logs once", function()
	boot()
	world.natives_ok = false
	tick(10)
	t.truthy(has_log("player unavailable; paused"))
	world.natives_ok = true
	tick(1)
	t.truthy(has_log("player available again"))
end)

t.test("only the evidenced natives are ever called", function()
	boot()
	world.in_car = true
	tick(1)
	car().fuel = 0.01
	world.health = 0.4
	drive(10, 25)
	get_out()
	press_prompt("jerry")
	press_prompt("kit")
	tick(4)
	for _, name in vise.native_calls do
		t.truthy(ALLOWED[name], "unexpected native " .. name)
	end
end)

return t.finish()
