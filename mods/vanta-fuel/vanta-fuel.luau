-- Vanta Fuel — v0.1.0 (T-501)
-- Fuel and engine wear for the car the player drives. Fuel drains while the engine runs (more
-- with speed); an empty tank or a worn-out engine stops the engine and keeps it off. Refuel with a
-- jerry can (vanta-inventory item) or at a fuel point; repair the engine with a repair kit.
--
-- Keys (top row, checked against docs/MODDING-NOTES.md §5b: 3 and 0 are free there; no F-keys):
--   3          fuel and engine status of your car (a notice)
--   0          place a test fuel point where you stand, or remove the one within 5 m
--   Shift+3    TEST: drain your car to 1 litre (to reach "empty" without a long drive)
--   Shift+0    TEST: ask vanta-inventory for one jerry can and one repair kit
-- On foot next to the car you last drove, and at a fuel point, the game's interaction prompt
-- offers the actions (VISE prompt_helpers). No ui_kit (T-402), no vise-menu page: a second
-- menu_bridge in this script would overwrite the menu file that vanta_console writes for
-- vehicle-access (one file, last writer wins).
--
-- Natives (README "Natives used"): only inside vise.on_tick, each in pcall. The fuel, wear and
-- rules below (Model) call no native and are tested offline (tests/vanta-fuel).
--
-- Needs VISE 0.4.0 and scripts\lib\prompt_helpers.luau (VISE). Talks to vanta-inventory through
-- vise.events only.

local VERSION = "0.1.0"
local TAG = "[vanta-fuel]"

-- Settings. Risky features: none on by default beyond stopping the engine of a car the player
-- drives when its tank is empty (the purpose of the mod). Engine health is written only by a
-- repair, and only the value 1.0 (L-021).
local CONFIG = {
	capacity = 50, -- litres per vehicle
	start_min = 0.35, -- a car seen for the first time has 35..90 % of a tank (from its handle)
	start_max = 0.90,
	idle_lps = 0.002, -- litres per second with the engine running and the car still
	speed_lps = 0.0016, -- extra litres per second per m/s of speed (20 m/s: ~2 L/min)
	burn_multiplier = 1.0,
	wear_per_km = 0.02, -- engine wear per km driven (50 km to worn out)
	fast_speed = 35, -- m/s (~126 km/h): above it wear counts double
	fast_wear_factor = 2.0,
	wear_fuel_penalty = 0.5, -- a worn-out engine burns up to 50 % more
	max_speed = 120, -- m/s: readings above are ignored as glitches
	jerry_can_litres = 10,
	scan_interval = 0.25, -- seconds between vehicle reads
	health_interval = 2.0, -- seconds between engine-health reads while driving
	cut_interval = 0.1, -- seconds between engine-off calls while a car must stay off
	-- How an empty car is stopped: "engine_off" = SET_VEHICLE_ENGINE_ON(veh, false, true, true)
	-- whenever the engine reads as running (static evidence only: check step in T-501.md);
	-- "hotwire" = SET_VEHICLE_NEEDS_TO_BE_HOTWIRED(veh, true), runtime-confirmed to disable
	-- the throttle (L-008), restored with false.
	stop_method = "engine_off",
	prompt_range = 3.0, -- metres from the car or the fuel point: the prompt appears
	prompt_release = 5.0, -- metres: the prompt goes away
	station_car_range = 10.0, -- metres from a fuel point to the car it fills
	station_remove_range = 5.0,
	max_stations = 16,
	max_vehicles = 48, -- cars remembered this session (oldest forgotten first)
	result_timeout = 3.0, -- seconds to wait for vanta-inventory's answer
	jerry_item = "jerry_can",
	kit_item = "repair_kit",
	repair_below = 0.98, -- the repair prompt shows when the condition is below this
	status_key = 0x33, -- 3
	station_key = 0x30, -- 0
}

-- Fuel points that always exist: { id = "f1", x = .., y = .., z = .. }. No coordinates are
-- known yet; place test points with key 0 and copy them from the log.
local FIXED_STATIONS = {}

---------------------------------------------------------------------------------------------
-- Model: pure Luau, no natives. One record per vehicle: fuel (litres), wear (0..1), the last
-- engine-health read (0..1 or nil).
---------------------------------------------------------------------------------------------

local Model = {}

local function clamp(v: number, lo: number, hi: number): number
	return if v < lo then lo elseif v > hi then hi else v
end

-- A number in [0, 1) from a string, the same for the same string (FNV-1a, 24 bits kept).
function Model.hash01(key: string): number
	local h = 2166136261
	for i = 1, #key do
		h = bit32.bxor(h, string.byte(key, i))
		h = (h * 16777619) % 4294967296
	end
	return (h % 16777216) / 16777216
end

