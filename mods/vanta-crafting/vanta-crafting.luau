-- Vanta Crafting — v0.1.0 (T-503)
-- Data-driven recipes at a workbench. Standing at a workbench, the game's interaction prompt
-- offers the selected recipe; after its craft time the inputs are taken from the player's
-- inventory and the outputs given, through vanta-inventory's events.
--
-- Atomic crafting (same rule as vanta-inventory's container saves: a crash or refusal between two
-- steps can lose items, never duplicate them):
--   1. take every input (one `take` per input, each all-or-nothing in vanta_core);
--      a refused take gives back the inputs already taken;
--   2. give every output; a refused give before any output went in gives the inputs back;
--      after an output went in, nothing is given back (logged as a loss);
--   3. a give that is never answered is not refunded (a late "ok" would duplicate); a take
--      answered "ok" after its timeout is given back.
--
-- Keys (assigned by the Manager in docs/MODDING-NOTES.md §5b; no F-keys, no Shift: with NumLock
-- on, Shift turns a numpad key into a navigation key):
--   NUMPAD1    at a workbench (within 3 m): remove it; elsewhere: place a test workbench here
--   NUMPAD2    at a workbench (within 2.5 m): next recipe; elsewhere: TEST, ask for one set of
--              the selected recipe's inputs
-- No ui_kit page and no vise-menu page (T-402, T-404): prompts and notices only.
--
-- Natives: PLAYER::PLAYER_PED_ID and ENTITY::GET_ENTITY_COORDS, inside vise.on_tick, in pcall;
-- prompts through VISE's prompt_helpers. The recipe and transaction logic below (Model) calls no
-- native and is tested offline (tests/vanta-crafting).

local VERSION = "0.1.0"
local TAG = "[vanta-crafting]"

-- Settings. Risky features: none (prompts, notices and inventory requests only).
local CONFIG = {
	prompt_range = 2.5, -- metres from a workbench: the prompt appears and the keys act on it
	prompt_release = 4.0, -- metres: the prompt goes away and a craft in progress is cancelled
	scan_interval = 0.25, -- seconds between player-position reads
	result_timeout = 3.0, -- seconds to wait for each vanta-inventory answer
	max_benches = 16,
	remove_range = 3.0,
	bench_key = 0x61, -- NUMPAD1: place / remove a test workbench
	recipe_key = 0x62, -- NUMPAD2: next recipe at a workbench / TEST inputs elsewhere
	max_steps_per_tick = 16, -- inventory answers handled in one tick (they are synchronous)
}

-- Display names; an id not listed shows as itself.
local NAMES = {
	cloth = "Cloth",
	duct_tape = "Duct Tape",
	scrap = "Scrap Metal",
	bandage = "Bandage",
	repair_kit = "Repair Kit",
}

-- Recipes: inputs are taken, outputs given, after `time` seconds at the workbench. Item ids
-- belong to vanta-inventory's registry (S2); cloth and duct_tape were requested for T-503.
local RECIPES = {
	{ id = "bandage", name = "Bandages", time = 3,
		inputs = { { item = "cloth", count = 2 } }, outputs = { { item = "bandage", count = 2 } } },
	{ id = "repair_kit", name = "Repair Kit", time = 8,
		inputs = { { item = "scrap", count = 3 }, { item = "duct_tape", count = 1 } },
		outputs = { { item = "repair_kit", count = 1 } } },
	{ id = "repair_kit_makeshift", name = "Makeshift Repair Kit", time = 15,
		inputs = { { item = "scrap", count = 5 } }, outputs = { { item = "repair_kit", count = 1 } } },
}

-- Workbenches that always exist: { id = "w1", x = .., y = .., z = .. }. None known yet; place
-- test ones with NUMPAD1 and copy their coordinates from the log.
local FIXED_BENCHES = {}

---------------------------------------------------------------------------------------------
-- Model: pure Luau, no natives.
---------------------------------------------------------------------------------------------

local Model = {}

local function is_count(n: any): boolean
	return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= 1000
end

local function check_list(list: any, what: string): string?
	if type(list) ~= "table" or #list == 0 then
		return what .. " is empty"
	end
	local seen = {}
	for i, e in ipairs(list) do
		if type(e) ~= "table" or type(e.item) ~= "string" or #e.item == 0 then
			return string.format("%s %d has no item", what, i)
		end
		if not is_count(e.count) then
			return string.format("%s %d (%s) has a bad count", what, i, e.item)
		end
		if seen[e.item] then
			return string.format("%s lists %s twice", what, e.item)
		end
		seen[e.item] = true
	end
	return nil
