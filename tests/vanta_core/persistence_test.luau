-- vanta_core/persistence: codec, schema version, stores (memory and vise.storage mock).
local t = require("testkit")
local inventory = require("vanta_core/inventory")
local persistence = require("vanta_core/persistence")
local sample = require("sample_items")
local vise_mock = require("vise_mock")

local function filled(reg)
	local inv = inventory.new(reg, { id = "player", slots = 8, max_weight = 30 })
	inv:add("water_bottle", 7)
	inv:add("bandage", 3)
	inv:add("jerry_can", 1)
	inv:move(2, 6)
	return inv
end

local function empty(reg, slots: number?)
	return inventory.new(reg, { id = "player", slots = slots or 8, max_weight = 30 })
end

t.test("encode is compact and versioned", function()
	local reg = sample.registry()
	local text = persistence.encode_inventory(filled(reg))
	t.eq(text, "vc1|1=water_bottle*5,3=bandage*3,4=jerry_can*1,6=water_bottle*2")
	t.eq(persistence.encode_inventory(empty(reg)), "vc1|")
end)

t.test("round trip through the memory store keeps every slot", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	local original = filled(reg)
	t.eq((persistence.save_inventory(store, "player", original)), true)
	local restored = empty(reg)
	local ok, report = persistence.load_inventory(store, "player", restored)
	t.eq(ok, true)
	t.eq(report, { loaded = 4, dropped = {} })
	t.eq(restored:list(), original:list())
	t.near(restored:weight(), original:weight())
end)

t.test("round trip of an empty inventory", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	persistence.save_inventory(store, "player", empty(reg))
	local restored = empty(reg)
	restored:add("note", 1)
	t.eq((persistence.load_inventory(store, "player", restored)), true)
	t.truthy(restored:is_empty(), "loading an empty record clears the inventory")
end)

t.test("round trip through vise.storage keeps the data and the prefix", function()
	local reg = sample.registry()
	local vise = vise_mock.new()
	local store = persistence.vise_store(vise.storage)
	t.eq((persistence.save_inventory(store, "player", filled(reg))), true)
	t.eq(vise.storage.keys(), { "vc:player" })
	t.eq(type(vise.storage.get("vc:player")), "string")
	local restored = empty(reg)
	t.eq((persistence.load_inventory(store, "player", restored)), true)
	t.eq(restored:list(), filled(reg):list())
	local custom = persistence.vise_store(vise.storage, { prefix = "loot:" })
	custom:write("crate_1", "vc1|")
	t.eq(vise.storage.keys(), { "loot:crate_1", "vc:player" })
end)

t.test("a missing key is not_found and leaves the inventory alone", function()
	local reg = sample.registry()
	local inv = empty(reg)
	inv:add("note", 1)
	t.fails_with("not_found", persistence.load_inventory(persistence.memory_store(), "nobody", inv))
	t.fails_with("not_found", persistence.load_inventory(persistence.vise_store(vise_mock.new().storage), "nobody", inv))
	t.eq(inv:count("note"), 1)
end)

t.test("corrupt records are refused and change nothing", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	local inv = filled(reg)
	local before = inv:list()
	local corrupt = {
		42, true, { "vc1|" }, "", "garbage", "vc|1=note*1", "VC1|1=note*1", "vc1",
		"vc1|1=note", "vc1|1=note*", "vc1|=note*1", "vc1|1=Note*1", "vc1|1=note*1,", "vc1|,1=note*1",
		"vc1|1=note*1,,2=note*1", "vc1|1=note*-1", "vc1|1.5=note*1", "vc1|1=note*1;2=note*1",
		"vc1|" .. string.rep("1=note*1,", 2000),
	}
	for index, value in corrupt do
		store:plant("player", value)
		local ok, code = persistence.load_inventory(store, "player", inv)
		t.eq(ok, false, "case " .. index)
		t.eq(code, "corrupt", "case " .. index)
	end
	t.eq(inv:list(), before)
end)