function Model.new_vehicle(cfg: any, key: string): any
	local frac = cfg.start_min + (cfg.start_max - cfg.start_min) * Model.hash01(key)
	return { fuel = cfg.capacity * frac, capacity = cfg.capacity, wear = 0.0, health = nil, km = 0.0 }
end

function Model.fuel_pct(v: any): number
	return clamp(v.fuel / v.capacity, 0, 1) * 100
end

-- Condition shown to the player: the worse of our wear and the game's own engine health.
function Model.condition(v: any): number
	local c = 1 - v.wear
	if type(v.health) == "number" then
		c = math.min(c, clamp(v.health, 0, 1))
	end
	return clamp(c, 0, 1)
end

function Model.can_run(v: any): boolean
	return v.fuel > 0 and v.wear < 1
end

-- Why a car may not run: nil, "empty" or "worn".
function Model.stop_reason(v: any): string?
	if v.fuel <= 0 then
		return "empty"
	elseif v.wear >= 1 then
		return "worn"
	end
	return nil
end

-- Litres per second at this speed with the engine running.
function Model.burn_rate(cfg: any, v: any, speed: number): number
	local s = clamp(speed, 0, cfg.max_speed)
	return (cfg.idle_lps + cfg.speed_lps * s) * cfg.burn_multiplier * (1 + cfg.wear_fuel_penalty * v.wear)
end

-- Advances one vehicle by dt seconds. Returns litres burned and wear added. A stopped engine
-- burns nothing; wear follows distance only while the engine runs.
function Model.step(cfg: any, v: any, dt: number, speed: number, running: boolean): (number, number)
	if not running or dt <= 0 then
		return 0, 0
	end
	if speed ~= speed or speed < 0 or speed > cfg.max_speed then
		speed = 0
	end
	local burned = math.min(v.fuel, Model.burn_rate(cfg, v, speed) * dt)
	v.fuel -= burned
	if v.fuel < 1e-6 then
		v.fuel = 0
	end
	local km = speed * dt / 1000
	v.km += km
	local factor = if speed > cfg.fast_speed then cfg.fast_wear_factor else 1
	local before = v.wear
	v.wear = math.min(1, v.wear + cfg.wear_per_km * km * factor)
	return burned, v.wear - before
end

-- Adds fuel up to the capacity; returns the litres that went in.
function Model.add_fuel(v: any, litres: number): number
	if type(litres) ~= "number" or litres ~= litres or litres <= 0 then
		return 0
	end
	local added = math.min(litres, v.capacity - v.fuel)
	v.fuel += added
	return added
end

function Model.repair(v: any)
	v.wear = 0
end

-- Warning level of a fuel percentage: 0 ok, 1 low (<= 25 %), 2 very low (<= 10 %), 3 empty.
function Model.fuel_level(pct: number): number
	if pct <= 0 then
		return 3
	elseif pct <= 10 then
		return 2
	elseif pct <= 25 then
		return 1
	end
	return 0
end

-- Warning level of a condition: 0 ok, 1 worn (<= 50 %), 2 failing (<= 25 %), 3 dead (0).
function Model.condition_level(c: number): number
	if c <= 0 then
		return 3
	elseif c <= 0.25 then
		return 2
	elseif c <= 0.5 then
		return 1
	end
	return 0
end

