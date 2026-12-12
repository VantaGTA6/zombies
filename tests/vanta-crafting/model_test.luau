-- The pure recipe and transaction model of mods/vanta-crafting (Model, returned by the script).
local t = require("testkit")
local vise_mock = require("vise_mock")

vise = vise_mock.new({ runtime = true })
local mod = load_mod_script("vanta-crafting")
local M = mod.Model

local KIT = { id = "kit", name = "Kit", time = 1,
	inputs = { { item = "scrap", count = 3 }, { item = "tape", count = 1 } },
	outputs = { { item = "repair_kit", count = 1 } } }
local TWO_OUT = { id = "two", name = "Two", time = 1,
	inputs = { { item = "scrap", count = 2 } },
	outputs = { { item = "a", count = 1 }, { item = "b", count = 1 } } }

-- Drives a transaction with a list of answers (true / false / "timeout"); returns the requests.
local function run(recipe: any, answers: { any }): (any, { any })
	local tx = M.begin(recipe)
	local sent = {}
	local i = 1
	while not M.finished(tx) do
		local req = M.next_request(tx)
		assert(req, "a running transaction always has a next request")
		table.insert(sent, req.op .. " " .. req.item .. " x" .. req.count)
		local a = answers[i]
		i += 1
		if a == "timeout" then
			M.on_result(tx, nil, nil)
		else
			M.on_result(tx, a == nil or a == true, if a == false then "refused" else nil)
		end
		assert(i < 50, "runaway transaction")
	end
	return tx, sent
end