t.test("well-formed records that break inventory rules are refused", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	local inv = empty(reg, 8) -- max_weight 30
	local cases = {
		{ "vc1|9=note*1", "invalid_entries" }, -- slot outside this inventory
		{ "vc1|0=note*1", "invalid_entries" },
		{ "vc1|1=note*1,1=note*1", "invalid_entries" }, -- slot twice
		{ "vc1|1=note*0", "invalid_entries" },
		{ "vc1|1=note*2", "invalid_entries" }, -- over max_stack
		{ "vc1|1=jerry_can*1,2=jerry_can*1,3=jerry_can*1,4=jerry_can*1,5=jerry_can*1,6=jerry_can*1,7=jerry_can*1,8=jerry_can*1", "over_weight" }, -- 32 > 30
		{ "vc1|1=plutonium*1", "unknown_item" },
		{ "vc1|1=note*99999999999999999999", "invalid_entries" },
	}
	for index, case in cases do
		store:plant("player", case[1])
		local ok, code = persistence.load_inventory(store, "player", inv)
		t.eq(ok, false, "case " .. index)
		t.eq(code, case[2], "case " .. index)
	end
	t.truthy(inv:is_empty())
end)

t.test("drop_unknown loads the rest and reports what was dropped", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	store:plant("player", "vc1|1=bandage*2,2=retired_item*4")
	local inv = empty(reg)
	local ok, report = persistence.load_inventory(store, "player", inv, { drop_unknown = true })
	t.eq(ok, true)
	t.eq(report.dropped, { { slot = 2, item = "retired_item", count = 4 } })
	t.eq(inv:list(), { { slot = 1, item = "bandage", count = 2 } })
end)

t.test("older and newer schema versions are unsupported without a migration", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	local inv = empty(reg)
	for _, record in { "vc0|1=note*1", "vc2|1=note*1", "vc999|" } do
		store:plant("player", record)
		t.fails_with("unsupported_version", persistence.load_inventory(store, "player", inv))
	end
	t.truthy(inv:is_empty())
end)

t.test("a migration upgrades an older record step by step", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	-- a hypothetical version 0 that wrote "item:count@slot" separated by ";"
	local function v0_to_v1(text: string): string
		local parts = {}
		for item, count, slot in string.gmatch(string.sub(text, 5), "([%w_]+):(%d+)@(%d+)") do
			table.insert(parts, slot .. "=" .. item .. "*" .. count)
		end
		return "vc1|" .. table.concat(parts, ",")
	end
	store:plant("player", "vc0|bandage:3@2;note:1@5")
	local inv = empty(reg)
	local ok = persistence.load_inventory(store, "player", inv, { migrations = { [0] = v0_to_v1 } })
	t.eq(ok, true)
	t.eq(inv:list(), { { slot = 2, item = "bandage", count = 3 }, { slot = 5, item = "note", count = 1 } })
end)

t.test("a migration that fails or returns the wrong version is corrupt", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	local inv = empty(reg)
	store:plant("player", "vc0|x")
	t.fails_with("corrupt", persistence.load_inventory(store, "player", inv, { migrations = { [0] = function()
		error("bad")
	end } }))
	t.fails_with("corrupt", persistence.load_inventory(store, "player", inv, { migrations = { [0] = function(text)
		return text
	end } }))
	t.fails_with("corrupt", persistence.load_inventory(store, "player", inv, { migrations = { [0] = function()
		return 7
	end } }))
	t.truthy(inv:is_empty())
end)