-- Distance between two points.
function Model.distance(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = ax - bx, ay - by, az - bz
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- Station list as stored: array of { id, x, y, z } with finite numbers; bad entries dropped.
function Model.parse_stations(raw: any, max: number): { any }
	local out = {}
	if type(raw) ~= "table" then
		return out
	end
	local seen = {}
	for _, s in ipairs(raw) do
		if #out >= max then
			break
		end
		if type(s) == "table" and type(s.id) == "string" and string.match(s.id, "^t%d+$") and not seen[s.id] then
			local ok = true
			for _, k in { "x", "y", "z" } do
				local n = s[k]
				if type(n) ~= "number" or n ~= n or math.abs(n) > 100000 then
					ok = false
				end
			end
			if ok then
				seen[s.id] = true
				table.insert(out, { id = s.id, x = s.x, y = s.y, z = s.z })
			end
		end
	end
	return out
end

-- Next free test station id ("t1", "t2", ...).
function Model.next_station_id(list: { any }): string
	local n = 0
	for _, s in list do
		n = math.max(n, tonumber(string.match(s.id, "^t(%d+)$")) or 0)
	end
	return "t" .. (n + 1)
end

---------------------------------------------------------------------------------------------
-- Script
---------------------------------------------------------------------------------------------

local function log(msg: string)
	vise.log(TAG .. " " .. msg)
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

-- Native helpers (tick only) -------------------------------------------------------------------

local function call(name: string, sig: string, ...): (boolean, ...any)
	return pcall(vise.native.call, name, sig, ...)
end

local function finite(n: any): boolean
	return type(n) == "number" and n == n and math.abs(n) < 1000000
end

local function valid_handle(h: any): boolean
	return type(h) == "string" and vise.native.handle_valid(h)
end

local function exists(h: any): boolean
	if not valid_handle(h) then
		return false
	end
	local ok, e = call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
	return ok and e == true
end

local function coords(h: string): (number?, number?, number?)
	local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
	if not ok or not (finite(x) and finite(y) and finite(z)) or (x == 0 and y == 0 and z == 0) then
		return nil, nil, nil
	end
	return x, y, z
end

-- State ----------------------------------------------------------------------------------------

local vehicles: { [string]: any } = {} -- handle -> record (model fields + label, seen, flags)
local vehicle_count = 0
local clock = 0.0
local current: string? = nil -- the car the player drives now
local last_car: string? = nil -- the car the player drove last (for on-foot prompts)
local counts: { [string]: number }? = nil -- player item counts from vanta_inventory:state
local pending: { [string]: any } = {} -- request id -> { kind, veh, at }
local expired: { [string]: any } = {} -- timed-out requests: a late "ok" take is given back
local next_request = 0
local inbox: { any } = {} -- event payloads handled on the next tick
local deferred: { any } = {} -- { at, fn } run on a later tick
local restore_requested = false
local queried = false

local stations: { any } = {}
for _, s in FIXED_STATIONS do
	table.insert(stations, { id = s.id, x = s.x, y = s.y, z = s.z, fixed = true })
end
for _, s in Model.parse_stations(vise.storage.get("stations"), CONFIG.max_stations) do
	table.insert(stations, s)
end

local function save_stations()
	local list = {}
	for _, s in stations do
		if not s.fixed then
			table.insert(list, { id = s.id, x = s.x, y = s.y, z = s.z })
		end
	end
	local ok, res = pcall(vise.storage.set, "stations", list)
	if not ok or res ~= true then
		log("could not save the fuel points: " .. tostring(res))
		notify("Fuel points not saved; see the log.")
	end
end

local function describe(v: any): string
	local health = if type(v.health) == "number" then string.format("%.2f", v.health) else "?"
	return string.format("%s fuel=%.1f/%d (%.0f%%) wear=%.3f engine_read=%s cond=%.2f", v.label, v.fuel,
		v.capacity, Model.fuel_pct(v), v.wear, health, Model.condition(v))
end

local function track(h: string): any
	local v = vehicles[h]
	if v == nil then
		-- Forget the car seen longest ago when the table is full (never the current one).
		local n, oldest, oldest_seen = 0, nil, math.huge
		for k, r in vehicles do
			n += 1
			if k ~= current and k ~= last_car and not r.stopped and not r.hotwired and r.seen < oldest_seen then
				oldest, oldest_seen = k, r.seen
			end
		end
		if n >= CONFIG.max_vehicles and oldest then
			log("forgot " .. vehicles[oldest].label)
			vehicles[oldest] = nil
		end
		vehicle_count += 1
		v = Model.new_vehicle(CONFIG, h)
		v.label = "v" .. vehicle_count
		v.fuel_level = Model.fuel_level(Model.fuel_pct(v))
		v.cond_level = 0
		v.cuts = 0
		v.stopped = false -- we are holding its engine off
		v.hotwired = false
		v.stop_logged = false
		v.suspended = false -- restore_all released it: not stopped again until refuel/repair
		vehicles[h] = v
		log("new " .. describe(v))
	end
	v.seen = clock
	return v
end

-- Requests to vanta-inventory ------------------------------------------------------------------

local function request(op: string, item: string, kind: string, veh: string?): boolean
	next_request += 1
	local id = "vanta-fuel:" .. next_request
	local payload: any = { item = item, count = 1, request = id }
	pending[id] = { kind = kind, veh = veh, at = clock, item = item, op = op }
	local ok, delivered = pcall(vise.events.emit, "vanta_inventory:" .. op, payload)
	if not ok or delivered == 0 then
		pending[id] = nil
		log(string.format("%s %s not delivered (%s)", op, item, if ok then "no vanta-inventory listening" else tostring(delivered)))
		if kind == "refund" then
			notify("Could not return the " .. item .. ": Vanta Inventory is not running.")
		else
			notify("Vanta Inventory is not running.")
		end
		return false
	end
	log(string.format("asked vanta-inventory: %s %s (%s)", op, item, id))
	return true
end

local function refund(item: string, why: string)
	log("refund " .. item .. ": " .. why)
	request("give", item, "refund", nil)
end

vise.events.on("vanta_inventory:result", function(res)
	if type(res) == "table" and type(res.request) == "string" and (pending[res.request] or expired[res.request]) then
		table.insert(inbox, { type = "result", res = res })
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

vise.events.on("vanta_inventory:item_consumed", function(ev)
	if type(ev) == "table" and (ev.inventory == nil or ev.inventory == "player")
		and (ev.item == CONFIG.jerry_item or ev.item == CONFIG.kit_item) then
		table.insert(inbox, { type = "consumed", item = ev.item })
	end
end)

vise.events.on("vise.mods.restore_all", function()
	restore_requested = true
end)

-- Engine control (tick only) -------------------------------------------------------------------

local function stop_engine(h: string, v: any)
	if CONFIG.stop_method == "hotwire" then
		if not v.hotwired then
			local ok, err = call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", h, true)
			v.hotwired = ok
			log(string.format("STOP %s hotwire true: %s", v.label, if ok then "returned" else tostring(err)))
		end
		v.stopped = true
		return
	end
	local ok, err = call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", h, false, true, true)
	v.cuts += 1
	v.stopped = true
	if not ok then
		log(string.format("STOP %s engine-off call failed: %s", v.label, tostring(err)))
	elseif v.cuts == 1 or v.cuts % 50 == 0 then
		log(string.format("STOP %s engine-off call #%d (engine read as running)", v.label, v.cuts))
	end
end

-- Lets the engine start again: undoes what stop_engine set. Static evidence only for the
-- engine_off path: (false, true, false) keeps the engine off but clears the third flag.
local function release_engine(h: string, v: any, why: string)
	if not v.stopped and not v.hotwired then
		return
	end
	if v.hotwired then
		local ok = call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", h, false)
		v.hotwired = not ok
	end
	if CONFIG.stop_method ~= "hotwire" then
		call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", h, false, true, false)
	end
	v.stopped = false
	v.stop_logged = false
	log(string.format("RELEASE %s (%s) after %d engine-off calls", v.label, why, v.cuts))
	v.cuts = 0
end

local function release_all(why: string, suspend: boolean?)
	for h, v in vehicles do
		if (v.stopped or v.hotwired) and exists(h) then
			release_engine(h, v, why)
			if suspend then
				v.suspended = true -- not stopped again until refuelled or repaired
			end
		end
	end
end

-- Engine health: read only (L-020 open), written only by a repair, value 1.0 (L-021).
local function read_health(h: string, v: any)
	local ok, e = call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", h)
	if ok and finite(e) then
		if v.health == nil or math.abs(e - v.health) >= 0.05 then
			log(string.format("ENGINE HEALTH %s read %s -> %.2f", v.label, if v.health then string.format("%.2f", v.health) else "-", e))
		end
		v.health = e
	end
end

local function defer(delay: number, fn: () -> ())
	table.insert(deferred, { at = clock + delay, fn = fn })
end

local function apply_repair(h: string, v: any)
	local before = Model.condition(v)
	Model.repair(v)
	v.suspended = false
	local ok, err = call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", h, 1.0)
	log(string.format("REPAIR %s wear -> 0, condition %.2f; engine health write 1.0 %s", v.label, before,
		if ok then "returned" else "failed: " .. tostring(err)))
	-- Setters land a tick late (L-007): read back later and log both numbers (L-020/T-205).
	defer(0.25, function()
		if exists(h) then
			local was = v.health
			v.health = nil
			read_health(h, v)
			log(string.format("REPAIR READBACK %s wrote 1.00 read %s (before %s)", v.label,
				if v.health then string.format("%.2f", v.health) else "error", if was then string.format("%.2f", was) else "-"))
		end
		v.cond_level = Model.condition_level(Model.condition(v))
		if Model.can_run(v) then
			release_engine(h, v, "repaired")
		end
		if type(v.health) == "number" and v.health < 0.99 then
			notify(string.format("Engine repaired, but the game reads %.0f%%.", v.health * 100))
		else
			notify(string.format("Engine repaired: condition %.0f%%.", Model.condition(v) * 100))
		end
	end)
end

local function apply_fuel(h: string, v: any, litres: number, source: string): number
	local before = v.fuel
	local added = Model.add_fuel(v, litres)
	v.suspended = false
	v.fuel_level = Model.fuel_level(Model.fuel_pct(v))
	log(string.format("REFUEL %s %s +%.1f L: %.1f -> %.1f", v.label, source, added, before, v.fuel))
	if Model.can_run(v) and exists(h) then
		release_engine(h, v, "refuelled")
	end
	notify(string.format("Refuelled %.0f L: tank %.0f%%.", added, Model.fuel_pct(v)))
	return added
end

-- Warnings while driving ----------------------------------------------------------------------

local FUEL_TEXT = { [1] = "Fuel low: %d%%.", [2] = "Fuel very low: %d%%.", [3] = "Out of fuel: the engine stopped." }
local COND_TEXT = { [1] = "Engine worn: %d%%.", [2] = "Engine failing: %d%%. Use a repair kit.",
	[3] = "Engine worn out: it stopped. Use a repair kit." }

local function warn(v: any)
	local pct = Model.fuel_pct(v)
	local fl = Model.fuel_level(pct)
	if fl > v.fuel_level then
		log(string.format("FUEL LEVEL %s %d -> %d (%.1f L)", v.label, v.fuel_level, fl, v.fuel))
		notify(string.format(FUEL_TEXT[fl], math.floor(pct + 0.5)))
	end
	v.fuel_level = fl
	local c = Model.condition(v)
	local cl = Model.condition_level(c)
	if v.wear >= 1 then
		cl = 3 -- our wear: the mod stops the engine
	elseif cl == 3 then
		cl = 2 -- the game's own damage: the mod stopped nothing
	end
	if cl > v.cond_level then
		log(string.format("CONDITION %s level %d -> %d (%s)", v.label, v.cond_level, cl, describe(v)))
		notify(string.format(COND_TEXT[cl], math.floor(c * 100 + 0.5)))
	end
	v.cond_level = cl
end

local function status_text(v: any): string
	local reason = Model.stop_reason(v)
	return string.format("%s: fuel %.0f%% (%.1f L) | engine %.0f%%%s", if v == vehicles[current or ""] then "Your car" else "Last car",
		Model.fuel_pct(v), v.fuel, Model.condition(v) * 100,
		if reason == "empty" then " | EMPTY" elseif reason == "worn" then " | WORN OUT" else "")
end

-- Prompts --------------------------------------------------------------------------------------

local prompts: { [string]: number } = {} -- "jerry", "kit", "station:<id>" -> prompt id
local prompt_errors: { [string]: string } = {}
-- Texts shown, so set_text runs only on a change.
local prompt_texts: { [string]: string } = {}

local function drop_prompt(key: string)
	local id = prompts[key]
	if id and Prompt then
		pcall(Prompt.remove, id)
	end
	prompts[key] = nil
	prompt_texts[key] = nil
end

local function drop_all_prompts()
	for key in table.clone(prompts) do
		drop_prompt(key)
	end
end

local function have(item: string): number?
	if counts == nil then
		return nil -- unknown: show the prompt, vanta-inventory answers
	end
	return (counts :: { [string]: number })[item] or 0
end

local function count_text(item: string): string
	local n = have(item)
	return if n == nil then "" else string.format(" x%d", n)
end

-- Shows, updates or removes one prompt. `want` = text to show (nil = no prompt).
local function sync_prompt(key: string, want: string?, x: number, y: number, z: number, d: number)
	if not Prompt then
		return
	end
	local id = prompts[key]
	if id and not Prompt.exists(id) then
		drop_prompt(key) -- the game dropped it (a save load)
		id = nil
	end
	if want == nil or d > CONFIG.prompt_release then
		if id then
			drop_prompt(key)
		end
		return
	end
	if id == nil then
		if d <= CONFIG.prompt_range then
			local made, why = Prompt.at(x, y, z, want)
			if made then
				prompts[key] = made
				prompt_errors[key] = nil
				log(string.format("prompt %s shown: %s%s", key, want, if why then " (" .. why .. ")" else ""))
			elseif prompt_errors[key] ~= why then
				prompt_errors[key] = why
				log("prompt " .. key .. " not shown: " .. tostring(why))
			end
		end
	end
end

local function show(key: string, want: string?, x: number, y: number, z: number, d: number)
	sync_prompt(key, want, x, y, z, d)
	local id = prompts[key]
	if id and want and prompt_texts[key] ~= want then
		if prompt_texts[key] ~= nil then
			pcall(Prompt.set_text, id, want)
		end
		prompt_texts[key] = want
	elseif id == nil then
		prompt_texts[key] = nil
	end
end

-- Player actions -------------------------------------------------------------------------------

-- True while a request of this kind waits for its answer (a second press is ignored).
local function in_flight(kind: string): boolean
	for _, req in pending do
		if req.kind == kind then
			return true
		end
	end
	return false
end

local function press_jerry(h: string, v: any)
	if in_flight("jerry") then
		return
	end
	if v.fuel >= v.capacity - 0.5 then
		notify("The tank is full.")
		return
	end
	if have(CONFIG.jerry_item) == 0 then
		notify("You have no jerry can.")
		return
	end
	request("take", CONFIG.jerry_item, "jerry", h)
end

local function press_kit(h: string, v: any)
	if in_flight("kit") then
		return
	end
	if Model.condition(v) >= CONFIG.repair_below and v.wear <= 0 then
		notify("The engine needs no repair.")
		return
	end
	if have(CONFIG.kit_item) == 0 then
		notify("You have no repair kit.")
		return
	end
	request("take", CONFIG.kit_item, "kit", h)
end

local function press_station(s: any, ped_x: number, ped_y: number, ped_z: number)
	local h = last_car
	if h == nil or vehicles[h] == nil or not exists(h) then
		notify("Bring a car to the fuel point.")
		return
	end
	local x, y, z = coords(h)
	if x == nil or Model.distance(x, y :: number, z :: number, s.x, s.y, s.z) > CONFIG.station_car_range then
		notify(string.format("Park your car within %.0f m of the fuel point.", CONFIG.station_car_range))
		return
	end
	local v = vehicles[h]
	if v.fuel >= v.capacity - 0.5 then
		notify("The tank is full.")
		return
	end
	apply_fuel(h, v, v.capacity, "station " .. s.id)
end

local function place_or_remove_station(px: number, py: number, pz: number)
	local best, best_d = nil, math.huge
	for i, s in stations do
		local d = Model.distance(px, py, pz, s.x, s.y, s.z)
		if d < best_d then
			best, best_d = i, d
		end
	end
	if best and best_d <= CONFIG.station_remove_range then
		local s = stations[best]
		if s.fixed then
			notify("This fuel point is fixed; it cannot be removed.")
			return
		end
		drop_prompt("station:" .. s.id)
		table.remove(stations, best)
		log(string.format("STATION %s removed (%.1f m away)", s.id, best_d))
		notify("Fuel point removed.")
		save_stations()
		return
	end
	local placed = 0
	for _, s in stations do
		if not s.fixed then
			placed += 1
		end
	end
	if placed >= CONFIG.max_stations then
		notify("Too many test fuel points; remove one first (key 0 next to it).")
		return
	end
	local s = { id = Model.next_station_id(stations), x = px, y = py, z = pz }
	table.insert(stations, s)
	log(string.format("STATION %s placed at %.2f %.2f %.2f", s.id, px, py, pz))
	notify("Fuel point placed here. Park a car next to it and use the prompt on foot.")
	save_stations()
end

-- Inbox: inventory answers and items used from the inventory page -------------------------------

local function nearby_car(px: number?, py: number?, pz: number?): (string?, any)
	if current and vehicles[current] and exists(current) then
		return current, vehicles[current]
	end
	if last_car and vehicles[last_car] and px and exists(last_car) then
		local x, y, z = coords(last_car)
		if x and Model.distance(x, y :: number, z :: number, px, py :: number, pz :: number) <= CONFIG.prompt_release then
			return last_car, vehicles[last_car]
		end
	end
	return nil, nil
end

local function handle_inbox(px: number?, py: number?, pz: number?)
	local items = inbox
	inbox = {}
	for _, msg in items do
		if msg.type == "result" then
			local req = pending[msg.res.request]
			pending[msg.res.request] = nil
			local late = expired[msg.res.request]
			expired[msg.res.request] = nil
			if req == nil and late ~= nil then
				-- Answered after the timeout: the item was taken but nothing was applied.
				log(string.format("late answer to %s %s: %s", late.op, late.item, tostring(msg.res.ok)))
				if msg.res.ok == true and late.op == "take" then
					refund(late.item, "the inventory answered after the timeout")
				end
			elseif req then
				local ok = msg.res.ok == true
				log(string.format("inventory answered %s %s: %s", req.op, req.item, if ok then "ok" else tostring(msg.res.code)))
				if req.kind == "jerry" or req.kind == "kit" then
					local h = req.veh
					local v = h and vehicles[h]
					if not ok then
						notify(if req.kind == "jerry" then "You have no jerry can." else "You have no repair kit.")
					elseif v == nil or not exists(h) then
						refund(req.item, "the car is gone")
						notify("The car is gone; item returned.")
					elseif req.kind == "jerry" then
						local added = apply_fuel(h, v, CONFIG.jerry_can_litres, "jerry can")
						if added <= 0 then
							refund(req.item, "the tank was full")
						end
					elseif v.wear <= 0 and Model.condition(v) >= CONFIG.repair_below then
						refund(req.item, "nothing to repair")
					else
						apply_repair(h, v)
					end
				elseif req.kind == "refund" and not ok then
					notify("Could not return the " .. req.item .. ": " .. tostring(msg.res.code) .. ".")
				elseif req.kind == "test" then
					notify(if ok then "Test item added: " .. req.item .. "." else "Test item refused: " .. tostring(msg.res.code))
				end
			end
		elseif msg.type == "consumed" then
			-- Used from the inventory page: apply to the car the player is in or next to.
			local h, v = nearby_car(px, py, pz)
			if h == nil then
				refund(msg.item, "used from the inventory with no car nearby")
				notify("No car nearby; item returned.")
			elseif msg.item == CONFIG.jerry_item then
				if apply_fuel(h, v, CONFIG.jerry_can_litres, "jerry can (inventory)") <= 0 then
					refund(msg.item, "the tank was full")
				end
			elseif v.wear <= 0 and Model.condition(v) >= CONFIG.repair_below then
				refund(msg.item, "nothing to repair")
				notify("The engine needs no repair; kit returned.")
			else
				apply_repair(h, v)
			end
		end
	end
	for id, req in table.clone(pending) do
		if clock - req.at > CONFIG.result_timeout then
			pending[id] = nil
			if req.op == "take" then
				expired[id] = req
			end
			log(string.format("no answer to %s %s (%s)", req.op, req.item, id))
			if req.kind == "refund" then
				notify("Could not return the " .. req.item .. ": no answer from Vanta Inventory.")
			else
				notify("Vanta Inventory did not answer.")
			end
		end
	end
	for id, req in table.clone(expired) do
		if clock - req.at > 60 then
			expired[id] = nil
		end
	end
end

-- Tick -----------------------------------------------------------------------------------------

local key_status, key_station
do
	local function bind(key: number, shift: boolean): () -> boolean
		return function(): boolean
			return vise.input.just_pressed(key) and (vise.input.is_down("SHIFT") == shift)
		end
	end
	key_status = { plain = bind(CONFIG.status_key, false), shift = bind(CONFIG.status_key, true) }
	key_station = { plain = bind(CONFIG.station_key, false), shift = bind(CONFIG.station_key, true) }
end

local scan_timer = 0.0
local scan_dt = 0.0
local health_timer = 0.0
local cut_timer = 0.0
local position_ok = true

local function player_ped(): string?
	local ok, ped = call("PLAYER::PLAYER_PED_ID", "->h")
	if ok and valid_handle(ped) then
		return ped
	end
	return nil
end

-- Reads the player's car, drains it and keeps an empty one off. Returns the player position
-- when on foot (for prompts), nils otherwise.
local function scan(dt: number): (number?, number?, number?)
	local ped = player_ped()
	if ped == nil then
		if position_ok then
			position_ok = false
			log("player unavailable; paused")
		end
		return nil
	end
	if not position_ok then
		position_ok = true
		log("player available again")
	end
	local ok_v, veh = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
	local h: string? = nil
	local inside = ok_v and exists(veh)
	if inside then
		local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
		-- Seat -1 read as the driver (our sweep's assumption, never isolated). If the read
		-- fails, the player counts as the driver.
		if not ok_d or not valid_handle(driver) or driver == ped then
			h = veh
		end
	end
	if h ~= current then
		if current and vehicles[current] then
			log("EXIT " .. describe(vehicles[current]))
		end
		current = h
		if h then
			local v = track(h)
			last_car = h
			health_timer = 0
			log("ENTER " .. describe(v))
			notify(status_text(v))
		end
	end
	if current then
		local v = track(current)
		local ok_r, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", current)
		local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", current)
		local is_running = ok_r and running == true
		local spd = if ok_s and finite(speed) then speed else 0
		if is_running and Model.can_run(v) then
			Model.step(CONFIG, v, dt, spd, true)
		end
		health_timer -= dt
		if health_timer <= 0 then
			health_timer = CONFIG.health_interval
			read_health(current, v)
		end
		warn(v)
		if not Model.can_run(v) and not v.suspended then
			if not v.stop_logged then
				v.stop_logged = true
				log(string.format("STOP %s needed (%s) running=%s", v.label, tostring(Model.stop_reason(v)), tostring(is_running)))
			end
			if is_running or CONFIG.stop_method == "hotwire" then
				stop_engine(current, v)
			end
		end
		return nil, nil, nil
	end
	if inside then
		return nil, nil, nil -- a passenger: no on-foot prompts
	end
	local px, py, pz = coords(ped)
	return px, py, pz
end

-- Every tick while the player drives a car that must stay off: re-read and cut again.
local function hold_off(dt: number)
	if current == nil or CONFIG.stop_method == "hotwire" then
		return
	end
	local v = vehicles[current]
	if v == nil or Model.can_run(v) or v.suspended then
		return
	end
	cut_timer -= dt
	if cut_timer > 0 then
		return
	end
	cut_timer = CONFIG.cut_interval
	local ok, running = call("VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING", "h->b", current)
	if ok and running == true then
		stop_engine(current, v)
	end
end

local function on_foot_prompts(px: number, py: number, pz: number)
	-- The last car: refuel and repair.
	local h = last_car
	local v = h and vehicles[h]
	if h and v and exists(h) then
		local x, y, z = coords(h)
		if x then
			local d = Model.distance(x, y :: number, z :: number, px, py, pz)
			local jerry = nil
			if v.fuel < v.capacity - 0.5 and have(CONFIG.jerry_item) ~= 0 then
				jerry = string.format("REFUEL - JERRY CAN%s (%.0f%%)", count_text(CONFIG.jerry_item), Model.fuel_pct(v))
			end
			local kit = nil
			if (Model.condition(v) < CONFIG.repair_below or v.wear > 0.02) and have(CONFIG.kit_item) ~= 0 then
				kit = string.format("REPAIR ENGINE - KIT%s (%.0f%%)", count_text(CONFIG.kit_item), Model.condition(v) * 100)
			end
			show("jerry", jerry, x, y :: number, (z :: number) + 0.3, d)
			show("kit", kit, x, y :: number, (z :: number) + 0.9, d)
			for _, key in { "jerry", "kit" } do
				local id = prompts[key]
				if id and Prompt and Prompt.pressed(id) then
					log("prompt " .. key .. " pressed at " .. v.label)
					if key == "jerry" then
						press_jerry(h, v)
					else
						press_kit(h, v)
					end
				end
			end
		end
	else
		drop_prompt("jerry")
		drop_prompt("kit")
	end
	-- Fuel points.
	for _, s in stations do
		local key = "station:" .. s.id
		local d = Model.distance(s.x, s.y, s.z, px, py, pz)
		local text = "FUEL POINT"
		if h and v then
			text = string.format("FILL UP %s (%.0f%%)", v.label, Model.fuel_pct(v))
		end
		show(key, text, s.x, s.y, s.z, d)
		local id = prompts[key]
		if id and Prompt and Prompt.pressed(id) then
			log("prompt " .. key .. " pressed")
			press_station(s, px, py, pz)
		end
	end
end

local function restore_all()
	restore_requested = false
	drop_all_prompts()
	release_all("restore_all", true)
	log("restore_all: prompts removed, engines released")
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
	for i = #deferred, 1, -1 do
		local d = deferred[i]
		if clock >= d.at then
			table.remove(deferred, i)
			d.fn()
		end
	end
	scan_dt += dt
	scan_timer -= dt
	local px, py, pz = nil, nil, nil
	local scanned = false
	if scan_timer <= 0 then
		scan_timer = CONFIG.scan_interval
		px, py, pz = scan(math.min(scan_dt, 1.0))
		scan_dt = 0
		scanned = true
	end
	hold_off(dt)
	if #inbox > 0 or next(pending) ~= nil then
		if not scanned and current == nil then
			local p = player_ped()
			if p then
				px, py, pz = coords(p)
			end
		end
		handle_inbox(px, py, pz)
	end
	if scanned then
		if px ~= nil then
			on_foot_prompts(px :: number, py :: number, pz :: number)
		else
			drop_all_prompts()
		end
	end
	-- Keys.
	if key_status.plain() then
		local v = (current and vehicles[current]) or (last_car and vehicles[last_car])
		if v then
			log("STATUS " .. describe(v))
			notify(status_text(v))
		else
			notify("No car yet: drive one first.")
		end
	elseif key_status.shift() then
		local v = current and vehicles[current]
		if v then
			v.fuel = math.min(v.fuel, 1)
			log("TEST DRAIN " .. describe(v))
			notify("Test: tank drained to 1 L.")
		else
			notify("Test drain: get in a car first.")
		end
	end
	if key_station.plain() then
		if current then
			notify("Get out of the car to place a fuel point.")
		else
			local p = player_ped()
			local x, y, z = nil, nil, nil
			if p then
				x, y, z = coords(p)
			end
			if x then
				place_or_remove_station(x, y :: number, z :: number)
			else
				notify("Position unknown; try again.")
			end
		end
	elseif key_station.shift() then
		request("give", CONFIG.jerry_item, "test", nil)
		request("give", CONFIG.kit_item, "test", nil)
	end
end

vise.on_tick(function(dt: number)
	local ok, err = pcall(step, if finite(dt) and dt > 0 then dt else 0)
	if not ok then
		log("tick error: " .. tostring(err))
	end
end)

-- VISE 0.4.0 runs "reload" and "removed" handlers on the script tick (natives work); at
-- "shutdown" natives are unavailable and the game is closing.
vise.on_unload(function(reason: string)
	if reason ~= "shutdown" then
		pcall(drop_all_prompts)
		pcall(release_all, "unload")
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (stop %s, %d fuel points, prompts %s)", VERSION, CONFIG.stop_method, #stations,
	if Prompt then "on" else "off"))

-- For the offline tests (VISE ignores what a script returns).
return {
	VERSION = VERSION,
	CONFIG = CONFIG,
	Model = Model,
	vehicles = vehicles,
	stations = function()
		return stations
	end,
	prompts = prompts,
	pending = pending,
}
