-- mods/vanta-drops/vanta-drops.luau run whole: the vise mock, the prompt_helpers stand-in, two
-- scripted natives and a fake vanta-inventory with the container events proposed to S2
-- of vanta-inventory v0.3.0 (S2, 3ac4679): add_container / remove_container answered on
-- vanta_inventory:result, container_emptied out (also right after re-adding an empty crate).
local t = require("testkit")
local vise_mock = require("vise_mock")
local Prompt = require("prompt_helpers")

local PED = "\1" .. string.rep("\0", 15)
local OBJ = "\2" .. string.rep("\0", 15)
local KEY = tostring(0x63) -- NUMPAD3
local MODEL = "0x00000000000000AA" -- a test value, not a game model

local world: any
local notices: { string }
local inv: any
local mod: any

local function install_inventory(v: any)
	v.events.on("vanta_inventory:add_container", function(req)
		table.insert(inv.log, "add " .. req.id .. " " .. req.loot)
		if inv.silent then
			return
		end
		local ok, code = true, nil
		if type(req.id) ~= "string" or #req.id > 32 or not string.match(req.id, "^drop_[a-z0-9_]+$") then
			ok, code = false, "bad_request"
		elseif inv.busy then
			ok, code = false, "busy"
		elseif not inv.tables[req.loot] then
			ok, code = false, "unknown_loot"
		elseif inv.refuse then
			ok, code = false, inv.refuse
		elseif inv.containers[req.id] then
			ok, code = false, "duplicate_id"
		else
			inv.containers[req.id] = { x = req.x, y = req.y, z = req.z, loot = req.loot }
		end
		v.events.emit("vanta_inventory:result", { op = "add_container", ok = ok, code = code, id = req.id,
			request = req.request })
		if ok and inv.empty_crates[req.id] then
			v.events.emit("vanta_inventory:container_emptied", { id = req.id })
		end
	end)
	v.events.on("vanta_inventory:remove_container", function(req)
		table.insert(inv.log, "remove " .. req.id)
		local ok = inv.containers[req.id] ~= nil
		inv.containers[req.id] = nil
		v.events.emit("vanta_inventory:result", { op = "remove_container", ok = ok,
			code = if ok then nil else "not_found", request = req.request })
	end)
end

local function boot(box: any?, keep: boolean?, no_inventory: boolean?)
	if not keep then
		world = { x = 10, y = 20, z = 5, ok = true }
		notices = {}
		inv = { containers = {}, tables = { supply = true, roadside = true }, log = {}, empty_crates = {} }
	end
	-- A saved counter, so ids are drop_1, drop_2... (without one, numbering starts from a
	-- load-derived base: see the test of that)
	vise = vise_mock.new({ runtime = true, storage_box = box or { entries = { drops = { next_n = 1 } } } })
	vise.gameui = { notice = function(_, _, body)
		table.insert(notices, body)
		return #notices
	end }
	vise.natives["PLAYER::PLAYER_PED_ID"] = function(sig)
		assert(sig == "->h")
		if not world.ok then
			error("vise.native.call failed: unavailable")
		end
		return PED
	end
	vise.natives["ENTITY::GET_ENTITY_COORDS"] = function(sig, h, flag)
		assert(sig == "h,b->v3" and h == PED and flag == true)
		return world.x, world.y, world.z
	end
	Prompt._reset()
	if not no_inventory then
		install_inventory(vise)
	end
	mod = load_mod_script("vanta-drops")
	mod.set_rand(function()
		return 0 -- angle 0: the point lies on +x from the player
	end)
end