t.test("a full 256-slot inventory of long ids fits one VISE value", function()
	local reg = sample.registry()
	reg:define({ id = string.rep("x", 48), name = "Long", weight = 0, max_stack = 9999 })
	local big = inventory.new(reg, { id = "stash", slots = inventory.MAX_SLOTS })
	big:add(string.rep("x", 48), 9999 * inventory.MAX_SLOTS > inventory.MAX_COUNT and inventory.MAX_COUNT or 9999 * inventory.MAX_SLOTS)
	local text = persistence.encode_inventory(big) :: string
	t.truthy(#text <= persistence.MAX_RECORD_BYTES, "record is " .. #text .. " bytes")
	local vise = vise_mock.new()
	t.eq((persistence.save_inventory(persistence.vise_store(vise.storage), "stash", big)), true)
	local restored = inventory.new(reg, { id = "stash", slots = inventory.MAX_SLOTS })
	t.eq((persistence.load_inventory(persistence.vise_store(vise.storage), "stash", restored)), true)
	t.eq(restored:list(), big:list())
end)

t.test("encode refuses a record over the VISE string limit", function()
	local entries = {}
	for slot = 1, 400 do
		table.insert(entries, { slot = slot, item = string.rep("y", 48), count = 1 })
	end
	local text, code = persistence.encode_entries(entries)
	t.eq(text, nil, "codec functions return nil on failure")
	t.eq(code, "too_large")
end)

t.test("vise_store: refused writes and storage errors are reported, nothing changes", function()
	local reg = sample.registry()
	local vise = vise_mock.new()
	local store = persistence.vise_store(vise.storage)
	local inv = filled(reg)
	persistence.save_inventory(store, "player", inv)
	local saved = vise.storage.get("vc:player")

	vise.storage_frozen = true -- what VISE does during a reload
	inv:add("note", 1)
	t.fails_with("storage_rejected", persistence.save_inventory(store, "player", inv))
	vise.storage_frozen = false
	t.eq(vise.storage.get("vc:player"), saved)

	local tiny = vise_mock.new({ max_storage_bytes = 4096 })
	local tiny_store = persistence.vise_store(tiny.storage)
	tiny.storage.set("mod_settings", string.rep("s", 4000))
	t.fails_with("storage_rejected", persistence.save_inventory(tiny_store, "player", inv))

	local broken = {
		get = function()
			error("disk on fire")
		end,
		set = function()
			error("disk on fire")
		end,
		remove = function()
			error("disk on fire")
		end,
	}
	local broken_store = persistence.vise_store(broken)
	t.fails_with("storage_error", persistence.save_inventory(broken_store, "player", inv))
	t.fails_with("storage_error", persistence.load_inventory(broken_store, "player", inv))
	t.fails_with("storage_error", broken_store:delete("player"))
end)

t.test("keys are checked against the VISE limit, prefix included", function()
	local reg = sample.registry()
	local inv = empty(reg)
	local store = persistence.vise_store(vise_mock.new().storage)
	t.fails_with("invalid_key", persistence.save_inventory(store, string.rep("k", 126), inv)) -- 3 + 126 > 128
	t.eq((persistence.save_inventory(store, string.rep("k", 125), inv)), true)
	t.fails_with("invalid_key", persistence.save_inventory(store, "", inv))
	t.fails_with("invalid_key", persistence.save_inventory(persistence.memory_store(), "", inv))
	local value, code = store:read(nil :: any)
	t.eq(value, nil)
	t.eq(code, "invalid_key")
	t.raises("pass vise.storage", function()
		persistence.vise_store(nil)
	end)
end)

t.test("memory store: failing writes and delete", function()
	local reg = sample.registry()
	local store = persistence.memory_store()
	store.fail_writes = true
	t.fails_with("write_failed", persistence.save_inventory(store, "player", filled(reg)))
	store.fail_writes = false
	persistence.save_inventory(store, "player", filled(reg))
	t.eq((store:delete("player")), true)
	t.fails_with("not_found", persistence.load_inventory(store, "player", empty(reg)))
end)

t.test("vise_store delete removes the key", function()
	local reg = sample.registry()
	local vise = vise_mock.new()
	local store = persistence.vise_store(vise.storage)
	persistence.save_inventory(store, "player", filled(reg))
	t.eq((store:delete("player")), true)
	t.eq(vise.storage.keys(), {})
end)

return t.finish()
