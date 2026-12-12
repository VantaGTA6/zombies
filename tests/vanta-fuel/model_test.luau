-- The pure fuel/wear model of mods/vanta-fuel (Model, returned by the script for tests). No
-- natives are scripted here: loading the script must not call any.
local t = require("testkit")
local vise_mock = require("vise_mock")

vise = vise_mock.new({ runtime = true })
local mod = load_mod_script("vanta-fuel")
local M = mod.Model
local CFG = table.clone(mod.CONFIG)

t.test("loading calls no native", function()
	t.eq(#vise.native_calls, 0)
end)

t.test("hash01 is stable and in [0, 1)", function()
	local a = M.hash01("\1\2\3")
	t.eq(M.hash01("\1\2\3"), a)
	for _, k in { "", "a", string.rep("\255", 16), "\0\0\0\0" } do
		local h = M.hash01(k)
		t.truthy(h >= 0 and h < 1, "range for " .. #k)
	end
	t.truthy(M.hash01("car-a") ~= M.hash01("car-b"), "different keys differ")
end)

t.test("a new car starts between start_min and start_max of a tank", function()
	for i = 1, 50 do
		local v = M.new_vehicle(CFG, "veh" .. i)
		t.truthy(v.fuel >= CFG.capacity * CFG.start_min - 1e-9 and v.fuel <= CFG.capacity * CFG.start_max + 1e-9)
		t.eq(v.wear, 0)
		t.eq(M.can_run(v), true)
	end
end)

t.test("burn rate grows with speed and wear", function()
	local v = M.new_vehicle(CFG, "x")
	t.near(M.burn_rate(CFG, v, 0), CFG.idle_lps)
	t.near(M.burn_rate(CFG, v, 20), CFG.idle_lps + 20 * CFG.speed_lps)
	v.wear = 1
	t.near(M.burn_rate(CFG, v, 0), CFG.idle_lps * (1 + CFG.wear_fuel_penalty))
	-- speed above max_speed is clamped
	v.wear = 0
	t.near(M.burn_rate(CFG, v, 10000), CFG.idle_lps + CFG.max_speed * CFG.speed_lps)
end)

t.test("step drains only with the engine running", function()
	local v = M.new_vehicle(CFG, "x")
	v.fuel = 30
	t.eq({ M.step(CFG, v, 10, 20, false) }, { 0, 0 })
	t.eq(v.fuel, 30)
	local burned, wear = M.step(CFG, v, 60, 20, true)
	t.near(burned, (CFG.idle_lps + 20 * CFG.speed_lps) * 60, 1e-9)
	t.near(v.fuel, 30 - burned, 1e-9)
	t.near(wear, CFG.wear_per_km * 1.2, 1e-9) -- 20 m/s for 60 s = 1.2 km
	t.near(v.km, 1.2, 1e-9)
end)

t.test("fast driving wears double; bad speeds count as still", function()
	local v = M.new_vehicle(CFG, "x")
	local _, slow = M.step(CFG, v, 10, 30, true)
	local _, fast = M.step(CFG, v, 10, 40, true)
	t.near(slow, CFG.wear_per_km * 0.3, 1e-9)
	t.near(fast, CFG.wear_per_km * 0.4 * CFG.fast_wear_factor, 1e-9)
	local w = M.new_vehicle(CFG, "y")
	local burned, wear = M.step(CFG, w, 1, 0 / 0, true)
	t.near(burned, CFG.idle_lps, 1e-12)
	t.eq(wear, 0)
	local _, wear2 = M.step(CFG, w, 1, -5, true)
	t.eq(wear2, 0)
end)

t.test("the tank never goes below zero and an empty car cannot run", function()
	local v = M.new_vehicle(CFG, "x")
	v.fuel = 0.01
	local burned = M.step(CFG, v, 100, 30, true)
	t.near(burned, 0.01, 1e-12)
	t.eq(v.fuel, 0)
	t.eq(M.can_run(v), false)
	t.eq(M.stop_reason(v), "empty")
end)

t.test("wear caps at 1 and a worn-out engine cannot run", function()
	local v = M.new_vehicle(CFG, "x")
	v.wear = 0.999
	M.step(CFG, v, 100, 30, true)
	t.eq(v.wear, 1)
	t.eq(M.can_run(v), false)
	t.eq(M.stop_reason(v), "worn")
	M.repair(v)
	t.eq(v.wear, 0)
	t.eq(M.can_run(v), true)
end)

t.test("add_fuel fills up to the capacity and refuses bad amounts", function()
	local v = M.new_vehicle(CFG, "x")
	v.fuel = 45
	t.eq(M.add_fuel(v, 10), 5)
	t.eq(v.fuel, CFG.capacity)
	t.eq(M.add_fuel(v, 10), 0)
	v.fuel = 0
	t.eq(M.add_fuel(v, -3), 0)
	t.eq(M.add_fuel(v, 0 / 0), 0)
	t.eq(M.add_fuel(v, "5" :: any), 0)
	t.eq(v.fuel, 0)
end)

t.test("condition is the worse of wear and the engine-health read", function()
	local v = M.new_vehicle(CFG, "x")
	t.eq(M.condition(v), 1)
	v.wear = 0.2
	t.near(M.condition(v), 0.8)
	v.health = 0.5
	t.near(M.condition(v), 0.5)
	v.health = 1.7 -- out of range reads are clamped
	t.near(M.condition(v), 0.8)
end)

t.test("warning levels", function()
	t.eq({ M.fuel_level(100), M.fuel_level(26), M.fuel_level(25), M.fuel_level(10), M.fuel_level(0.5), M.fuel_level(0) },
		{ 0, 0, 1, 2, 2, 3 })
	t.eq({ M.condition_level(1), M.condition_level(0.51), M.condition_level(0.5), M.condition_level(0.25), M.condition_level(0) },
		{ 0, 0, 1, 2, 3 })
end)

t.test("stored fuel points: bad entries are dropped, the cap holds", function()
	local list = M.parse_stations({
		{ id = "t1", x = 1, y = 2, z = 3 },
		{ id = "t1", x = 9, y = 9, z = 9 }, -- duplicate id
		{ id = "bad", x = 1, y = 2, z = 3 },
		{ id = "t2", x = 0 / 0, y = 2, z = 3 },
		{ id = "t3", x = 1, y = "2", z = 3 },
		"junk",
		{ id = "t4", x = -5.5, y = 2, z = 3 },
	}, 16)
	t.eq(list, { { id = "t1", x = 1, y = 2, z = 3 }, { id = "t4", x = -5.5, y = 2, z = 3 } })
	t.eq(M.parse_stations("nope", 16), {})
	t.eq(#M.parse_stations({ { id = "t1", x = 1, y = 1, z = 1 }, { id = "t2", x = 1, y = 1, z = 1 } }, 1), 1)
	t.eq(M.next_station_id(list), "t5")
	t.eq(M.next_station_id({}), "t1")
end)

t.test("a full 50 L tank lasts about 25 minutes at 20 m/s", function()
	local v = M.new_vehicle(CFG, "x")
	v.fuel = CFG.capacity
	local seconds = 0
	while M.can_run(v) and seconds < 3600 do
		M.step(CFG, v, 0.25, 20, true)
		seconds += 0.25
	end
	t.truthy(seconds > 20 * 60 and seconds < 30 * 60, "lasted " .. seconds .. " s")
end)

return t.finish()
