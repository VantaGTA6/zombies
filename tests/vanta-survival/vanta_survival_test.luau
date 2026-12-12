-- mods/vanta-survival/vanta-survival.luau: the stat model on its own, then the whole script on
-- the vise mock, with a peer script on the same event bus standing in for vanta-inventory (it
-- sends vanta_inventory:item_consumed exactly as the owner does, see vanta_inventory_test).
local t = require("testkit")
local vise_mock = require("vise_mock")

local function boot(box: any?, bus: any?, edits: { any }?)
	vise = vise_mock.new({ runtime = true, storage_box = box, event_bus = bus })
	local mod = load_mod_script("vanta-survival", edits)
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

-- Runs the tick for `seconds` of play in steps of `dt`.
local function play(seconds: number, dt: number?)
	local step = dt or 0.5
	local left = seconds
	while left > 1e-9 do
		local d = math.min(step, left)
		vise._tick(d)
		left -= d
	end
end

local function peer(bus: any, names: { string }?)
	local other = vise_mock.new({ runtime = true, event_bus = bus })
	local heard = {}
	for _, name in names or {} do
		other.events.on(name, function(payload)
			table.insert(heard, { name = name, payload = payload })
		end)
	end
	return other, heard
end

local function use(other: any, item: string, inventory: string?)
	other.events.emit("vanta_inventory:item_consumed", { inventory = inventory or "player", item = item })
end

-- Model -------------------------------------------------------------------------------------

t.test("model: time raises both stats at their rates and reports level changes once", function()
	local mod = boot()
	local m = mod.Model.new(mod.LEVELS)
	local rates = { hunger = 10, thirst = 20 } -- per minute
	t.eq(m:advance(60, rates), {})
	t.eq({ m.hunger, m.thirst }, { 10, 20 })
	local changes = m:advance(90, rates) -- hunger 25, thirst 50
	t.eq(changes, { { stat = "thirst", from = 0, to = 1 } })
	t.eq(m:advance(0, rates), {}, "no time, no change")
	t.eq(m:advance(-5, rates), {}, "negative time ignored")
	t.eq(m:advance(0 / 0, rates), {}, "NaN ignored")
	m:advance(10000, rates)
	t.eq({ m.hunger, m.thirst }, { 100, 100 }, "capped at 100")
	t.eq({ m:level("hunger"), m:level("thirst") }, { 3, 3 })
end)

t.test("model: effects lower stats, never below 0, and report the levels crossed", function()
	local mod = boot()
	local m = mod.Model.new(mod.LEVELS)
	m.hunger, m.thirst = 80, 96
	local changes = m:apply({ thirst = -40 })
	t.eq(m.thirst, 56)
	t.eq(changes, { { stat = "thirst", from = 3, to = 1 } })
	m:apply({ hunger = -500 })
	t.eq(m.hunger, 0)
	m:apply({ hunger = 0 / 0 })
	t.eq(m.hunger, 0, "NaN effect ignored")
end)

t.test("model: records round-trip, and bad records are refused with a code", function()
	local mod = boot()
	local m = mod.Model.new(mod.LEVELS)
	m.hunger, m.thirst = 12.345, 99.999
	local text = m:encode()
	t.eq(text, "vs1|h=12.35,t=100.00")
	local n = mod.Model.new(mod.LEVELS)
	t.eq({ n:decode(text) }, { true })
	t.eq({ n.hunger, n.thirst }, { 12.35, 100 })
	t.eq({ n:decode("vs1|h=500,t=-3") }, { true }, "out-of-range values are clamped")
	t.eq({ n.hunger, n.thirst }, { 100, 0 })
	t.eq({ n:decode("vs2|h=1,t=1") }, { false, "unsupported_version" })
	t.eq({ n:decode("vs1|h=x,t=1") }, { false, "corrupt" })
	t.eq({ n:decode("garbage") }, { false, "corrupt" })
	t.eq({ n:decode(42) }, { false, "corrupt" })
	t.eq({ n:decode("vs1|h=1,t=1,extra=2") }, { false, "corrupt" })
end)

-- Script ------------------------------------------------------------------------------------