end

-- Checks a recipe list. Returns true, or false and why.
function Model.validate(recipes: any): (boolean, string?)
	if type(recipes) ~= "table" or #recipes == 0 then
		return false, "no recipes"
	end
	local ids = {}
	for i, r in ipairs(recipes) do
		if type(r) ~= "table" or type(r.id) ~= "string" or not string.match(r.id, "^[%w_]+$") then
			return false, "recipe " .. i .. " has a bad id"
		end
		if ids[r.id] then
			return false, "recipe id " .. r.id .. " is used twice"
		end
		ids[r.id] = true
		if type(r.name) ~= "string" or #r.name == 0 or string.find(r.name, "%c") then
			return false, "recipe " .. r.id .. " has a bad name"
		end
		if type(r.time) ~= "number" or r.time ~= r.time or r.time < 0 or r.time > 600 then
			return false, "recipe " .. r.id .. " has a bad time"
		end
		local why = check_list(r.inputs, "inputs") or check_list(r.outputs, "outputs")
		if why then
			return false, "recipe " .. r.id .. ": " .. why
		end
		for _, o in r.outputs do
			for _, inp in r.inputs do
				if o.item == inp.item then
					return false, "recipe " .. r.id .. ": " .. o.item .. " is both input and output"
				end
			end
		end
	end
	return true, nil
end

-- Inputs the player lacks, given item counts. nil when counts are unknown; {} when nothing lacks.
function Model.missing(recipe: any, counts: { [string]: number }?): { any }?
	if counts == nil then
		return nil
	end
	local out = {}
	for _, inp in recipe.inputs do
		local have = (counts :: { [string]: number })[inp.item] or 0
		if have < inp.count then
			table.insert(out, { item = inp.item, need = inp.count, have = have })
		end
	end
	return out
end

-- "3 Scrap Metal, 1 Duct Tape"
function Model.list_text(list: { any }, names: { [string]: string }): string
	local parts = {}
	for _, e in list do
		table.insert(parts, string.format("%d %s", e.count, names[e.item] or e.item))
	end
	return table.concat(parts, ", ")
end

-- A craft transaction. Phases:
--   "take"      taking inputs, one request each
--   "give"      giving outputs, one request each
--   "rollback"  giving back the inputs taken (refunds)
--   "done"      finished: crafted
--   "failed"    finished: nothing crafted (inputs given back, or nothing taken)
--   "lost"      finished: some items lost (a refund refused, an output refused after another
--               went in, or a give never answered); never a duplicate
function Model.begin(recipe: any): any
	return { recipe = recipe, phase = "take", i = 1, taken = {}, given = {}, refunds = {}, lost = {},
		reason = nil }
end

function Model.finished(tx: any): boolean
	return tx.phase == "done" or tx.phase == "failed" or tx.phase == "lost"
end

-- The next request to send: { op, item, count }, or nil when the transaction is finished.
function Model.next_request(tx: any): any
	if tx.phase == "take" then
		local e = tx.recipe.inputs[tx.i]
		return { op = "take", item = e.item, count = e.count }
	elseif tx.phase == "give" then
		local e = tx.recipe.outputs[tx.i]
		return { op = "give", item = e.item, count = e.count }
	elseif tx.phase == "rollback" then
		local e = tx.refunds[tx.i]
		return { op = "give", item = e.item, count = e.count }
	end
	return nil
end

local function start_rollback(tx: any, reason: string)
	tx.reason = reason
	tx.refunds = table.clone(tx.taken)
	tx.i = 1
	tx.phase = if #tx.refunds > 0 then "rollback" else "failed"
end

