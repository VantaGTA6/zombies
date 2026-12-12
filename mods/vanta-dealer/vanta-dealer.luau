-- Vanta Dealer — v0.1.0
-- NPC dealers (T-602): buy and sell items for `cash` at a dealer point. Trades go through the
-- inventory owner (vanta-inventory) with its give/take events; this script never holds the
-- player's items. Without a page (T-402/T-404 undecided) a dealer is a "counter": offers sit on a
-- circle around the dealer point and the one nearest the player shows the game's prompt
-- ("BUY Water Bottle - 5 cash"); walking around the dealer changes the offer.
--
-- Keys (top row, approved for this script in docs/MODDING-NOTES.md §5b):
--   5          place a test dealer here, or remove the one within 5 m
--   Shift+5    TEST: ask vanta-inventory for 20 cash
-- Natives: PLAYER::PLAYER_PED_ID and ENTITY::GET_ENTITY_COORDS on the tick (as vanta-inventory);
-- prompts through VISE's prompt_helpers. With CONFIG.spawn_peds (off): VISE::_CREATE_PED, at most
-- once per dealer per load, never retried after it queued a ped (no handle, no cleanup: README).
--
-- Needs VISE 0.4.0: scripts\lib\vanta_core.luau + vanta_core\*.luau, prompt_helpers.luau, and the
-- vanta-inventory script (the item owner).

local VERSION = "0.1.0"
local TAG = "[vanta-dealer]"

-- Settings. Risky features: spawn_peds (off).
local CONFIG = {
	dealer_range = 3.0, -- metres from the dealer point: the nearest offer's prompt shows
	dealer_release = 4.5, -- metres: prompts go away
	counter_radius = 1.5, -- metres: offers sit on this circle around the dealer point
	scan_interval = 0.25,
	restock_seconds = 120, -- one unit of each offer below its stock comes back this often
	max_dealers = 8,
	dealer_key = 0x35 :: number?, -- 5: place / remove a test dealer; Shift+5: TEST cash. nil = no key
	test_cash = 20,
	-- Dealer body (VISE::_CREATE_PED, unproven: README "Dealer ped"). Off. The trade works without
	-- it. ped_model: a 64-bit model hash as "0x..." read in game (no civilian model is known).
	spawn_peds = false,
	ped_model = nil :: string?,
	ped_start_delay = 45, -- seconds of valid player position before the first spawn (L-114)
	ped_spawn_range = 40, -- metres: only a dealer this close to the player gets its ped
	ped_retry_seconds = 5, -- after a 0 ("not queued"), at most ped_retries more tries
	ped_retries = 3,
}

-- What a dealer trades. buy = the player pays, sell = the player receives (nil = not bought);
-- stock = units on hand at start and the level restocking returns to; max = what it will hold.
local CATALOG = {
	{ item = "water_bottle", buy = 5, sell = 2, stock = 6, max = 12 },
	{ item = "canned_food", buy = 6, sell = 3, stock = 6, max = 12 },
	{ item = "bandage", buy = 8, sell = 3, stock = 4, max = 8 },
	{ item = "jerry_can", buy = 25, sell = 10, stock = 1, max = 3 },
	{ item = "repair_kit", buy = 30, sell = 12, stock = 1, max = 3 },
	{ item = "scrap", buy = nil, sell = 1, stock = 0, max = 40 },
}
-- Display names (the registry lives in vanta-inventory; these only label prompts and notices).
local NAMES = {
	water_bottle = "Water Bottle", canned_food = "Canned Food", bandage = "Bandage",
	jerry_can = "Jerry Can", repair_kit = "Repair Kit", scrap = "Scrap Metal",
}
local MONEY = "cash"

-- Dealers that always exist: { id = "d_start", x = .., y = .., z = .. }. Empty: no position is
-- recorded yet. Place a test dealer (key 5); the log line gives coordinates to copy here.
local FIXED_DEALERS = {}

local core = require("vanta_core")
local prompt_ok, Prompt = pcall(require, "prompt_helpers")

local function log(message: string)
	vise.log(TAG .. " " .. message)
end

if not prompt_ok then
	log("prompt_helpers not available, no trade prompts: " .. tostring(Prompt))
	Prompt = nil
