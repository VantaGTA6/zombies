-- vanta_core/items: registry and definition validation.
local t = require("testkit")
local items = require("vanta_core/items")

local function water(overrides: { [string]: any }?)
	local def = { id = "water_bottle", name = "Water bottle", weight = 0.5, max_stack = 5, tags = { "drink", "consumable" } }
	for k, v in overrides or {} do
		def[k] = v
	end
	return def
end

t.test("defines an item and reads it back frozen", function()
	local reg = items.new()
	local ok, def = reg:define(water())
	t.eq(ok, true)
	t.eq(def.id, "water_bottle")
	t.eq(reg:count(), 1)
	t.truthy(reg:has("water_bottle"))
	local got = reg:get("water_bottle")
	t.eq(got.name, "Water bottle")
	t.eq(got.weight, 0.5)
	t.eq(got.max_stack, 5)
	t.eq(got.tags, { "drink", "consumable" })
	t.truthy(table.isfrozen(got), "definition is frozen")
	t.truthy(table.isfrozen(got.tags), "tags are frozen")
	t.raises("readonly", function()
		(got :: any).weight = 99
	end)
end)

t.test("the stored definition is a copy, not the caller's table", function()
	local reg = items.new()
	local source = water()
	reg:define(source)
	source.name = "changed"
	source.tags[1] = "changed"
	t.eq(reg:get("water_bottle").name, "Water bottle")
	t.eq(reg:get("water_bottle").tags[1], "drink")
end)

t.test("tags and props are optional; props keep simple values", function()
	local reg = items.new()
	t.eq((reg:define({ id = "scrap", name = "Scrap", weight = 1, max_stack = 50 })), true)
	t.eq(reg:get("scrap").tags, {})
	t.eq((reg:define({ id = "jerry_can", name = "Jerry can", weight = 2, max_stack = 1, props = { fuel_litres = 20, refillable = true } })), true)
	t.eq(reg:get("jerry_can").props.fuel_litres, 20)
end)

t.test("has_tag and ids filter by tag, sorted", function()
	local reg = items.new()
	reg:define(water())
	reg:define({ id = "bandage", name = "Bandage", weight = 0.1, max_stack = 10, tags = { "medical", "consumable" } })
	reg:define({ id = "scrap", name = "Scrap", weight = 1, max_stack = 50 })
	t.truthy(reg:has_tag("bandage", "medical"))
	t.falsy(reg:has_tag("bandage", "drink"))
	t.falsy(reg:has_tag("missing", "drink"))
	t.eq(reg:ids(), { "bandage", "scrap", "water_bottle" })
	t.eq(reg:ids("consumable"), { "bandage", "water_bottle" })
	t.eq(reg:ids("nothing"), {})
end)

t.test("unknown ids read as nil", function()
	local reg = items.new()
	t.eq(reg:get("nope"), nil)
	t.falsy(reg:has("nope"))
end)

t.test("invalid definitions are refused with a code and change nothing", function()
	local cases = {
		{ "not a table", "invalid_definition" },
		{ water({ colour = "blue" }), "invalid_definition" },
		{ water({ id = "" }), "invalid_id" },
		{ water({ id = "Water" }), "invalid_id" },
		{ water({ id = "water bottle" }), "invalid_id" },
		{ water({ id = "_water" }), "invalid_id" },
		{ water({ id = string.rep("a", 49) }), "invalid_id" },
		{ water({ id = 12 }), "invalid_id" },
		{ water({ name = "" }), "invalid_name" },
		{ water({ name = string.rep("n", 65) }), "invalid_name" },
		{ water({ weight = -1 }), "invalid_weight" },
		{ water({ weight = 0 / 0 }), "invalid_weight" },
		{ water({ weight = math.huge }), "invalid_weight" },
		{ water({ weight = "1" }), "invalid_weight" },
		{ water({ max_stack = 0 }), "invalid_max_stack" },
		{ water({ max_stack = 1.5 }), "invalid_max_stack" },
		{ water({ max_stack = 10000 }), "invalid_max_stack" },
		{ water({ tags = "drink" }), "invalid_tags" },
		{ water({ tags = { "drink", "drink" } }), "invalid_tags" },
		{ water({ tags = { "Drink" } }), "invalid_tags" },
		{ water({ tags = { x = "drink" } }), "invalid_tags" },
		{ water({ props = { nested = {} } }), "invalid_props" },
		{ water({ props = { [1] = "x" } }), "invalid_props" },
	}
	local reg = items.new()
	for index, case in cases do
		local ok, code = reg:define(case[1])
		t.eq(ok, false, "case " .. index)
		t.eq(code, case[2], "case " .. index)
	end
	t.eq(reg:count(), 0)
end)

t.test("weight zero and max_stack 1 are valid edges", function()
	local reg = items.new()
	t.eq((reg:define(water({ weight = 0, max_stack = 1 }))), true)
end)

t.test("a duplicate id is refused and keeps the first definition", function()
	local reg = items.new()
	reg:define(water())
	t.fails_with("duplicate_id", reg:define(water({ name = "Other" })))
	t.eq(reg:get("water_bottle").name, "Water bottle")
end)

t.test("define_many is all or nothing", function()
	local reg = items.new()
	local ok, code, detail = reg:define_many({
		{ id = "a", name = "A", weight = 1, max_stack = 1 },
		{ id = "b", name = "B", weight = -1, max_stack = 1 },
	})
	t.eq(ok, false)
	t.eq(code, "invalid_weight")
	t.truthy(string.find(detail, "entry 2", 1, true), detail)
	t.eq(reg:count(), 0, "nothing defined after a failed batch")

	t.fails_with("duplicate_id", reg:define_many({
		{ id = "a", name = "A", weight = 1, max_stack = 1 },
		{ id = "a", name = "A again", weight = 1, max_stack = 1 },
	}))
	t.eq(reg:count(), 0)

	local done, n = reg:define_many({
		{ id = "a", name = "A", weight = 1, max_stack = 1 },
		{ id = "b", name = "B", weight = 2, max_stack = 3 },
	})
	t.eq(done, true)
	t.eq(n, 2)
	t.eq(reg:ids(), { "a", "b" })
end)

t.test("registries are independent", function()
	local one, two = items.new(), items.new()
	one:define(water())
	t.falsy(two:has("water_bottle"))
end)

return t.finish()