t.test("loading calls no native", function()
	t.eq(#vise.native_calls, 0)
end)

t.test("the shipped recipes are valid", function()
	t.eq({ M.validate(mod.RECIPES) }, { true })
end)

t.test("validate rejects bad recipes", function()
	local function bad(r: any, fragment: string)
		local ok, why = M.validate({ r })
		t.eq(ok, false)
		t.truthy(string.find(tostring(why), fragment, 1, true), "reason " .. tostring(why))
	end
	bad({ id = "a b", name = "X", time = 1, inputs = KIT.inputs, outputs = KIT.outputs }, "bad id")
	bad({ id = "a", name = "", time = 1, inputs = KIT.inputs, outputs = KIT.outputs }, "bad name")
	bad({ id = "a", name = "X", time = -1, inputs = KIT.inputs, outputs = KIT.outputs }, "bad time")
	bad({ id = "a", name = "X", time = 1, inputs = {}, outputs = KIT.outputs }, "inputs is empty")
	bad({ id = "a", name = "X", time = 1, inputs = { { item = "s", count = 1.5 } }, outputs = KIT.outputs }, "bad count")
	bad({ id = "a", name = "X", time = 1, inputs = { { item = "s", count = 1 }, { item = "s", count = 2 } },
		outputs = KIT.outputs }, "twice")
	bad({ id = "a", name = "X", time = 1, inputs = { { item = "s", count = 1 } },
		outputs = { { item = "s", count = 1 } } }, "both input and output")
	t.eq(M.validate({ KIT, KIT }), false)
	t.eq(M.validate({}), false)
end)

t.test("missing lists what lacks; unknown counts give nil", function()
	t.eq(M.missing(KIT, nil), nil)
	t.eq(M.missing(KIT, { scrap = 3, tape = 1 }), {})
	t.eq(M.missing(KIT, { scrap = 1 }), { { item = "scrap", need = 3, have = 1 }, { item = "tape", need = 1, have = 0 } })
end)

t.test("all answers ok: inputs taken in order, then outputs given", function()
	local tx, sent = run(KIT, {})
	t.eq(tx.phase, "done")
	t.eq(sent, { "take scrap x3", "take tape x1", "give repair_kit x1" })
	t.eq(tx.taken, KIT.inputs)
	t.eq(tx.given, KIT.outputs)
end)

t.test("first take refused: nothing taken, nothing given", function()
	local tx, sent = run(KIT, { false })
	t.eq(tx.phase, "failed")
	t.eq(sent, { "take scrap x3" })
end)

t.test("second take refused: the first input is given back", function()
	local tx, sent = run(KIT, { true, false, true })
	t.eq(tx.phase, "failed")
	t.eq(sent, { "take scrap x3", "take tape x1", "give scrap x3" })
	t.eq(tx.given, {})
end)

t.test("take never answered: earlier inputs given back", function()
	local tx, sent = run(KIT, { true, "timeout", true })
	t.eq(tx.phase, "failed")
	t.eq(sent, { "take scrap x3", "take tape x1", "give scrap x3" })
	t.truthy(string.find(tx.reason, "no answer to take tape", 1, true))
end)

t.test("output refused (no room): every input is given back", function()
	local tx, sent = run(KIT, { true, true, false, true, true })
	t.eq(tx.phase, "failed")
	t.eq(sent, { "take scrap x3", "take tape x1", "give repair_kit x1", "give scrap x3", "give tape x1" })
end)

t.test("output never answered: no refund (a late ok would duplicate)", function()
	local tx, sent = run(KIT, { true, true, "timeout" })
	t.eq(tx.phase, "lost")
	t.eq(sent, { "take scrap x3", "take tape x1", "give repair_kit x1" })
	t.eq(tx.lost, KIT.inputs)
end)

t.test("second output refused after the first went in: no refund, the rest is lost", function()
	local tx, sent = run(TWO_OUT, { true, true, false })
	t.eq(tx.phase, "lost")
	t.eq(sent, { "take scrap x2", "give a x1", "give b x1" })
	t.eq(tx.given, { { item = "a", count = 1 } })
	t.eq(tx.lost, { { item = "b", count = 1 } })
end)

t.test("a refused refund is recorded as lost", function()
	local tx = run(KIT, { true, false, false })
	t.eq(tx.phase, "lost")
	t.eq(tx.lost, { { item = "scrap", count = 3 } })
end)

t.test("no path gives out more than it takes in", function()
	-- Every answer sequence up to length 6 over {ok, refused, timeout}: items given back never
	-- exceed items taken, and outputs plus refunds never both happen.
	local choices = { true, false, "timeout" }
	local function each(prefix: { any }, depth: number)
		local tx, sent = run(KIT, prefix)
		local refunded = {}
		local taken = {}
		for _, e in tx.taken do
			taken[e.item] = (taken[e.item] or 0) + e.count
		end
		local gave_output = #tx.given > 0
		for _, line in sent do
			local op, item, n = string.match(line, "^(%a+) ([%w_]+) x(%d+)$")
			if op == "give" and item ~= "repair_kit" then
				refunded[item] = (refunded[item] or 0) + tonumber(n)
			end
		end
		for item, n in refunded do
			t.truthy(n <= (taken[item] or 0), "refund of " .. item .. " exceeds what was taken")
			t.falsy(gave_output, "refund after an output went in")
		end
		if depth < 6 then
			for _, c in choices do
				local next_prefix = table.clone(prefix)
				table.insert(next_prefix, c)
				each(next_prefix, depth + 1)
			end
		end
	end
	each({}, 0)
end)

t.test("stored workbenches: bad entries dropped, ids continue", function()
	local list = M.parse_benches({
		{ id = "t1", x = 1, y = 2, z = 3 }, { id = "t1", x = 1, y = 2, z = 3 }, { id = "w", x = 1, y = 2, z = 3 },
		{ id = "t3", x = 0 / 0, y = 2, z = 3 }, "junk", { id = "t7", x = 4, y = 5, z = 6 },
	}, 16)
	t.eq(list, { { id = "t1", x = 1, y = 2, z = 3 }, { id = "t7", x = 4, y = 5, z = 6 } })
	t.eq(M.next_bench_id(list), "t8")
	t.eq(M.parse_benches(nil, 16), {})
end)

t.test("list_text uses display names", function()
	t.eq(M.list_text(KIT.inputs, { scrap = "Scrap Metal" }), "3 Scrap Metal, 1 tape")
end)

return t.finish()