-- Applies the answer to the request from next_request. `ok` is true, false, or nil when the
-- request was never answered (timeout). `code` is the inventory's refusal code, if any.
function Model.on_result(tx: any, ok: boolean?, code: string?)
	if tx.phase == "take" then
		local e = tx.recipe.inputs[tx.i]
		if ok == true then
			table.insert(tx.taken, { item = e.item, count = e.count })
			tx.i += 1
			if tx.i > #tx.recipe.inputs then
				tx.phase, tx.i = "give", 1
			end
		else
			-- A take never answered may still have happened: the caller gives it back if a late
			-- "ok" arrives. Either way the inputs taken so far go back now.
			start_rollback(tx, if ok == nil then "no answer to take " .. e.item else "take " .. e.item .. " refused: " .. tostring(code))
		end
	elseif tx.phase == "give" then
		local e = tx.recipe.outputs[tx.i]
		if ok == true then
			table.insert(tx.given, { item = e.item, count = e.count })
			tx.i += 1
			if tx.i > #tx.recipe.outputs then
				tx.phase = "done"
			end
		elseif ok == nil then
			-- Unknown: the output may have gone in. Refunding could duplicate, so stop here.
			tx.reason = "no answer to give " .. e.item
			for _, t in tx.taken do
				table.insert(tx.lost, t)
			end
			tx.phase = "lost"
		elseif #tx.given == 0 then
			start_rollback(tx, "give " .. e.item .. " refused: " .. tostring(code))
		else
			-- Part of the outputs went in: giving the inputs back would duplicate value.
			tx.reason = "give " .. e.item .. " refused after other outputs: " .. tostring(code)
			for j = tx.i, #tx.recipe.outputs do
				table.insert(tx.lost, tx.recipe.outputs[j])
			end
			tx.phase = "lost"
		end
	elseif tx.phase == "rollback" then
		local e = tx.refunds[tx.i]
		if ok ~= true then
			table.insert(tx.lost, e)
		end
		tx.i += 1
		if tx.i > #tx.refunds then
			tx.phase = if #tx.lost > 0 then "lost" else "failed"
		end
	end
end

-- Workbench list as stored: array of { id, x, y, z }; bad entries dropped.
function Model.parse_benches(raw: any, max: number): { any }
	local out = {}
	if type(raw) ~= "table" then
		return out
	end
	local seen = {}
	for _, b in ipairs(raw) do
		if #out >= max then
			break
		end
		if type(b) == "table" and type(b.id) == "string" and string.match(b.id, "^t%d+$") and not seen[b.id] then
			local ok = true
			for _, k in { "x", "y", "z" } do
				local n = b[k]
				if type(n) ~= "number" or n ~= n or math.abs(n) > 100000 then
					ok = false
				end
			end
			if ok then
				seen[b.id] = true
				table.insert(out, { id = b.id, x = b.x, y = b.y, z = b.z })
			end
		end
	end
	return out
end

function Model.next_bench_id(list: { any }): string
	local n = 0
	for _, b in list do
		n = math.max(n, tonumber(string.match(b.id, "^t(%d+)$")) or 0)
	end
	return "t" .. (n + 1)
end