t.test("loads fed and hydrated, logs ready, calls no native", function()
	local mod = boot()
	t.truthy(has_log("[vanta-survival] ready v" .. mod.VERSION .. " (hunger 0% fine, thirst 0% fine)"))
	play(5)
	t.eq(#vise.native_calls, 0)
end)

t.test("stats rise with play time; levels log, notify and announce once each", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local _, heard = peer(bus, { "vanta_survival:state" })
	play(21 * 60) -- 21 minutes: thirst 52.5 (thirsty), hunger 35 (off the 50 boundary)
	t.eq(mod.Model.level(mod.stats, "thirst"), 1)
	t.eq(mod.Model.level(mod.stats, "hunger"), 0)
	t.eq(count_log("thirst fine -> thirsty"), 1)
	t.eq(count_log("notice: You are getting thirsty."), 1)
	t.eq(#heard, 1)
	t.eq(heard[1].payload.thirst_level, "thirsty")
	t.eq(heard[1].payload.reason, "time")
	play(40 * 60)
	t.truthy(has_log("thirst parched -> dehydrated"))
	t.truthy(has_log("hunger hungry -> starving") or has_log("hunger peckish -> hungry"))
	t.eq(mod.stats.thirst, 100)
end)

t.test("a long gap between ticks counts as max_step, not as the whole gap", function()
	local mod = boot()
	vise._tick(3600) -- an hour-long hitch (loading screen, alt-tab)
	t.truthy(mod.stats.thirst < 1, "only one second counted")
	vise._tick(0 / 0)
	vise._tick(-1)
	t.truthy(mod.stats.thirst < 1)
end)

t.test("using water or food through the inventory lowers the stats and notifies", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, { "vanta_survival:state" })
	mod.stats.hunger, mod.stats.thirst = 80, 96
	use(other, "water_bottle")
	t.eq(mod.stats.thirst, 56)
	t.truthy(has_log("used water_bottle: thirst 56%"))
	t.truthy(has_log("thirst dehydrated -> thirsty (56%, use)"))
	use(other, "canned_food")
	t.eq({ mod.stats.hunger, mod.stats.thirst }, { 45, 61 })
	play(0.5) -- notices are written from the tick
	t.truthy(has_log("notice: Thirst 56%."))
	t.truthy(has_log("notice: Hunger 45%, Thirst 61%."))
	t.eq(heard[#heard].payload.hunger_level, "fine")
	t.eq(vise.storage.get("vs:stats"), "vs1|h=45.00,t=61.00", "saved at once")
end)

t.test("other inventories, unknown items and malformed payloads are ignored", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other = peer(bus)
	mod.stats.thirst = 60
	use(other, "water_bottle", "crate:p1")
	use(other, "scrap")
	other.events.emit("vanta_inventory:item_consumed", "nonsense")
	other.events.emit("vanta_inventory:item_consumed", { inventory = "player" })
	t.eq(mod.stats.thirst, 60)
	t.falsy(has_log("used "))
end)

t.test("a bandage only logs that its health effect is not applied", function()
	local bus = vise_mock.new_event_bus()
	local _ = boot(nil, bus)
	local other = peer(bus)
	use(other, "bandage")
	play(1)
	t.truthy(has_log("used bandage: health not applied (no health native yet)"))
	t.eq(#vise.native_calls, 0)
	t.eq(vise.storage.get("vs:stats"), nil, "no save for a use that changed nothing")
end)

t.test("an error in an event handler stays in our log, once", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other = peer(bus)
	local real = mod.Model.apply
	mod.Model.apply = function()
		error("bad apply")
	end
	use(other, "water_bottle")
	use(other, "water_bottle")
	mod.Model.apply = real
	t.eq(count_log("error in item_consumed:"), 1)
	use(other, "water_bottle")
	t.truthy(has_log("used water_bottle: thirst 0%"), "works again")
end)

t.test("vise.mods.restore_all is acknowledged and changes nothing", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other = peer(bus)
	mod.stats.thirst = 40
	other.events.emit("vise.mods.restore_all")
	t.truthy(has_log("restore_all: nothing to restore (no game state changed)"))
	t.eq(mod.stats.thirst, 40)
end)

t.test("stats survive a reload", function()
	local mod = boot()
	play(10 * 60)
	local h, th = mod.stats.hunger, mod.stats.thirst
	local box = vise._storage_box
	vise._unload("reload")
	t.truthy(has_log("unloaded (reload)"))
	local again = boot(box)
	t.eq({ again.stats.hunger, again.stats.thirst }, { tonumber(string.format("%.2f", h)), tonumber(string.format("%.2f", th)) })
end)

t.test("saved every save_interval while playing", function()
	local _ = boot()
	play(29)
	t.eq(vise.storage.get("vs:stats"), nil)
	play(2)
	t.truthy(vise.storage.get("vs:stats") ~= nil)
end)

t.test("corrupt or newer saved stats are logged and the script starts fresh", function()
	local _, v = boot()
	local box = v._storage_box
	v.storage.set("vs:stats", "vs9|h=1,t=1")
	local mod = boot(box)
	t.truthy(has_log("stats not loaded (unsupported_version); starting fed and hydrated"))
	t.eq(mod.stats.hunger, 0)
	vise.storage.set("vs:stats", "rubbish")
	local again = boot(vise._storage_box)
	t.truthy(has_log("stats not loaded (corrupt)"))
	t.eq(again.stats.thirst, 0)
end)

t.test("a refused save is logged once and retried at the next interval", function()
	local _ = boot()
	vise.storage_frozen = true
	play(95)
	t.eq(count_log("save failed (interval): storage_rejected"), 1)
	vise.storage_frozen = false
	play(31)
	t.truthy(has_log("save works again (interval)"))
	t.truthy(vise.storage.get("vs:stats") ~= nil)
end)

t.test("other mods can ask for the stats", function()
	local bus = vise_mock.new_event_bus()
	local mod = boot(nil, bus)
	local other, heard = peer(bus, { "vanta_survival:state" })
	mod.stats.hunger = 77.77
	other.events.emit("vanta_survival:query")
	t.eq(heard[1].payload, { reason = "query", hunger = 77.8, thirst = 0, hunger_level = "hungry", thirst_level = "fine" })
end)

t.test("an error in a tick is contained and logged once", function()
	local mod = boot()
	local real = mod.Model.advance
	mod.Model.advance = function()
		error("boom")
	end
	play(3)
	mod.Model.advance = real
	t.eq(count_log("error in tick:"), 1)
	play(60)
	t.truthy(mod.stats.thirst > 0, "keeps working")
end)

return t.finish()
