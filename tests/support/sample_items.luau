-- Test content: a small registry used by the inventory, persistence and loop tests.
-- These items are examples for tests only, not game content.
local items = require("vanta_core/items")

local sample = {}

sample.DEFS = {
	{ id = "water_bottle", name = "Water bottle", weight = 0.5, max_stack = 5, tags = { "drink", "consumable" } },
	{ id = "bandage", name = "Bandage", weight = 0.1, max_stack = 10, tags = { "medical", "consumable" } },
	{ id = "scrap", name = "Scrap metal", weight = 1, max_stack = 50, tags = { "material" } },
	{ id = "jerry_can", name = "Jerry can", weight = 4, max_stack = 1, tags = { "fuel" } },
	{ id = "note", name = "Note", weight = 0, max_stack = 1 },
}

function sample.registry()
	local reg = items.new()
	local ok, code, detail = reg:define_many(sample.DEFS)
	assert(ok, tostring(code) .. ": " .. tostring(detail))
	return reg
end

return sample