function Model.distance(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

---------------------------------------------------------------------------------------------
-- Script
---------------------------------------------------------------------------------------------

local function log(msg: string)
	vise.log(TAG .. " " .. msg)
end

do
	local ok, why = Model.validate(RECIPES)
	assert(ok, TAG .. " bad RECIPES: " .. tostring(why))
end

local Prompt = nil
do
	local ok, m = pcall(require, "prompt_helpers")
	if ok and type(m) == "table" and type(m.at) == "function" then
		Prompt = m
	end
end

local function notify(text: string)
	if type(vise.gameui) == "table" and type(vise.gameui.notice) == "function" then
		local ok, id = pcall(vise.gameui.notice, "tip", "", text, nil, 6)
		if ok and id then
			log("notice: " .. text)
			return
		end
	end
	log("no notice channel: " .. text)
end

local function call(name: string, sig: string, ...): (boolean, ...any)
	return pcall(vise.native.call, name, sig, ...)
end

local function finite(n: any): boolean
	return type(n) == "number" and n == n and math.abs(n) < 1000000
end

-- The player's position (tick only); nil when unavailable.
local function player_position(): (number?, number?, number?)
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or type(ped) ~= "string" or not vise.native.handle_valid(ped) then
		return nil, nil, nil
	end
	local ok2, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok2 or not (finite(x) and finite(y) and finite(z)) or (x == 0 and y == 0 and z == 0) then
		return nil, nil, nil
	end
	return x, y, z
end

-- State ----------------------------------------------------------------------------------------

local clock = 0.0
local counts: { [string]: number }? = nil
local selected = 1 -- index into RECIPES
local crafting: any = nil -- { recipe, bench, ends_at } while the craft timer runs
local tx: any = nil -- the transaction in progress
local tx_wait: any = nil -- { id, at, op, item, count } the request tx waits for
local answers: { [string]: any } = {} -- request id -> result payload, filled by the handler
local late: { [string]: any } = {} -- timed-out requests: { op, item, count, at }
local next_request = 0
-- A token per load, so an answer to a request made before a reload never matches a new one.
-- A table address plus, where `os.clock` exists, the process clock in ms (guarded: VISE may not
-- offer `os`).
local LOAD_TOKEN = (string.match(tostring({}), "(%x%x%x%x%x%x)$") or "0") .. (function(): string
	local ok, c = pcall(function()
		return os.clock()
	end)
	if ok and type(c) == "number" and c == c then
		return string.format("%x", math.floor(c * 1000) % 0x1000000)
	end
	return ""
end)()
local refunds_out: { [string]: any } = {} -- late-take refunds waiting for their answer
local restore_requested = false
local queried = false
local crafted_total = 0

local benches: { any } = {}
for _, b in FIXED_BENCHES do
	table.insert(benches, { id = b.id, x = b.x, y = b.y, z = b.z, fixed = true })
end
for _, b in Model.parse_benches(vise.storage.get("benches"), CONFIG.max_benches) do
	table.insert(benches, b)
end

local function save_benches()
	local list = {}
	for _, b in benches do
		if not b.fixed then
			table.insert(list, { id = b.id, x = b.x, y = b.y, z = b.z })
		end
	end
	local ok, res = pcall(vise.storage.set, "benches", list)
	if not ok or res ~= true then
		log("could not save the workbenches: " .. tostring(res))
		notify("Workbenches not saved; see the log.")
	end
end

-- Events ---------------------------------------------------------------------------------------

vise.events.on("vanta_inventory:result", function(res)
	if type(res) == "table" and type(res.request) == "string" and string.sub(res.request, 1, 15) == "vanta-crafting:" then
		answers[res.request] = { ok = res.ok == true, code = res.code }
	end
end)

vise.events.on("vanta_inventory:state", function(st)
	if type(st) == "table" and type(st.items) == "table" and (st.inventory == nil or st.inventory == "player") then
		local c = {}
		for k, n in st.items do
			if type(k) == "string" and type(n) == "number" then
				c[k] = n
			end
		end
		counts = c
	end
end)

vise.events.on("vise.mods.restore_all", function()
	restore_requested = true
end)

-- Sends one request; returns its id, or nil when nobody listens.
local function send(op: string, item: string, count: number): string?
	next_request += 1
	local id = "vanta-crafting:" .. LOAD_TOKEN .. ":" .. next_request
	local ok, delivered = pcall(vise.events.emit, "vanta_inventory:" .. op, { item = item, count = count, request = id })
	if not ok or delivered == 0 then
		log(string.format("%s %s x%d not delivered (%s)", op, item, count, if ok then "no vanta-inventory listening" else tostring(delivered)))
		return nil
	end
	return id
end

-- Transaction driver -----------------------------------------------------------------------------

local function finish_tx()
	local r = tx.recipe
	if tx.phase == "done" then
		crafted_total += 1
		log(string.format("CRAFTED %s: took %s, gave %s (total %d)", r.id, Model.list_text(tx.taken, NAMES),
			Model.list_text(tx.given, NAMES), crafted_total))
		notify("Crafted " .. Model.list_text(tx.given, NAMES) .. ".")
	elseif tx.phase == "failed" then
		log(string.format("CRAFT FAILED %s: %s; inputs given back: %s", r.id, tostring(tx.reason),
			if #tx.taken > 0 then Model.list_text(tx.taken, NAMES) else "none taken"))
		local why = tostring(tx.reason)
		local room = string.find(why, "no_space", 1, true) or string.find(why, "over_weight", 1, true)
			or string.find(why, "too_heavy", 1, true) or string.find(why, "stack_full", 1, true)
		notify("Could not craft " .. r.name .. ": " .. (if room then "no room in your inventory" else "nothing was used") .. ".")
	else
		log(string.format("CRAFT LOST %s: %s; lost %s", r.id, tostring(tx.reason), Model.list_text(tx.lost, NAMES)))
		notify("Crafting " .. r.name .. " went wrong; some items were lost. See the log.")
	end
	tx, tx_wait = nil, nil
	pcall(vise.events.emit, "vanta_inventory:query", nil)
end

-- Sends requests and applies answers until the transaction waits on the inventory or ends.
local function pump()
	for _ = 1, CONFIG.max_steps_per_tick do
		if tx == nil then
			return
		end
		if Model.finished(tx) then
			finish_tx()
			return
		end
		if tx_wait == nil then
			local req = Model.next_request(tx)
			local id = send(req.op, req.item, req.count)
			if id == nil then
				log(string.format("TX %s %s %s x%d: inventory not running", tx.recipe.id, req.op, req.item, req.count))
				-- Not delivered, so nothing happened: same as a refusal.
				Model.on_result(tx, false, "not_running")
			else
				tx_wait = { id = id, at = clock, op = req.op, item = req.item, count = req.count }
				log(string.format("TX %s %s %s x%d (%s)", tx.recipe.id, req.op, req.item, req.count, id))
			end
		else
			local a = answers[tx_wait.id]
			if a ~= nil then
				answers[tx_wait.id] = nil
				log(string.format("TX %s answer %s: %s", tx.recipe.id, tx_wait.id, if a.ok then "ok" else tostring(a.code)))
				tx_wait = nil
				Model.on_result(tx, a.ok, a.code)
			elseif clock - tx_wait.at > CONFIG.result_timeout then
				log(string.format("TX %s no answer to %s", tx.recipe.id, tx_wait.id))
				late[tx_wait.id] = tx_wait
				tx_wait = nil
				Model.on_result(tx, nil, nil)
			else
				return -- waiting
			end
		end
	end
end

-- Answers to timed-out requests: a take that happened anyway is given back; a late give is only
-- logged (it was never refunded).
local function handle_late()
	for id, req in table.clone(late) do
		local a = answers[id]
		if a ~= nil then
			answers[id] = nil
			late[id] = nil
			log(string.format("late answer to %s %s x%d: %s", req.op, req.item, req.count, if a.ok then "ok" else tostring(a.code)))
			if a.ok and req.op == "take" then
				local rid = send("give", req.item, req.count)
				if rid then
					refunds_out[rid] = { item = req.item, count = req.count, at = clock }
					log(string.format("giving back %s x%d taken after the timeout (%s)", req.item, req.count, rid))
				else
					log(string.format("LOST %s x%d taken after the timeout: inventory not running", req.item, req.count))
					notify("Could not return " .. (NAMES[req.item] or req.item) .. "; see the log.")
				end
			end
		elseif clock - req.at > 60 then
			late[id] = nil
		end
	end
	for id, r in table.clone(refunds_out) do
		local a = answers[id]
		if a ~= nil then
			answers[id] = nil
			refunds_out[id] = nil
			if a.ok then
				log(string.format("gave back %s x%d taken after the timeout", r.item, r.count))
			else
				log(string.format("LOST %s x%d taken after the timeout: give back refused (%s)", r.item, r.count, tostring(a.code)))
				notify("Could not return " .. (NAMES[r.item] or r.item) .. "; see the log.")
			end
		elseif clock - r.at > CONFIG.result_timeout then
			refunds_out[id] = nil
			log(string.format("no answer to the give back of %s x%d (%s)", r.item, r.count, id))
		end
	end
	-- Answers nobody waits for (old or foreign ids, test gives) are dropped.
	for id in table.clone(answers) do
		if (tx_wait == nil or tx_wait.id ~= id) and late[id] == nil and refunds_out[id] == nil then
			answers[id] = nil
		end
	end
end

-- Prompts and keys ------------------------------------------------------------------------------

local prompts: { [string]: number } = {} -- bench id -> prompt id
local prompt_texts: { [string]: string } = {}
local prompt_errors: { [string]: string } = {}

local function drop_prompt(id: string)
	local pid = prompts[id]
	if pid and Prompt then
		pcall(Prompt.remove, pid)
	end
	prompts[id] = nil
	prompt_texts[id] = nil
end

local function drop_all_prompts()
	for id in table.clone(prompts) do
		drop_prompt(id)
	end
end

local function bench_text(bench: any): string
	if crafting and crafting.bench == bench.id then
		return string.upper(string.format("CRAFTING %s... %ds", crafting.recipe.name, math.max(0, math.ceil(crafting.ends_at - clock))))
	end
	if tx ~= nil then
		return "CRAFTING..."
	end
	local r = RECIPES[selected]
	local miss = Model.missing(r, counts)
	if miss and #miss > 0 then
		local parts = {}
		for _, m in miss do
			table.insert(parts, string.format("%d %s", m.need - m.have, NAMES[m.item] or m.item))
		end
		return string.upper(string.format("CRAFT %s - NEED %s", r.name, table.concat(parts, ", ")))
	end
	return string.upper(string.format("CRAFT %s (%s)", r.name, Model.list_text(r.inputs, NAMES)))
end

local function recipe_notice()
	local r = RECIPES[selected]
	local miss = Model.missing(r, counts)
	local status = if miss == nil then "" elseif #miss == 0 then " - you have everything" else " - missing some"
	notify(string.format("Recipe %d/%d: %s = %s (%ds)%s", selected, #RECIPES, Model.list_text(r.outputs, NAMES),
		Model.list_text(r.inputs, NAMES), r.time, status))
end

local function nearest_bench(x: number, y: number, z: number): (any, number)
	local best, best_d = nil, math.huge
	for _, b in benches do
		local d = Model.distance(x, y, z, b.x, b.y, b.z)
		if d < best_d then
			best, best_d = b, d
		end
	end
	return best, best_d
end

local function place_bench(x: number, y: number, z: number)
	local placed = 0
	for _, b in benches do
		if not b.fixed then
			placed += 1
		end
	end
	if placed >= CONFIG.max_benches then
		notify("Too many test workbenches; remove one first (NUMPAD1 next to it).")
		return
	end
	local b = { id = Model.next_bench_id(benches), x = x, y = y, z = z }
	table.insert(benches, b)
	log(string.format("BENCH %s placed at %.2f %.2f %.2f", b.id, x, y, z))
	notify("Workbench placed here. Press NUMPAD2 next to it to change the recipe.")
	save_benches()
end

local function remove_bench(b: any)
	if b.fixed then
		notify("This workbench is fixed; it cannot be removed.")
		return
	end
	if crafting and crafting.bench == b.id then
		log("craft of " .. crafting.recipe.id .. " cancelled: workbench removed")
		crafting = nil
	end
	drop_prompt(b.id)
	for i, x in benches do
		if x == b then
			table.remove(benches, i)
			break
		end
	end
	log("BENCH " .. b.id .. " removed")
	notify("Workbench removed.")
	save_benches()
end

local function start_craft(b: any)
	if crafting or tx then
		notify("Already crafting.")
		return
	end
	local r = RECIPES[selected]
	local miss = Model.missing(r, counts)
	if miss and #miss > 0 then
		local parts = {}
		for _, m in miss do
			table.insert(parts, string.format("%s %d/%d", NAMES[m.item] or m.item, m.have, m.need))
		end
		notify("Missing: " .. table.concat(parts, ", ") .. ".")
		log("craft " .. r.id .. " refused: missing " .. table.concat(parts, ", "))
		return
	end
	crafting = { recipe = r, bench = b.id, ends_at = clock + r.time }
	log(string.format("CRAFT START %s at %s (%ds)", r.id, b.id, r.time))
	notify(string.format("Crafting %s... stay at the workbench (%ds).", r.name, r.time))
end

-- Tick ------------------------------------------------------------------------------------------

local function key_bench(): boolean
	return vise.input.just_pressed(CONFIG.bench_key) == true
end
local function key_recipe(): boolean
	return vise.input.just_pressed(CONFIG.recipe_key) == true
end

local scan_timer = 0.0
local position_ok = true
local last_x: number?, last_y: number?, last_z: number? = nil, nil, nil

local function restore_all()
	restore_requested = false
	drop_all_prompts()
	if crafting then
		log("craft of " .. crafting.recipe.id .. " cancelled: restore_all")
		crafting = nil
	end
	log("restore_all: prompts removed")
end

local function step(dt: number)
	clock += dt
	if restore_requested then
		restore_all()
	end
	if not queried then
		queried = true
		pcall(vise.events.emit, "vanta_inventory:query", nil)
	end
	pump()
	handle_late()

	scan_timer -= dt
	local bench_pressed, recipe_pressed = key_bench(), key_recipe()
	if scan_timer <= 0 or bench_pressed or recipe_pressed then
		scan_timer = CONFIG.scan_interval
		local x, y, z = player_position()
		if x == nil then
			if position_ok then
				position_ok = false
				log("player position unavailable; paused")
			end
			last_x = nil
		else
			if not position_ok then
				position_ok = true
				log("player position available again")
			end
			last_x, last_y, last_z = x, y, z
		end
	end
	if last_x == nil then
		return
	end
	local px, py, pz = last_x :: number, last_y :: number, last_z :: number
	local near, near_d = nearest_bench(px, py, pz)

	-- Keys.
	if bench_pressed then
		if near and near_d <= CONFIG.remove_range then
			remove_bench(near)
		else
			place_bench(px, py, pz)
		end
		near, near_d = nearest_bench(px, py, pz)
	elseif recipe_pressed then
		if near and near_d <= CONFIG.prompt_range then
			selected = selected % #RECIPES + 1
			log("recipe " .. RECIPES[selected].id .. " selected")
			recipe_notice()
		else
			local r = RECIPES[selected]
			for _, inp in r.inputs do
				if send("give", inp.item, inp.count) then
					log(string.format("TEST give %s x%d asked", inp.item, inp.count))
				else
					notify("Vanta Inventory is not running.")
					break
				end
			end
		end
	end

	-- Craft timer: cancelled when the player walks away.
	if crafting then
		local b = nil
		for _, x in benches do
			if x.id == crafting.bench then
				b = x
			end
		end
		if b == nil or Model.distance(px, py, pz, b.x, b.y, b.z) > CONFIG.prompt_release then
			log("craft of " .. crafting.recipe.id .. " cancelled: player left the workbench")
			notify("Crafting cancelled: you left the workbench.")
			crafting = nil
		elseif clock >= crafting.ends_at then
			local r = crafting.recipe
			crafting = nil
			tx = Model.begin(r)
			log("CRAFT RUN " .. r.id)
			pump()
		end
	end

	-- Prompts.
	if Prompt then
		for _, b in benches do
			local d = Model.distance(px, py, pz, b.x, b.y, b.z)
			local pid = prompts[b.id]
			if pid and not Prompt.exists(pid) then
				drop_prompt(b.id) -- the game dropped it (a save load)
				pid = nil
			end
			if pid and d > CONFIG.prompt_release then
				drop_prompt(b.id)
			elseif pid == nil and d <= CONFIG.prompt_range then
				local text = bench_text(b)
				local made, why = Prompt.at(b.x, b.y, b.z, text)
				if made then
					prompts[b.id] = made
					prompt_texts[b.id] = text
					prompt_errors[b.id] = nil
					log(string.format("prompt %s shown: %s%s", b.id, text, if why then " (" .. why .. ")" else ""))
				elseif prompt_errors[b.id] ~= why then
					prompt_errors[b.id] = why
					log("prompt " .. b.id .. " not shown: " .. tostring(why))
				end
			elseif pid then
				local text = bench_text(b)
				if prompt_texts[b.id] ~= text then
					pcall(Prompt.set_text, pid, text)
					prompt_texts[b.id] = text
				end
				if Prompt.pressed(pid) then
					log("prompt " .. b.id .. " pressed")
					start_craft(b)
				end
			end
		end
	end
end

vise.on_tick(function(dt: number)
	local ok, err = pcall(step, if finite(dt) and dt > 0 then dt else 0)
	if not ok then
		log("tick error: " .. tostring(err))
	end
end)

-- VISE 0.4.0 runs "reload" and "removed" handlers on the script tick (natives work); at
-- "shutdown" natives are unavailable. A craft timer is simply dropped (nothing was taken yet).
vise.on_unload(function(reason: string)
	if reason ~= "shutdown" then
		pcall(drop_all_prompts)
	end
	if tx ~= nil then
		log(string.format("unloaded during a craft of %s (phase %s): items may be lost, never duplicated",
			tx.recipe.id, tostring(tx.phase)))
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (%d recipes, %d workbenches, prompts %s)", VERSION, #RECIPES, #benches,
	if Prompt then "on" else "off"))

-- For the offline tests (VISE ignores what a script returns).
return {
	VERSION = VERSION,
	CONFIG = CONFIG,
	RECIPES = RECIPES,
	Model = Model,
	benches = function()
		return benches
	end,
	prompts = prompts,
	state = function()
		return { selected = selected, crafting = crafting, tx = tx, late = late }
	end,
}