local function tick(n: number?, dt: number?)
	for _ = 1, n or 1 do
		vise._tick(dt or 0.5)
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
	return notices[#notices]
end

local function press()
	vise._press(KEY)
	tick(1)
end

-- TEST drop, then walk to it; returns the drop.
local function landed_drop(): any
	press()
	local d = mod.state().drop
	world.x, world.y = d.x - 1, d.y
	tick(1)
	return mod.state().drop
end

t.test("loads with no native call and logs ready", function()
	boot()
	t.eq(#vise.native_calls, 0)
	t.truthy(has_log("ready v0.1.0"))
	t.eq(mod.state().drop, nil)
end)

t.test("TEST key announces a drop at the test distance", function()
	boot()
	press()
	local d = mod.state().drop
	t.eq(d.id, "drop_1")
	t.eq(d.phase, "falling")
	t.near(d.x, 35, 1e-6)
	t.near(d.y, 20, 1e-6)
	t.eq(last_notice(), "Supply drop 25 m east; 15 min left.")
	t.truthy(has_log("DROP drop_1 announced (TEST key)"))
	t.eq(vise._storage_box.entries.drops ~= nil, true)
end)

t.test("the key shows the status of an active drop", function()
	boot()
	press()
	world.x = 20
	press()
	t.eq(last_notice(), "Supply drop 15 m east; 15 min left.")
	t.eq(mod.state().drop.id, "drop_1")
end)

t.test("reaching the point lands the drop as a supply container", function()
	boot()
	press()
	world.x, world.z = 28, 7 -- 7 m short of the point: still falling
	tick(1)
	t.eq(mod.state().drop.phase, "falling")
	world.x = 31 -- 4 m
	tick(1)
	local s = mod.state()
	t.eq(s.drop.phase, "landed")
	t.eq(s.drop.z, 7)
	t.eq(s.container, "present")
	t.eq(inv.log, { "add drop_1 supply" })
	t.eq(inv.containers.drop_1.z, 7)
	t.eq(last_notice(), "You found the supply drop. Search it.")
	t.eq(s.marker, nil)
end)

t.test("an emptied container ends the drop and removes it", function()
	boot()
	landed_drop()
	vise.events.emit("vanta_inventory:container_emptied", { id = "drop_1" })
	tick(1)
	local s = mod.state()
	t.eq(s.drop, nil)
	t.eq(s.timer, mod.CONFIG.interval)
	t.eq(inv.log[#inv.log], "remove drop_1")
	t.eq(inv.containers.drop_1, nil)
	t.eq(last_notice(), "Supply drop emptied.")
	t.truthy(has_log("container drop_1 removed from vanta-inventory"))
	-- the next drop gets a new id
	press()
	t.eq(mod.state().drop.id, "drop_2")
end)

t.test("another container's emptied event is ignored", function()
	boot()
	landed_drop()
	vise.events.emit("vanta_inventory:container_emptied", { id = "p1" })
	tick(1)
	t.eq(mod.state().drop.id, "drop_1")
end)

t.test("a falling drop expires without asking the inventory", function()
	boot()
	press()
	tick(math.ceil(mod.CONFIG.lifetime / 0.5) + 1)
	t.eq(mod.state().drop, nil)
	t.eq(#inv.log, 0)
	t.eq(last_notice(), "The supply drop is gone.")
end)

t.test("reminders repeat while the drop has not landed", function()
	boot()
	press()
	local before = #notices
	tick(math.ceil(mod.CONFIG.remind_interval / 0.5) + 1)
	t.eq(#notices, before + 1)
	t.truthy(string.find(last_notice() :: string, "Supply drop 25 m east", 1, true) ~= nil)
end)

t.test("time running out at a landed drop extends it; away it ends", function()
	boot()
	local d = landed_drop()
	d.left = 0.5
	tick(1)
	t.eq(mod.state().drop.left, mod.CONFIG.near_extend)
	t.truthy(has_log("extended (1/5)"))
	world.x = 1000
	mod.state().drop.left = 0.5
	tick(1)
	t.eq(mod.state().drop, nil)
	t.eq(inv.log[#inv.log], "remove drop_1")
end)

t.test("an unknown supply table falls back to roadside", function()
	boot()
	inv.tables.supply = nil
	landed_drop()
	t.eq(inv.log, { "add drop_1 supply", "add drop_1 roadside" })
	t.eq(mod.state().container, "present")
	t.eq(mod.state().loot, "roadside")
end)

t.test("a refused container leaves a marker prompt", function()
	boot()
	inv.refuse = "too_many"
	local d = landed_drop()
	t.eq(mod.state().container, "refused")
	world.x, world.y, world.z = d.x, d.y, d.z
	tick(1)
	local m = mod.state().marker
	t.truthy(m ~= nil)
	t.eq(Prompt._state.live[m].text, "SUPPLY DROP - NO LOOT (VANTA INVENTORY)")
	Prompt._press(m)
	tick(1)
	t.truthy(string.find(last_notice() :: string, "no loot", 1, true) ~= nil)
end)

t.test("with no inventory the drop is a marker, and turns into a container when it appears", function()
	boot(nil, false, true)
	local d = landed_drop()
	t.eq(mod.state().container, "absent")
	t.truthy(has_log("not running; marker prompt only"))
	world.x, world.y, world.z = d.x, d.y, d.z
	tick(1)
	local m = mod.state().marker
	t.truthy(m ~= nil)
	install_inventory(vise)
	tick(math.ceil(mod.CONFIG.reassert_interval / 0.5) + 1)
	t.eq(mod.state().container, "present")
	t.eq(mod.state().marker, nil)
	t.falsy(Prompt.exists(m))
end)

t.test("a listener that never answers counts as absent after the timeout", function()
	boot()
	inv.silent = true
	landed_drop()
	t.eq(mod.state().container, "pending")
	tick(math.ceil(mod.CONFIG.result_timeout / 0.5) + 1)
	t.eq(mod.state().container, "absent")
	t.truthy(has_log("no answer to add_container"))
end)

t.test("the container is asked again; duplicate_id keeps it present", function()
	boot()
	landed_drop()
	tick(math.ceil(mod.CONFIG.reassert_interval / 0.5) + 1)
	t.eq(inv.log, { "add drop_1 supply", "add drop_1 supply" })
	t.eq(mod.state().container, "present")
	-- vanta-inventory reloaded and lost it: the next ask makes it again
	inv.containers = {}
	tick(math.ceil(mod.CONFIG.reassert_interval / 0.5) + 1)
	t.truthy(inv.containers.drop_1 ~= nil)
end)

t.test("timed drops start after the first delay, within the distances", function()
	boot()
	mod.set_rand(function()
		return 0.5
	end)
	tick(math.ceil(mod.CONFIG.first_delay / 0.5) - 1)
	t.eq(mod.state().drop, nil)
	tick(2)
	local d = mod.state().drop
	t.truthy(d ~= nil)
	local dist = mod.Model.horizontal(10, 20, d.x, d.y)
	t.truthy(dist >= mod.CONFIG.min_distance and dist <= mod.CONFIG.max_distance, "distance " .. dist)
	t.truthy(has_log("announced (timer)"))
end)

t.test("auto off: no timed drop", function()
	boot()
	mod.CONFIG.auto = false
	tick(math.ceil(mod.CONFIG.first_delay / 0.5) + 2)
	t.eq(mod.state().drop, nil)
	mod.CONFIG.auto = true
end)

t.test("nothing advances while the player position is unknown", function()
	boot()
	press()
	world.ok = false
	local left = mod.state().drop.left
	tick(10)
	t.eq(mod.state().drop.left, left)
	t.truthy(has_log("player position unavailable"))
end)

t.test("a reload resumes the landed drop with the same id", function()
	local box = { entries = { drops = { next_n = 1 } } }
	boot(box)
	landed_drop()
	vise._unload("reload")
	t.truthy(has_log("unloaded (reload)"))
	boot(box, true)
	t.truthy(has_log("resumed drop_1 (landed"))
	tick(1)
	t.eq(mod.state().container, "present") -- duplicate_id: vanta-inventory still had it
	t.eq(inv.log[#inv.log], "add drop_1 supply")
	press() -- status, not a new drop
	t.eq(mod.state().drop.id, "drop_1")
	vise.events.emit("vanta_inventory:container_emptied", { id = "drop_1" })
	tick(1)
	press()
	t.eq(mod.state().drop.id, "drop_2")
end)

t.test("removing the script ends the drop and its container", function()
	local box = { entries = { drops = { next_n = 1 } } }
	boot(box)
	landed_drop()
	vise._unload("removed")
	t.eq(inv.containers.drop_1, nil)
	boot(box, true)
	t.eq(mod.state().drop, nil)
end)

t.test("shutdown keeps the drop for the next launch without natives", function()
	local box = { entries = { drops = { next_n = 1 } } }
	boot(box)
	press()
	local calls = #vise.native_calls
	vise._unload("shutdown")
	t.eq(#vise.native_calls, calls)
	boot(box, true)
	t.eq(mod.state().drop.id, "drop_1")
	t.eq(mod.state().drop.phase, "falling")
end)

t.test("restore_all removes the marker prompt", function()
	boot(nil, false, true)
	local d = landed_drop()
	world.x, world.y, world.z = d.x, d.y, d.z
	tick(1)
	local m = mod.state().marker
	t.truthy(m ~= nil)
	vise.events.emit("vise.mods.restore_all", nil)
	tick(1)
	t.falsy(Prompt.exists(m))
	t.truthy(has_log("restore_all"))
end)

t.test("the prop is off by default: only the two position natives are called", function()
	boot()
	landed_drop()
	tick(20)
	for _, name in vise.native_calls do
		t.truthy(name == "PLAYER::PLAYER_PED_ID" or name == "ENTITY::GET_ENTITY_COORDS", name)
	end
end)

-- The prop path with scripted natives (the real ones are static only: see the README).
local function script_prop(ret: any)
	local calls = {}
	vise.natives["STREAMING::REQUEST_MODEL"] = function(sig, m)
		assert(sig == "u64->" and m == MODEL)
		table.insert(calls, "request")
	end
	vise.natives["STREAMING::HAS_MODEL_LOADED"] = function(sig)
		assert(sig == "u64->b")
		return true
	end
	vise.natives["OBJECT::CREATE_OBJECT"] = function(sig, m, x, y, z)
		assert(sig == "u64,v3,b,b,i32,b,i32,u64,i32->u64" and m == MODEL)
		table.insert(calls, string.format("create %.0f %.0f %.0f", x, y, z))
		return ret
	end
	vise.natives["ENTITY::SET_ENTITY_AS_MISSION_ENTITY"] = function(sig, h)
		assert(sig == "h,b,b->" and h == OBJ)
	end
	vise.natives["OBJECT::DELETE_OBJECT"] = function(sig, ref)
		assert(sig == "buf->" and buffer.readstring(ref, 0, 16) == OBJ)
		table.insert(calls, "delete")
	end
	vise.natives["STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED"] = function(sig)
		assert(sig == "u64->")
		table.insert(calls, "release")
	end
	return calls
end

t.test("prop on: one object made at the landing and deleted at the end", function()
	boot()
	mod.CONFIG.prop, mod.CONFIG.prop_model = true, MODEL
	local calls = script_prop(OBJ)
	landed_drop()
	tick(2)
	t.eq(calls, { "request", "create 35 20 5" })
	t.eq(mod.state().prop.handle, OBJ)
	tick(4)
	t.eq(#calls, 2) -- never a second object
	vise.events.emit("vanta_inventory:container_emptied", { id = "drop_1" })
	tick(1)
	t.eq(calls, { "request", "create 35 20 5", "delete", "release" })
	t.eq(mod.state().prop, nil)
	mod.CONFIG.prop, mod.CONFIG.prop_model = false, nil
end)

t.test("prop on: a create that gives no handle turns the prop off", function()
	boot()
	mod.CONFIG.prop, mod.CONFIG.prop_model = true, MODEL
	local calls = script_prop("0x000001234ABCD000")
	landed_drop()
	tick(4)
	t.eq(calls, { "request", "create 35 20 5" })
	t.truthy(has_log("prop off: LEAK? CREATE_OBJECT gave no handle"))
	mod.CONFIG.prop, mod.CONFIG.prop_model = false, nil
end)

t.test("prop on: a delete that raises turns the prop off, so no second object", function()
	boot()
	mod.CONFIG.prop, mod.CONFIG.prop_model = true, MODEL
	local calls = script_prop(OBJ)
	vise.natives["OBJECT::DELETE_OBJECT"] = function()
		error("vise.native.call failed: fault")
	end
	landed_drop()
	tick(2)
	vise.events.emit("vanta_inventory:container_emptied", { id = "drop_1" })
	tick(1)
	t.truthy(has_log("prop off: the delete raised"))
	landed_drop() -- drop_2
	tick(4)
	t.eq(calls, { "request", "create 35 20 5", "release" })
	mod.CONFIG.prop, mod.CONFIG.prop_model = false, nil
end)

t.test("prop on without a model: logged once, no native", function()
	boot()
	mod.CONFIG.prop = true
	landed_drop()
	tick(4)
	t.truthy(has_log("CONFIG.prop_model is not set"))
	for _, name in vise.native_calls do
		t.truthy(name == "PLAYER::PLAYER_PED_ID" or name == "ENTITY::GET_ENTITY_COORDS", name)
	end
	mod.CONFIG.prop = false
end)

t.test("extensions stop at the cap", function()
	boot()
	landed_drop()
	for _ = 1, mod.CONFIG.max_extensions do
		mod.state().drop.left = 0.5
		tick(1)
		t.truthy(mod.state().drop ~= nil)
	end
	mod.state().drop.left = 0.5
	tick(1)
	t.eq(mod.state().drop, nil)
	t.truthy(has_log("DROP drop_1 ended: expired"))
end)

t.test("a drop with no loot is not extended", function()
	boot(nil, false, true)
	local d = landed_drop()
	world.x, world.y, world.z = d.x, d.y, d.z
	d.left = 0.5
	tick(1)
	t.eq(mod.state().drop, nil)
end)

t.test("busy: marker until vanta-inventory takes the id", function()
	boot()
	inv.busy = true
	landed_drop()
	t.eq(mod.state().container, "absent")
	t.truthy(has_log("busy with this id"))
	inv.busy = false
	tick(math.ceil(mod.CONFIG.reassert_interval / 0.5) + 1)
	t.eq(mod.state().container, "present")
end)

t.test("a re-ask refused while the container exists keeps it", function()
	boot()
	landed_drop()
	inv.busy = true
	tick(math.ceil(mod.CONFIG.reassert_interval / 0.5) + 1)
	t.eq(mod.state().container, "present")
	t.truthy(has_log("re-ask answered busy; container kept"))
	t.eq(mod.state().marker, nil)
end)

t.test("re-adding a drop whose crate is already empty ends it", function()
	local box = { entries = { drops = { next_n = 1 } } }
	boot(box)
	landed_drop()
	vise._unload("reload")
	inv.containers = {} -- vanta-inventory reloaded too
	inv.empty_crates.drop_1 = true
	boot(box, true)
	tick(2)
	t.eq(mod.state().drop, nil)
	t.truthy(has_log("DROP drop_1 ended: looted"))
end)

t.test("restore_all keeps the marker and prop away until the next drop", function()
	boot(nil, false, true)
	local d = landed_drop()
	world.x, world.y, world.z = d.x, d.y, d.z
	tick(1)
	t.truthy(mod.state().marker ~= nil)
	vise.events.emit("vise.mods.restore_all", nil)
	tick(4)
	t.eq(mod.state().marker, nil)
	t.truthy(has_log("until the next drop"))
end)

t.test("without a saved counter, ids start from a load-derived base", function()
	boot({ entries = {} })
	press()
	local id = mod.state().drop.id
	t.truthy(string.match(id, "^drop_%d+$") ~= nil, id)
	t.truthy(#id <= 32)
	local box = { entries = {} }
	boot(box)
	press()
	local first = mod.state().drop.id
	vise._unload("reload")
	boot(box, true)
	t.eq(mod.state().drop.id, first) -- resumed with the same id; the saved counter is used from now on
	t.eq(mod.state().next_n, tonumber(string.match(first, "%d+")) + 1)
end)

return t.finish()
