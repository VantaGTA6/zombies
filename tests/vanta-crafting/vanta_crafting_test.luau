-- mods/vanta-crafting/vanta-crafting.luau run whole: the vise mock, the prompt_helpers stand-in,
-- two scripted natives and a fake vanta-inventory whose take/give are all-or-nothing, like
-- vanta_core (a unit cap stands in for slots and weight).
local t = require("testkit")
local vise_mock = require("vise_mock")
local Prompt = require("prompt_helpers")

local PED = "\1" .. string.rep("\0", 15)
local KEY_BENCH = tostring(0x61) -- NUMPAD1
local KEY_RECIPE = tostring(0x62) -- NUMPAD2
local ALLOWED = { ["PLAYER::PLAYER_PED_ID"] = true, ["ENTITY::GET_ENTITY_COORDS"] = true }

local world: any
local notices: { string }
local inv: any
local mod: any

local function total(): number
	local n = 0
	for _, c in inv.items do
		n += c
	end
	return n
end

local function install_inventory(v: any)
	for _, op in { "take", "give" } do
		v.events.on("vanta_inventory:" .. op, function(req)
			table.insert(inv.log, op .. " " .. req.item .. " x" .. req.count)
			if inv.silent[op .. " " .. req.item] then
				-- never answered now; the test may answer later with inv.answer_late
				inv.held[req.request] = { op = op, req = req }
				return
			end
			local ok, code = true, nil
			local refuse = inv.refuse[op .. " " .. req.item]
			if refuse then
				ok, code = false, refuse
			elseif op == "take" then
				if (inv.items[req.item] or 0) < req.count then
					ok, code = false, "not_enough"
				else
					inv.items[req.item] -= req.count
				end
			elseif total() + req.count > inv.cap then
				ok, code = false, "no_space"
			else
				inv.items[req.item] = (inv.items[req.item] or 0) + req.count
			end
			v.events.emit("vanta_inventory:result", { op = op, ok = ok, code = code, item = req.item,
				count = req.count, request = req.request })
			v.events.emit("vanta_inventory:state", { inventory = "player", reason = op, items = table.clone(inv.items) })
		end)
	end
	v.events.on("vanta_inventory:query", function()
		v.events.emit("vanta_inventory:state", { inventory = "player", reason = "query", items = table.clone(inv.items) })
	end)
end

local function boot(box: any?, keep: boolean?, no_inventory: boolean?)
	if not keep then
		world = { x = 10, y = 20, z = 5, ok = true }
		notices = {}
		inv = { items = { scrap = 10, cloth = 4, duct_tape = 1 }, cap = 100, refuse = {}, silent = {}, held = {}, log = {} }
	end
	vise = vise_mock.new({ runtime = true, storage_box = box })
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
	mod = load_mod_script("vanta-crafting")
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

local function press_bench()
	vise._press(KEY_BENCH)
	tick(1)
end

local function press_recipe()
	vise._press(KEY_RECIPE)
	tick(1)
end

-- Places a bench where the player stands and selects recipe `n` (1 = bandage, 2 = kit,
-- 3 = makeshift kit).
local function bench_with(n: number)
	press_bench()
	tick(1)
	for _ = 2, n do
		press_recipe()
	end
	assert(mod.state().selected == n)
end

local function craft(seconds: number)
	Prompt._press(mod.prompts.t1)
	tick(1)
	tick(math.ceil(seconds / 0.25) + 1)
end