end

-- Trade model (pure Luau, no vise) -----------------------------------------------------------

local Model = {}
Model.__index = Model
Model.RECORD_PREFIX = "vd1|"

local function count_ok(n: any): boolean
	return type(n) == "number" and n == math.floor(n) and n >= 1 and n <= 9999
end

-- A dealer's stock book from a catalog: { offers = { [item] = offer }, order = { item } }.
function Model.new(catalog: { any })
	local self = setmetatable({ offers = {}, order = {}, clock = {} }, Model)
	for _, o in catalog do
		self.offers[o.item] = { item = o.item, buy = o.buy, sell = o.sell, base = o.stock, max = o.max, stock = o.stock }
		table.insert(self.order, o.item)
		self.clock[o.item] = 0
	end
	return self
end

-- Checks a catalog; returns true or false and why.
function Model.check(catalog: any): (boolean, string?)
	if type(catalog) ~= "table" or #catalog == 0 then
		return false, "catalog must be a non-empty array"
	end
	local seen = {}
	for i, o in catalog do
		if type(o) ~= "table" or type(o.item) ~= "string" or not string.match(o.item, "^[a-z0-9][a-z0-9_.%-]*$") then
			return false, "entry " .. i .. ": bad item id"
		end
		if seen[o.item] then
			return false, "entry " .. i .. ": duplicate " .. o.item
		end
		seen[o.item] = true
		if o.item == MONEY then
			return false, "entry " .. i .. ": the money item can't be traded"
		end
		if o.buy == nil and o.sell == nil then
			return false, "entry " .. i .. ": neither buy nor sell"
		end
		for _, k in { "buy", "sell" } do
			if o[k] ~= nil and not count_ok(o[k]) then
				return false, "entry " .. i .. ": " .. k .. " must be an integer 1..9999"
			end
		end
		if o.buy and o.sell and o.sell > o.buy then
			return false, "entry " .. i .. ": sell above buy (free money)"
		end
		if type(o.stock) ~= "number" or o.stock ~= math.floor(o.stock) or o.stock < 0 or not count_ok(o.max) or o.stock > o.max then
			return false, "entry " .. i .. ": stock must be an integer 0..max"
		end
	end
	return true, nil
end

-- side: "buy" (the player buys) or "sell" (the player sells). Returns total price, or nil and a
-- code: bad_count, not_traded, no_stock, dealer_full.
function Model.quote(self: any, side: string, item: string, count: number): (number?, string?)
	if not count_ok(count) then
		return nil, "bad_count"
	end
	local o = self.offers[item]
	local price = o and o[side]
	if o == nil or price == nil or (side ~= "buy" and side ~= "sell") then
		return nil, "not_traded"
	end
	if side == "buy" and o.stock < count then
		return nil, "no_stock"
	end
	if side == "sell" and o.stock + count > o.max then
		return nil, "dealer_full"
	end
	return price * count, nil
end

-- Applies a trade the inventory has completed.
function Model.commit(self: any, side: string, item: string, count: number)
	local o = self.offers[item]
	o.stock = math.clamp(o.stock + (if side == "buy" then -count else count), 0, o.max)
	self.clock[item] = 0
end

-- Time passes: an offer below its base stock gains one unit per `period` seconds; one above it
-- (bought from players) loses one. Returns true when any stock changed.
function Model.restock(self: any, seconds: number, period: number): boolean
	if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 or period <= 0 then
		return false
	end
	local changed = false
	for _, item in self.order do
		local o = self.offers[item]
		if o.stock == o.base then
			self.clock[item] = 0
		else
			self.clock[item] += seconds
			while self.clock[item] >= period and o.stock ~= o.base do
				self.clock[item] -= period
				o.stock += if o.stock < o.base then 1 else -1
				changed = true
			end
		end
	end
	return changed
end

function Model.encode(self: any): string
	local parts = {}
	for _, item in self.order do
		table.insert(parts, item .. "=" .. self.offers[item].stock)
	end
	return Model.RECORD_PREFIX .. table.concat(parts, ",")
end

