-- The pure drop model of mods/vanta-drops/vanta-drops.luau (no natives).
local t = require("testkit")
local vise_mock = require("vise_mock")

vise = vise_mock.new({ runtime = true })
local mod = load_mod_script("vanta-drops")
local M = mod.Model

t.test("pick_point stays between the two distances", function()
	local seq = { 0, 0, 0.5, 1 - 1e-9, 0.25, 0.5, 0.999, 0.001 }
	local i = 0
	local function rand(): number
		i = i % #seq + 1
		return seq[i]
	end
	for _ = 1, 8 do
		local x, y = M.pick_point(100, -50, rand, 80, 200)
		local d = M.horizontal(100, -50, x, y)
		t.truthy(d >= 80 - 1e-6 and d <= 200 + 1e-6, "distance " .. d)
	end
	local x, y = M.pick_point(0, 0, function()
		return 0.5
	end, 25, 25)
	t.near(M.horizontal(0, 0, x, y), 25, 1e-6)
end)

t.test("direction gives compass words with +y north", function()
	t.eq(M.direction(0, 10, true), "north")
	t.eq(M.direction(10, 10, true), "north-east")
	t.eq(M.direction(10, 0, true), "east")
	t.eq(M.direction(10, -10, true), "south-east")
	t.eq(M.direction(0, -10, true), "south")
	t.eq(M.direction(-10, -10, true), "south-west")
	t.eq(M.direction(-10, 0, true), "west")
	t.eq(M.direction(-10, 10, true), "north-west")
	t.eq(M.direction(-1, 100, true), "north")
end)

t.test("direction gives offsets when the compass is not trusted", function()
	t.eq(M.direction(80.4, -39.6, false), "x +80 m, y -40 m")
end)

t.test("describe a falling and a landed drop", function()
	local d = M.new_drop(3, 0, 120, 600)
	t.eq(d.id, "drop_3")
	t.eq(M.describe(d, 0, 0, true), "Supply drop 120 m north; 10 min left.")
	d.phase, d.z, d.left = "landed", 5, 61
	t.eq(M.describe(d, 0, 0, true), "Supply drop landed 120 m north; 2 min left.")
	t.eq(M.describe(d, 0, 115, true), "Supply drop right here; 2 min left.")
	d.left = 0
	t.eq(M.describe(d, 0, 115, true), "Supply drop right here; 0 min left.")
end)

t.test("step runs the clock out", function()
	local d = M.new_drop(1, 0, 0, 2)
	t.falsy(M.step(d, 1.5))
	t.truthy(M.step(d, 0.5))
end)

t.test("saved form round-trips", function()
	local d = M.new_drop(4, 10.5, -20.25, 300)
	d.phase, d.z = "landed", 7.5
	local raw = M.to_saved(d, 5)
	local back, n = M.parse_saved(raw, 900)
	t.eq(n, 5)
	t.eq(back.id, "drop_4")
	t.eq(back.phase, "landed")
	t.eq(back.x, 10.5)
	t.eq(back.z, 7.5)
	t.eq(back.left, 300)
	local none, n2 = M.parse_saved(M.to_saved(nil, 9), 900)
	t.eq(none, nil)
	t.eq(n2, 9)
end)

t.test("parse_saved drops malformed records and caps the time left", function()
	local cases = {
		{ next_n = 3, drop = { n = 3, x = 0, y = 0, left = 10, phase = "falling" } }, -- n not below next_n
		{ next_n = 3, drop = { n = 1, x = 0 / 0, y = 0, left = 10, phase = "falling" } },
		{ next_n = 3, drop = { n = 1, x = 0, y = 0, left = 0, phase = "falling" } },
		{ next_n = 3, drop = { n = 1, x = 0, y = 0, left = 10, phase = "flying" } },
		{ next_n = 3, drop = { n = 1, x = 0, y = 0, left = 10, phase = "landed" } }, -- no z
		{ next_n = 3, drop = { n = 1.5, x = 0, y = 0, left = 10, phase = "falling" } },
		{ next_n = 3, drop = "x" },
	}
	for i, raw in cases do
		local d, n = M.parse_saved(raw, 900)
		t.eq(d, nil, "case " .. i)
		t.eq(n, 3, "case " .. i)
	end
	t.eq(select(2, M.parse_saved({ next_n = -4 }, 900)), 1)
	t.eq(select(2, M.parse_saved("junk", 900)), 1)
	local d = M.parse_saved({ next_n = 3, drop = { n = 2, x = 1, y = 2, left = 5000, phase = "falling" } }, 900)
	t.eq(d.left, 900)
end)

return t.finish()