t.test("loads with no native call and logs ready", function()
	boot()
	t.eq(#vise.native_calls, 0)
	t.truthy(has_log("[vanta-crafting] ready v" .. mod.VERSION .. " (3 recipes, 0 workbenches"))
end)

t.test("NUMPAD1 places a workbench, shows its prompt and saves it", function()
	local box = { entries = {} }
	boot(box)
	tick(1)
	press_bench()
	t.truthy(has_log("BENCH t1 placed at 10.00 20.00 5.00"))
	t.eq(vise.storage.get("benches"), { { id = "t1", x = 10, y = 20, z = 5 } })
	tick(1)
	t.truthy(mod.prompts.t1 ~= nil)
	t.eq(Prompt._state.live[mod.prompts.t1].text, "CRAFT BANDAGES (2 CLOTH)")
	vise._unload("reload")
	boot(box, true)
	t.eq(#mod.benches(), 1)
end)

t.test("NUMPAD2 at the workbench cycles the recipes", function()
	boot()
	tick(1)
	bench_with(1)
	press_recipe()
	t.eq(mod.state().selected, 2)
	t.truthy(has_notice("Recipe 2/3: 1 Repair Kit = 3 Scrap Metal, 1 Duct Tape (8s) - you have everything"))
	tick(1)
	t.eq(Prompt._state.live[mod.prompts.t1].text, "CRAFT REPAIR KIT (3 SCRAP METAL, 1 DUCT TAPE)")
	press_recipe()
	press_recipe()
	t.eq(mod.state().selected, 1)
end)

t.test("crafting a repair kit takes the inputs and gives the output", function()
	boot()
	tick(1)
	bench_with(2)
	craft(8)
	t.eq(inv.log, { "take scrap x3", "take duct_tape x1", "give repair_kit x1" })
	t.eq(inv.items, { scrap = 7, cloth = 4, duct_tape = 0, repair_kit = 1 })
	t.truthy(has_log("CRAFTED repair_kit"))
	t.truthy(has_notice("Crafted 1 Repair Kit."))
end)

t.test("the craft waits for its time and is cancelled if the player walks away", function()
	boot()
	tick(1)
	bench_with(1)
	Prompt._press(mod.prompts.t1)
	tick(2)
	t.truthy(mod.state().crafting ~= nil)
	t.truthy(string.find(Prompt._state.live[mod.prompts.t1].text, "CRAFTING BANDAGES", 1, true))
	tick(4) -- 1 s of 3
	t.eq(#inv.log, 0)
	world.x = 30
	tick(1)
	t.eq(mod.state().crafting, nil)
	t.truthy(has_notice("Crafting cancelled"))
	tick(20)
	t.eq(#inv.log, 0)
	t.eq(inv.items.cloth, 4)
end)

t.test("missing inputs: refused before anything is asked", function()
	boot()
	inv.items.duct_tape = 0
	tick(1)
	bench_with(2)
	t.eq(Prompt._state.live[mod.prompts.t1].text, "CRAFT REPAIR KIT - NEED 1 DUCT TAPE")
	craft(8)
	t.eq(#inv.log, 0)
	t.truthy(has_notice("Missing: Duct Tape 0/1."))
end)

t.test("no room for the output: both inputs are given back", function()
	boot()
	inv.refuse["give repair_kit"] = "no_space"
	tick(1)
	bench_with(2)
	craft(8)
	t.eq(inv.log, { "take scrap x3", "take duct_tape x1", "give repair_kit x1", "give scrap x3", "give duct_tape x1" })
	t.eq(inv.items, { scrap = 10, cloth = 4, duct_tape = 1 })
	t.truthy(has_notice("no room in your inventory"))
	t.truthy(has_log("CRAFT FAILED repair_kit"))
end)

t.test("an input gone since the last state: the first input is given back", function()
	boot()
	tick(1)
	bench_with(2)
	inv.refuse["take duct_tape"] = "not_enough" -- e.g. used elsewhere in the meantime
	craft(8)
	t.eq(inv.log, { "take scrap x3", "take duct_tape x1", "give scrap x3" })
	t.eq(inv.items.scrap, 10)
	t.eq(inv.items.repair_kit, nil)
end)

t.test("an unanswered output is not refunded; a lost craft is reported", function()
	boot()
	tick(1)
	bench_with(1)
	inv.silent["give bandage"] = true
	craft(3)
	tick(16) -- past the timeout
	t.eq(inv.log, { "take cloth x2", "give bandage x2" })
	t.eq(inv.items.cloth, 2)
	t.truthy(has_log("CRAFT LOST bandage"))
	t.truthy(has_notice("some items were lost"))
end)

t.test("a take answered after its timeout is given back", function()
	boot()
	tick(1)
	bench_with(1)
	inv.silent["take cloth"] = true
	craft(3)
	tick(16)
	t.truthy(has_log("CRAFT FAILED bandage"))
	-- the slow inventory finally takes the cloth and says ok
	local id, held = next(inv.held)
	inv.items.cloth -= 2
	vise.events.emit("vanta_inventory:result", { op = "take", ok = true, item = "cloth", count = 2, request = id })
	tick(1)
	t.truthy(has_log("gave back cloth x2 taken after the timeout"))
	t.eq(inv.items.cloth, 4)
	t.truthy(held ~= nil)
end)

t.test("a refused late give-back is logged as lost, not as returned", function()
	boot()
	tick(1)
	bench_with(1)
	inv.silent["take cloth"] = true
	craft(3)
	tick(16)
	local id = next(inv.held)
	inv.items.cloth -= 2
	inv.refuse["give cloth"] = "no_space"
	vise.events.emit("vanta_inventory:result", { op = "take", ok = true, item = "cloth", count = 2, request = id })
	tick(1)
	t.truthy(has_log("LOST cloth x2 taken after the timeout: give back refused (no_space)"))
	t.falsy(has_log("gave back cloth"))
	t.truthy(has_notice("Could not return Cloth"))
end)

t.test("request ids carry a per-load token", function()
	boot()
	tick(1)
	bench_with(3)
	craft(15)
	local first = vise.logs
	local tokens = {}
	for _, line in first do
		local tok = string.match(line, "vanta%-crafting:(%x+):%d+")
		if tok then
			tokens[tok] = true
		end
	end
	t.truthy(next(tokens) ~= nil, "ids have a token")
end)

t.test("vanta-inventory not running: nothing happens, the player is told", function()
	boot(nil, false, true)
	tick(1)
	bench_with(3)
	craft(15)
	t.truthy(has_log("inventory not running"))
	t.truthy(has_log("CRAFT FAILED repair_kit_makeshift"))
end)

t.test("one craft at a time", function()
	boot()
	tick(1)
	bench_with(1)
	Prompt._press(mod.prompts.t1)
	tick(1)
	Prompt._press(mod.prompts.t1)
	tick(1)
	t.truthy(has_notice("Already crafting."))
	tick(14)
	t.eq(inv.log, { "take cloth x2", "give bandage x2" })
end)

t.test("NUMPAD1 at the workbench removes it; NUMPAD2 elsewhere asks for test inputs", function()
	boot()
	tick(1)
	bench_with(2)
	press_bench()
	t.eq(#mod.benches(), 0)
	t.truthy(has_log("BENCH t1 removed"))
	t.eq(mod.prompts.t1, nil)
	press_recipe()
	t.eq(inv.log, { "give scrap x3", "give duct_tape x1" })
end)

t.test("restore_all removes the prompts and cancels a craft timer", function()
	boot()
	tick(1)
	bench_with(1)
	Prompt._press(mod.prompts.t1)
	tick(1)
	vise.events.emit("vise.mods.restore_all", nil)
	tick(1)
	t.eq(mod.state().crafting, nil)
	t.truthy(has_log("restore_all: prompts removed"))
	t.truthy(has_log("cancelled: restore_all"))
end)

t.test("unload removes prompts; shutdown calls no native", function()
	boot()
	tick(1)
	bench_with(1)
	t.truthy(#Prompt._live() > 0)
	vise._unload("reload")
	t.eq(#Prompt._live(), 0)
	boot()
	tick(2)
	local n = #vise.native_calls
	vise._unload("shutdown")
	t.eq(#vise.native_calls, n)
end)

t.test("position unavailable: paused and logged once", function()
	boot()
	world.ok = false
	tick(8)
	t.truthy(has_log("player position unavailable; paused"))
	world.ok = true
	tick(1)
	t.truthy(has_log("player position available again"))
end)

t.test("only PLAYER_PED_ID and GET_ENTITY_COORDS are called directly", function()
	boot()
	tick(1)
	bench_with(2)
	craft(8)
	press_bench()
	for _, name in vise.native_calls do
		t.truthy(ALLOWED[name], "unexpected native " .. name)
	end
end)

return t.finish()