-- Loads stock levels; unknown items are ignored, values are clamped. true, or false and a code.
function Model.decode(self: any, text: any): (boolean, string?)
	if type(text) ~= "string" then
		return false, "corrupt"
	end
	local version = string.match(text, "^vd(%d+)|")
	if version == nil then
		return false, "corrupt"
	end
	if version ~= "1" then
		return false, "unsupported_version"
	end
	local body = string.sub(text, #Model.RECORD_PREFIX + 1)
	local values = {}
	if body ~= "" then
		for part in string.gmatch(body .. ",", "([^,]*),") do
			local item, n = string.match(part, "^([a-z0-9][a-z0-9_.%-]*)=(%d+)$")
			if item == nil then
				return false, "corrupt"
			end
			values[item] = tonumber(n)
		end
	end
	for item, n in values do
		local o = self.offers[item]
		if o then
			o.stock = math.clamp(n, 0, o.max)
		end
	end
	return true, nil
end

-- State -------------------------------------------------------------------------------------

do
	local ok, why = Model.check(CATALOG)
	assert(ok, TAG .. " bad CATALOG: " .. tostring(why))
	for _, o in CATALOG do
		assert(NAMES[o.item], TAG .. " no display name for " .. o.item)
	end
end

local store = core.persistence.vise_store(vise.storage, { prefix = "vd:" })
local STORAGE_DEALERS = "vd:dealers"

local dealers: { any } = {} -- { id, x, y, z, fixed, book, ped_spawned }
local prompts: { [string]: number } = {} -- dealer id -> prompt id
local shown: { [string]: string } = {} -- dealer id -> "side:item" of the offer its prompt shows
local shown_text: { [string]: string } = {} -- dealer id -> the text last given to its prompt
local pending_notices: { string } = {}

local function notify(text: string)
	table.insert(pending_notices, text)
end

local function name_of(item: string): string
	return NAMES[item] or item
end

local function find_dealer(id: string): any
	for _, d in dealers do
		if d.id == id then
			return d
		end
	end
	return nil
end

local save_errors: { [string]: string } = {}

local function report_save(key: string, ok: boolean, code: any, detail: any)
	if ok then
		if save_errors[key] then
			log("save of " .. key .. " works again")
		end
		save_errors[key] = nil
	elseif save_errors[key] ~= tostring(code) then
		save_errors[key] = tostring(code)
		log(string.format("save of %s failed: %s %s", key, tostring(code), tostring(detail or "")))
	end
end

local function save_stock(d: any)
	local ok, code, detail = store:write("stock:" .. d.id, Model.encode(d.book))
	report_save("stock:" .. d.id, ok, code, detail)
end

local function save_dealers()
	local list = {}
	for _, d in dealers do
		if not d.fixed then
			table.insert(list, { id = d.id, x = d.x, y = d.y, z = d.z })
		end
	end
	local called, result = pcall(vise.storage.set, STORAGE_DEALERS, list)
	report_save("dealers", called and result == true, if not called then "storage_error" elseif result ~= true then "storage_rejected" else nil,
		if not called then tostring(result) else nil)
end

local function finite(v: any): boolean
	return type(v) == "number" and v == v and v > -1e7 and v < 1e7
end

local function new_dealer(id: string, x: number, y: number, z: number, fixed: boolean): any
	local d = { id = id, x = x, y = y, z = z, fixed = fixed, book = Model.new(CATALOG), ped_spawned = false }
	local value, code, detail = store:read("stock:" .. id)
	if value ~= nil then
		local ok, why = Model.decode(d.book, value)
		if not ok then
			log("stock of dealer " .. id .. " not loaded (" .. tostring(why) .. "); starting full")
		end
	elseif code ~= nil and code ~= "not_found" then
		log(string.format("stock of dealer %s not loaded (%s %s); starting full", id, tostring(code), tostring(detail or "")))
	end
	table.insert(dealers, d)
	return d
end

for _, f in FIXED_DEALERS do
	new_dealer(f.id, f.x, f.y, f.z, true)
end
do
	local called, list = pcall(vise.storage.get, STORAGE_DEALERS)
	if not called then
		log("saved dealers not read: " .. tostring(list))
	elseif list ~= nil and type(list) ~= "table" then
		log("ignored saved dealer list (not a table)")
	elseif list ~= nil then
		for i, r in list do
			if type(r) == "table" and type(r.id) == "string" and string.match(r.id, "^d%d+$") and finite(r.x) and finite(r.y)
				and finite(r.z) and find_dealer(r.id) == nil and #dealers < CONFIG.max_dealers then
				new_dealer(r.id, r.x, r.y, r.z, false)
			else
				log("ignored saved dealer record " .. i .. " (malformed, duplicate or over the cap)")
			end
		end
	end
end

-- Offers on the counter: the trade sides in catalog order, buy before sell.
local SIDES: { { item: string, side: string } } = {}
for _, o in CATALOG do
	if o.buy then
		table.insert(SIDES, { item = o.item, side = "buy" })
	end
	if o.sell then
		table.insert(SIDES, { item = o.item, side = "sell" })
	end
end

local function offer_point(d: any, i: number): (number, number)
	local a = (i - 1) * 2 * math.pi / #SIDES
	return d.x + CONFIG.counter_radius * math.cos(a), d.y + CONFIG.counter_radius * math.sin(a)
end

-- The offer index nearest the player (x, y).
local function nearest_offer(d: any, x: number, y: number): number
	local best, best_d2 = 1, math.huge
	for i in SIDES do
		local ox, oy = offer_point(d, i)
		local d2 = (ox - x) ^ 2 + (oy - y) ^ 2
		if d2 < best_d2 then
			best, best_d2 = i, d2
		end
	end
	return best
end

local function offer_text(d: any, s: any): string
	local o = d.book.offers[s.item]
	local price = o[s.side]
	if s.side == "buy" then
		if o.stock <= 0 then
			return string.format("SOLD OUT %s", name_of(s.item))
		end
		return string.format("BUY %s - %d cash (%d left)", name_of(s.item), price, o.stock)
	end
	if o.stock >= o.max then
		return string.format("NOT BUYING %s", name_of(s.item))
	end
	return string.format("SELL %s - %d cash", name_of(s.item), price)
end

-- Trading through the inventory owner ----------------------------------------------------------
-- vanta_inventory:give / take answer on vanta_inventory:result with our `request`. VISE 0.4.0
-- delivers events synchronously across scripts (plugin.cpp Script::events_emit), so the answer
-- arrives inside our emit. A take answered later than that (not expected) is given back.

local request_n = 0
local awaiting: { [string]: boolean } = {}
local answers: { [string]: any } = {}

vise.events.on("vanta_inventory:result", function(payload)
	if type(payload) ~= "table" or type(payload.request) ~= "string" or string.sub(payload.request, 1, 12) ~= "vanta-dealer" then
		return
	end
	if awaiting[payload.request] then
		answers[payload.request] = payload
	elseif payload.op == "take" and payload.ok == true and type(payload.item) == "string" and count_ok(payload.count) then
		log(string.format("late take of %s x%d (%s) given back", payload.item, payload.count, payload.request))
		pcall(vise.events.emit, "vanta_inventory:give", { item = payload.item, count = payload.count, request = "vanta-dealer:late" })
	end
end)

-- One give or take; returns ok and the owner's code (no_answer if nobody answered).
local function inventory_op(op: string, item: string, count: number): (boolean, string?)
	request_n += 1
	local req = "vanta-dealer:" .. request_n
	awaiting[req] = true
	local sent, err = pcall(vise.events.emit, "vanta_inventory:" .. op, { item = item, count = count, request = req })
	awaiting[req] = nil
	local answer = answers[req]
	answers[req] = nil
	if not sent then
		return false, "emit_failed: " .. tostring(err)
	end
	if answer == nil then
		return false, "no_answer"
	end
	return answer.ok == true, answer.code
end

-- One trade, all or nothing: the first move, then the second; if the owner refuses the second,
-- the first is given back (it fits unless something else changed the inventory in between, which
-- is logged as REFUND FAILED). If the second gets no answer at all, its outcome is unknown, so
-- nothing is given back (a refund could duplicate) and the trade is logged as UNKNOWN.
local function trade(d: any, side: string, item: string, count: number): (boolean, string)
	local total, why = d.book:quote(side, item, count)
	if total == nil then
		return false, tostring(why)
	end
	local first_item, first_count, second_item, second_count
	if side == "buy" then
		first_item, first_count, second_item, second_count = MONEY, total, item, count
	else
		first_item, first_count, second_item, second_count = item, count, MONEY, total
	end
	local ok, code = inventory_op("take", first_item, first_count)
	if not ok then
		return false, "take " .. first_item .. ": " .. tostring(code)
	end
	local ok2, code2 = inventory_op("give", second_item, second_count)
	if not ok2 and (code2 == "no_answer" or string.sub(tostring(code2), 1, 11) == "emit_failed") then
		log(string.format("TRADE UNKNOWN: %s x%d taken, give of %s x%d not answered (%s); no refund", first_item, first_count,
			second_item, second_count, tostring(code2)))
		return false, "give " .. second_item .. ": " .. tostring(code2) .. " (unknown)"
	end
	if not ok2 then
		local back, code3 = inventory_op("give", first_item, first_count)
		if not back then
			log(string.format("REFUND FAILED: %s x%d not given back (%s)", first_item, first_count, tostring(code3)))
		end
		return false, "give " .. second_item .. ": " .. tostring(code2) .. (if back then " (refunded)" else " (refund failed)")
	end
	d.book:commit(side, item, count)
	save_stock(d)
	return true, tostring(total)
end

local function press_offer(d: any, s: any)
	local item, side = s.item, s.side
	local ok, info = trade(d, side, item, 1)
	local name = name_of(item)
	if ok then
		log(string.format("dealer %s: %s 1 %s for %s cash (stock %d)", d.id, if side == "buy" then "sold" else "bought", item, info,
			d.book.offers[item].stock))
		notify(if side == "buy" then string.format("Bought %s for %s cash.", name, info) else string.format("Sold %s for %s cash.", name, info))
		pcall(vise.events.emit, "vanta_dealer:trade", { dealer = d.id, side = side, item = item, count = 1, price = tonumber(info) })
		return
	end
	log(string.format("dealer %s: %s %s refused: %s", d.id, side, item, info))
	local o = d.book.offers[item]
	if string.find(info, "no_answer", 1, true) or string.find(info, "emit_failed", 1, true) then
		notify("Trading is unavailable (no inventory).")
	elseif info == "no_stock" then
		notify("Sold out.")
	elseif info == "dealer_full" then
		notify("The dealer won't take more " .. name .. ".")
	elseif side == "buy" and string.find(info, "take cash", 1, true) then
		notify(string.format("You need %d cash.", o.buy))
	elseif side == "sell" and string.find(info, "take " .. item, 1, true) then
		notify("You have no " .. name .. ".")
	else
		notify("No room in your inventory.")
	end
end

-- Dealer ped (CONFIG.spawn_peds) -------------------------------------------------------------

-- VISE 0.4.0 returns 1 when the game queued the spawn and 0 when it did not, never a handle,
-- so the ped can't be found, moved or deleted by this script. A dealer gets one queued spawn
-- per script load; a 0 is retried a few times; an error stops all spawns (the native disables
-- itself after a fault until the game restarts).
local ped_state = { waited = 0, disabled = false, model_ok = nil :: boolean? }

local function ped_model_valid(): boolean
	if ped_state.model_ok == nil then
		local m = CONFIG.ped_model
		ped_state.model_ok = type(m) == "string" and string.match(m, "^0x%x+$") ~= nil and string.match(m, "^0x0*$") == nil
			and #m <= 18
		if not ped_state.model_ok then
			log("spawn_peds is on but ped_model is not a 64-bit hex hash (\"0x...\"); no dealer peds")
		end
	end
	return ped_state.model_ok :: boolean
end

-- One spawn try for the first dealer that needs one; at most one call per tick.
local function spawn_step(seconds: number, px: number?, py: number?, pz: number?)
	if not CONFIG.spawn_peds or ped_state.disabled then
		return
	end
	if px == nil or py == nil or pz == nil then
		ped_state.waited = 0
		return
	end
	ped_state.waited += seconds
	if ped_state.waited < CONFIG.ped_start_delay or not ped_model_valid() then
		return
	end
	for _, d in dealers do
		local near = math.sqrt((d.x - px) ^ 2 + (d.y - py) ^ 2 + (d.z - pz) ^ 2) <= CONFIG.ped_spawn_range
		if near and not d.ped_spawned and (d.ped_tries or 0) <= CONFIG.ped_retries and (d.ped_next or 0) <= ped_state.waited then
			d.ped_tries = (d.ped_tries or 0) + 1
			local ok, result = pcall(vise.native.call, "VISE::_CREATE_PED", "u64,v3,f32->i32", CONFIG.ped_model, d.x, d.y, d.z, 0.0)
			if not ok then
				ped_state.disabled = true
				log("dealer " .. d.id .. ": ped spawn failed, no more spawns this load: " .. tostring(result))
			elseif result == 1 then
				d.ped_spawned = true
				log(string.format("dealer %s: ped spawn queued at %.2f %.2f %.2f (no handle; check in game)", d.id, d.x, d.y, d.z))
			else
				d.ped_next = ped_state.waited + CONFIG.ped_retry_seconds
				log(string.format("dealer %s: ped spawn not queued (%s), try %d of %d", d.id, tostring(result), d.ped_tries,
					CONFIG.ped_retries + 1))
			end
			return
		end
	end
end

-- Tick ----------------------------------------------------------------------------------------

local reported_errors: { [string]: boolean } = {}

local function report_once(where: string, err: any)
	local text = where .. ": " .. tostring(err)
	if not reported_errors[text] then
		reported_errors[text] = true
		log("error in " .. text)
	end
end

local function call(name: string, sig: string, ...: any): (boolean, ...any)
	return pcall(vise.native.call, name, sig, ...)
end

local function read_position(): (number?, number?, number?)
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not vise.native.handle_valid(ped) then
		return nil, nil, nil
	end
	local ok_pos, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok_pos or not finite(x) or not finite(y) or not finite(z) then
		return nil, nil, nil
	end
	return x, y, z
end

local function forget_prompt(d: any)
	local pid = prompts[d.id]
	if Prompt and pid then
		pcall(Prompt.remove, pid)
	end
	prompts[d.id] = nil
	shown[d.id] = nil
	shown_text[d.id] = nil
end

local prompt_errors: { [string]: string } = {}
local position_ok = true

local function scan(): (number?, number?, number?)
	local x, y, z = read_position()
	if x == nil then
		if position_ok then
			position_ok = false
			log("player position unavailable; prompts paused")
			for _, d in dealers do
				forget_prompt(d)
			end
		end
		return nil, nil, nil
	end
	if not position_ok then
		position_ok = true
		log("player position available again")
	end
	if not Prompt then
		return x, y, z
	end
	for _, d in dealers do
		local dist = math.sqrt((d.x - x) ^ 2 + (d.y - y) ^ 2 + (d.z - (z :: number)) ^ 2)
		local pid = prompts[d.id]
		if pid and not Prompt.exists(pid) then
			forget_prompt(d)
			pid = nil
		end
		if dist > CONFIG.dealer_release or (pid == nil and dist > CONFIG.dealer_range) then
			if pid then
				forget_prompt(d)
			end
		else
			local i = nearest_offer(d, x :: number, y :: number)
			local s = SIDES[i]
			local key = s.side .. ":" .. s.item
			local ox, oy = offer_point(d, i)
			if pid and shown[d.id] ~= key then
				forget_prompt(d) -- a prompt stays where it was made: a new offer needs a new one
				pid = nil
			end
			if pid == nil then
				local text = offer_text(d, s)
				local id, why = Prompt.at(ox, oy, d.z, text)
				if id then
					prompts[d.id], shown[d.id], shown_text[d.id] = id, key, text
					prompt_errors[d.id] = nil
				elseif prompt_errors[d.id] ~= tostring(why) then
					prompt_errors[d.id] = tostring(why)
					log("prompt for dealer " .. d.id .. " not shown: " .. tostring(why))
				end
			else
				local text = offer_text(d, s)
				if shown_text[d.id] ~= text then
					local called, done = pcall(Prompt.set_text, pid, text)
					if called and done then
						shown_text[d.id] = text
					end
				end
			end
		end
	end
	return x, y, z
end

local function place_or_remove()
	local x, y, z = read_position()
	if x == nil then
		log("place refused: player position unknown")
		notify("Position unknown; try again.")
		return
	end
	for i, d in dealers do
		if not d.fixed and math.sqrt((d.x - x) ^ 2 + (d.y - y) ^ 2) <= 5 then
			forget_prompt(d)
			table.remove(dealers, i)
			pcall(store.delete, store, "stock:" .. d.id)
			save_dealers()
			log("dealer " .. d.id .. " removed")
			notify("Test dealer removed.")
			return
		end
	end
	if #dealers >= CONFIG.max_dealers then
		log("place refused: " .. #dealers .. " dealers already")
		notify("Too many dealers.")
		return
	end
	local n = 0
	for _, d in dealers do
		n = math.max(n, tonumber(string.match(d.id, "^d(%d+)$")) or 0)
	end
	local id = "d" .. (n + 1)
	pcall(store.delete, store, "stock:" .. id) -- an old record must not carry over
	local d = new_dealer(id, x :: number, y :: number, z :: number, false)
	save_dealers()
	save_stock(d)
	log(string.format("dealer %s placed at %.2f %.2f %.2f", d.id, d.x, d.y, d.z))
	notify("Test dealer placed. Walk around it to see its offers.")
end

local scan_timer = 0
local scan_elapsed = 0
local restore_requested = false

vise.events.on("vise.mods.restore_all", function()
	restore_requested = true
end)

local function step(dt: number)
	local seconds = math.clamp(if type(dt) == "number" and dt == dt then dt else 0, 0, 1)
	if restore_requested then
		restore_requested = false
		for _, d in dealers do
			forget_prompt(d)
		end
		log("restore_all: prompts removed" .. (if CONFIG.spawn_peds then "; spawned peds can't be removed (no handle)" else ""))
	end
	for _, d in dealers do
		if d.book:restock(seconds, CONFIG.restock_seconds) then
			save_stock(d)
		end
	end
	scan_timer -= seconds
	scan_elapsed += seconds
	if scan_timer <= 0 then
		scan_timer = CONFIG.scan_interval
		local px, py, pz = scan()
		spawn_step(scan_elapsed, px, py, pz)
		scan_elapsed = 0
	end
	local dealer_key = CONFIG.dealer_key
	if dealer_key and vise.input.just_pressed(dealer_key) and not vise.input.is_down("SHIFT") then
		place_or_remove()
		scan_timer = 0
	end
	if dealer_key and vise.input.just_pressed(dealer_key) and vise.input.is_down("SHIFT") then
		local ok, code = inventory_op("give", MONEY, CONFIG.test_cash)
		log(string.format("TEST give %d cash: %s", CONFIG.test_cash, if ok then "ok" else tostring(code)))
	end
	if Prompt then
		for _, d in table.clone(dealers) do
			local pid = prompts[d.id]
			if pid and Prompt.pressed(pid) then
				local key = shown[d.id]
				for _, s in SIDES do
					if s.side .. ":" .. s.item == key then
						press_offer(d, s)
						if prompts[d.id] == pid then
							local text = offer_text(d, s)
							local called, done = pcall(Prompt.set_text, pid, text)
							if called and done then
								shown_text[d.id] = text
							end
						end
						break
					end
				end
			end
		end
	end
end

vise.on_tick(function(dt: number)
	local ok, err = pcall(step, dt)
	if not ok then
		report_once("tick", err)
	end
	if #pending_notices > 0 then
		local notices = pending_notices
		pending_notices = {}
		for _, text in notices do
			log("notice: " .. text)
		end
	end
end)

vise.on_unload(function(reason: string)
	if Prompt and reason ~= "shutdown" then
		pcall(Prompt.remove_all)
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (%d dealers, %d offers, prompts %s, peds %s)", VERSION, #dealers, #SIDES,
	if Prompt then "on" else "off", if CONFIG.spawn_peds then "on" else "off"))

-- For the offline tests (VISE ignores what a script returns).
return {
	VERSION = VERSION,
	CONFIG = CONFIG,
	CATALOG = CATALOG,
	Model = Model,
	SIDES = SIDES,
	dealers = function()
		return dealers
	end,
	prompts = prompts,
	shown = shown,
	offer_point = offer_point,
	trade = trade,
	ped_state = ped_state,
}
