-- Vanta Drops — v0.1.0 (T-601)
-- Timed supply drops. Every so often a drop is announced at a point near the player (a notice
-- with distance and direction, repeated as a reminder). When the player reaches it, the drop
-- "lands": it becomes a loot container of vanta-inventory (event `vanta_inventory:add_container`,
-- loot table "supply"), so searching and looting are vanta-inventory's own prompt and page. The
-- drop ends when it is looted (`vanta_inventory:container_emptied`) or its time runs out, and the
-- container is removed (`vanta_inventory:remove_container`).
--
-- Without a visible object: the drop is a point and a prompt. A prop can be added behind
-- CONFIG.prop (off) once probes/prop-probe.luau has passed in game: no prop model hash is known
-- for build 1.0.2.1 and the object natives are static only (management/handoffs/T-601.md).
--
-- The landing height: no ground-height native is usable (GET_GROUND_Z_FOR_3D_COORD is not in the
-- 1.0.2.1 profile), so the container takes the player's height when the player comes within
-- CONFIG.land_range of the point, which keeps it on the ground the player stands on.
--
-- If vanta-inventory does not answer (not running, or a version without add_container), the drop
-- still lands as a marker prompt with no loot, and asks again every CONFIG.reassert_interval.
--
-- Key (proposed NUMPAD3, to be confirmed in docs/MODDING-NOTES.md §5b; no Shift with numpad keys):
--   NUMPAD3    a drop is active: where it is and how long it stays; none: TEST, announce a drop
--              CONFIG.test_distance metres away now
-- No ui_kit page and no vise-menu page (T-402, T-404): notices and prompts only.
--
-- Natives: PLAYER::PLAYER_PED_ID and ENTITY::GET_ENTITY_COORDS, inside vise.on_tick, in pcall;
-- prompts through VISE's prompt_helpers. With CONFIG.prop also the STREAMING/OBJECT natives of
-- the prop section (static). The drop logic below (Model) calls no native and is tested offline
-- (tests/vanta-drops).

local VERSION = "0.1.0"
local TAG = "[vanta-drops]"

-- Settings. Risky feature: CONFIG.prop (off; see above).
local CONFIG = {
	auto = true, -- timed drops; false: only the TEST key announces one
	first_delay = 300, -- seconds after load before the first timed drop
	interval = 900, -- seconds from the end of a drop to the next announcement
	lifetime = 900, -- seconds a drop stays, from its announcement
	near_extend = 60, -- seconds added when the time runs out with the player at a drop that holds loot
	max_extensions = 5, -- at most this many near_extend in one drop
	near_range = 15, -- metres: "at the drop" for near_extend
	min_distance = 80, -- metres from the player, for timed drops
	max_distance = 200,
	test_distance = 25, -- metres, for the TEST key
	land_range = 6, -- horizontal metres: the drop lands when the player is this close
	remind_interval = 120, -- seconds between reminders while the drop has not landed
	prompt_range = 2.5, -- metres: the marker prompt (no inventory) appears
	prompt_release = 4.0,
	scan_interval = 0.5, -- seconds between player-position reads
	result_timeout = 3.0, -- seconds to wait for a vanta-inventory answer
	reassert_interval = 20, -- seconds: ask vanta-inventory again for the container (idempotent)
	save_interval = 15, -- seconds between saves of the time left
	loot = "supply", -- vanta-inventory loot table of a drop
	fallback_loot = "roadside", -- used when vanta-inventory does not know CONFIG.loot
	north_is_plus_y = true, -- compass words assume +y is north (unchecked in game: see README)
	key = 0x63, -- NUMPAD3: status / TEST drop
	-- Prop (off until probes/prop-probe.luau passes; every value below must come from that run):
	prop = false,
	prop_model = nil :: string?, -- "0x%016X" model hash with a source; none known for 1.0.2.1
	prop_delete_form = "buf", -- "buf" or "h", the form the probe confirmed
	prop_load_timeout = 10, -- seconds to wait for the model
}

---------------------------------------------------------------------------------------------
-- Model: pure Luau, no natives.
---------------------------------------------------------------------------------------------

local Model = {}

local function finite(n: any): boolean
	return type(n) == "number" and n == n and math.abs(n) < 1000000
end
Model.finite = finite

function Model.horizontal(ax: number, ay: number, bx: number, by: number): number
	local dx, dy = bx - ax, by - ay
	return math.sqrt(dx * dx + dy * dy)
end

function Model.distance(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
	local dx, dy, dz = bx - ax, by - ay, bz - az
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- A point between min_d and max_d metres from (px, py); rand() returns [0, 1).
function Model.pick_point(px: number, py: number, rand: () -> number, min_d: number, max_d: number): (number, number)
	local angle = rand() * 2 * math.pi
	local d = min_d + rand() * math.max(0, max_d - min_d)
	return px + math.cos(angle) * d, py + math.sin(angle) * d
end

local COMPASS = { "north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west" }

-- Direction from the player to the point: a compass word when +y is north, otherwise offsets.
function Model.direction(dx: number, dy: number, north_is_plus_y: boolean): string
	if not north_is_plus_y then
		return string.format("x %+d m, y %+d m", math.floor(dx + 0.5), math.floor(dy + 0.5))
	end
	local deg = math.deg(math.atan2(dx, dy)) -- 0 = +y, 90 = +x
	local i = math.floor(((deg + 22.5) % 360) / 45) + 1
	return COMPASS[i]
end

local function minutes(seconds: number): string
	local m = math.ceil(math.max(0, seconds) / 60)
	return if m == 1 then "1 min" else m .. " min"
end

function Model.new_drop(n: number, x: number, y: number, lifetime: number): any
	return { id = "drop_" .. n, n = n, x = x, y = y, z = nil, phase = "falling", left = lifetime }
end

-- The status line of a drop, seen from the player at (px, py).
function Model.describe(drop: any, px: number, py: number, north_is_plus_y: boolean): string
	if drop.phase == "landed" then
		local d = Model.horizontal(px, py, drop.x, drop.y)
		if d < 10 then
			return string.format("Supply drop right here; %s left.", minutes(drop.left))
		end
		return string.format("Supply drop landed %d m %s; %s left.", math.floor(d + 0.5),
			Model.direction(drop.x - px, drop.y - py, north_is_plus_y), minutes(drop.left))
	end
	local d = Model.horizontal(px, py, drop.x, drop.y)
	return string.format("Supply drop %d m %s; %s left.", math.floor(d + 0.5),
		Model.direction(drop.x - px, drop.y - py, north_is_plus_y), minutes(drop.left))
end

-- Advances the drop's clock; true when its time has run out.
function Model.step(drop: any, dt: number): boolean
	drop.left -= dt
	return drop.left <= 0
end

-- Saved form: { drop = { n, x, y, z?, phase, left }?, next_n }.
function Model.to_saved(drop: any, next_n: number): any
	local rec = nil
	if drop then
		rec = { n = drop.n, x = drop.x, y = drop.y, z = drop.z, phase = drop.phase, left = math.max(0, drop.left) }
	end
	return { drop = rec, next_n = next_n }
end

-- Returns the saved drop (or nil) and the next drop number; anything malformed is dropped.
-- Without a saved counter, numbering starts at `fresh_n` (default 1).
function Model.parse_saved(raw: any, max_left: number, fresh_n: number?): (any, number)
	if type(raw) ~= "table" then
		return nil, fresh_n or 1
	end
	local next_n = fresh_n or 1
	if type(raw.next_n) == "number" and raw.next_n == math.floor(raw.next_n) and raw.next_n >= 1 and raw.next_n < 1e9 then
		next_n = raw.next_n
	end
	local r = raw.drop
	if type(r) ~= "table" or type(r.n) ~= "number" or r.n ~= math.floor(r.n) or r.n < 1 or r.n >= next_n
		or not finite(r.x) or not finite(r.y) or not finite(r.left) or r.left <= 0
		or (r.phase ~= "falling" and r.phase ~= "landed") or (r.phase == "landed" and not finite(r.z)) then
		return nil, next_n
	end
	local d = Model.new_drop(r.n, r.x, r.y, math.min(r.left, max_left))
	d.phase = r.phase
	if r.phase == "landed" then
		d.z = r.z
	end
	return d, next_n
end

---------------------------------------------------------------------------------------------
-- Runtime
---------------------------------------------------------------------------------------------

local function log(message: string)
	vise.log(TAG .. " " .. message)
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

-- A token per load, so an answer to a request made before a reload practically never matches a
-- new one (24 bits of process clock plus a table address).
local LOAD_TOKEN = (string.match(tostring({}), "(%x%x%x%x%x%x)$") or "0") .. (function(): string
	local ok, c = pcall(function()
		return os.clock()
	end)
	if ok and type(c) == "number" and c == c then
		return string.format("%x", math.floor(c * 1000) % 0x1000000)
	end
	return ""
end)()

local rand: () -> number = math.random
pcall(function()
	math.randomseed(tonumber(LOAD_TOKEN, 16) or 1)
end)

-- State ----------------------------------------------------------------------------------------

local clock = 0.0
local drop: any = nil
local next_n = 1
do
	-- Without a saved counter (first run, or .data\vanta-drops.json lost while vanta-inventory kept
	-- its crate records), numbering starts from a load-derived base, so a new drop does not take
	-- the id of an old crate record.
	local fresh_n = 1 + (tonumber(string.sub(LOAD_TOKEN, 1, 6), 16) or 0) % 900000
	local ok, raw = pcall(vise.storage.get, "drops")
	if ok then
		drop, next_n = Model.parse_saved(raw, CONFIG.lifetime, if raw == nil then fresh_n else nil)
		if drop then
			log(string.format("resumed %s (%s, %ds left)", drop.id, drop.phase, math.floor(drop.left)))
		end
	end
end
local timer = CONFIG.first_delay -- seconds until the next timed drop (when none is active)
local remind_timer = CONFIG.remind_interval
local save_timer = CONFIG.save_interval
local extensions = 0
local suspended = false -- after restore_all: no marker and no prop until the next drop

-- Container of the landed drop in vanta-inventory:
--   "none" (not asked), "pending" (asked, waiting), "present", "absent" (no answer: marker prompt),
--   "refused" (vanta-inventory said no: marker prompt)
local container = "none"
local loot_in_use = CONFIG.loot
local add_wait: any = nil -- { id, at }
local reassert_timer = 0.0
local answers: { [string]: any } = {}
local removals: { [string]: any } = {} -- request id -> { drop id, at }
local next_request = 0
local restore_requested = false

local function save()
	local ok, res = pcall(vise.storage.set, "drops", Model.to_saved(drop, next_n))
	if not ok or res ~= true then
		log("could not save the drop: " .. tostring(res))
	end
end

-- Events ---------------------------------------------------------------------------------------

local PREFIX = "vanta-drops:"

vise.events.on("vanta_inventory:result", function(res)
	if type(res) == "table" and type(res.request) == "string" and string.sub(res.request, 1, #PREFIX) == PREFIX
		and (res.op == "add_container" or res.op == "remove_container") then
		answers[res.request] = { ok = res.ok == true, code = res.code }
	end
end)

local emptied: { [string]: boolean } = {}
vise.events.on("vanta_inventory:container_emptied", function(ev)
	if type(ev) == "table" and drop ~= nil and ev.id == drop.id then
		emptied[ev.id] = true
	end
end)

vise.events.on("vise.mods.restore_all", function()
	restore_requested = true
end)

-- Sends one request; returns its id, or nil when nobody listens.
local function send(op: string, payload: any, quiet: boolean?): string?
	next_request += 1
	local id = PREFIX .. LOAD_TOKEN .. ":" .. next_request
	payload.request = id
	local ok, delivered = pcall(vise.events.emit, "vanta_inventory:" .. op, payload)
	if not ok or delivered == 0 then
		if not quiet then
			log(string.format("%s %s not delivered (%s)", op, tostring(payload.id),
				if ok then "no vanta-inventory listening" else tostring(delivered)))
		end
		return nil
	end
	return id
end

-- Prop (CONFIG.prop) ---------------------------------------------------------------------------
-- One object at most. Off by default: static natives, no known model hash (see the header).

local prop: any = nil -- { phase = "loading" | "made", since, handle? }
local prop_disabled = false

local function prop_delete()
	if prop == nil then
		return
	end
	local h = prop.handle
	if h then
		call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", h, true, true)
		local ok, err
		if CONFIG.prop_delete_form == "buf" then
			local ref = buffer.create(16)
			buffer.writestring(ref, 0, h)
			ok, err = call("OBJECT::DELETE_OBJECT", "buf->", ref)
		else
			ok, err = call("OBJECT::DELETE_OBJECT", "h->", h)
		end
		log("prop delete " .. (if ok then "returned" else "raised: " .. tostring(err)))
		if not ok then
			-- The object may still be there: never make another one this session.
			prop_disabled = true
			log("prop off: the delete raised; the object may remain until the save is reloaded")
		end
	end
	if CONFIG.prop_model then
		call("STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", CONFIG.prop_model)
	end
	prop = nil
end

local function prop_update()
	if not CONFIG.prop or prop_disabled or suspended or drop == nil or drop.phase ~= "landed" then
		return
	end
	local model = CONFIG.prop_model
	if type(model) ~= "string" then
		prop_disabled = true
		log("CONFIG.prop is on but CONFIG.prop_model is not set; no prop")
		return
	end
	if prop == nil then
		local ok = call("STREAMING::REQUEST_MODEL", "u64->", model)
		if not ok then
			prop_disabled = true
			log("prop off: REQUEST_MODEL raised")
			return
		end
		prop = { phase = "loading", since = clock }
	elseif prop.phase == "loading" then
		local ok, loaded = call("STREAMING::HAS_MODEL_LOADED", "u64->b", model)
		if ok and loaded == true then
			-- UNVERIFIED argument values: the signature is contested (list-signature-differs) and
			-- only isNetwork, bScriptHostObj, unused and dynamic are named; the values here and the
			-- three trailing slots (0) are guesses for probes/prop-probe.luau to confirm.
			local okc, ret = call("OBJECT::CREATE_OBJECT", "u64,v3,b,b,i32,b,i32,u64,i32->u64",
				model, drop.x, drop.y, drop.z, false, true, 0, false, 0, "0x0000000000000000", 0)
			if okc and type(ret) == "string" and vise.native.handle_valid(ret) then
				prop.phase, prop.handle = "made", ret
				log("prop made for " .. drop.id)
			else
				prop.phase = "made"
				prop_disabled = true
				if okc then
					log("prop off: LEAK? CREATE_OBJECT gave no handle (" .. tostring(ret) .. "); an object may be "
						.. "visible at the drop and cannot be deleted; reload the save to clear it")
				else
					log("prop off: CREATE_OBJECT raised (" .. tostring(ret) .. ")")
				end
			end
		elseif not ok or clock - prop.since > CONFIG.prop_load_timeout then
			prop_disabled = true
			log("prop off: model did not load")
			prop_delete()
		end
	end
end

-- Marker prompt (when vanta-inventory holds no container) ---------------------------------------

local marker: number? = nil
local marker_error: string? = nil

local function marker_remove()
	if marker and Prompt then
		pcall(Prompt.remove, marker)
	end
	marker = nil
end

local function marker_update(px: number, py: number, pz: number)
	if not Prompt or suspended or drop == nil or drop.phase ~= "landed" or (container ~= "absent" and container ~= "refused") then
		marker_remove()
		return
	end
	if marker and not Prompt.exists(marker) then
		marker = nil -- the game dropped it (a save load)
	end
	local d = Model.distance(px, py, pz, drop.x, drop.y, drop.z)
	if marker and d > CONFIG.prompt_release then
		marker_remove()
	elseif marker == nil and d <= CONFIG.prompt_range then
		local id, why = Prompt.at(drop.x, drop.y, drop.z, "SUPPLY DROP - NO LOOT (VANTA INVENTORY)")
		if id then
			marker, marker_error = id, nil
		elseif marker_error ~= why then
			marker_error = why
			log("marker prompt not shown: " .. tostring(why))
		end
	elseif marker and Prompt.pressed(marker) then
		notify("This drop has no loot: Vanta Inventory did not take it. See the log.")
	end
end

-- Drop lifecycle -------------------------------------------------------------------------------

local function ask_container()
	local id = send("add_container", { id = drop.id, x = drop.x, y = drop.y, z = drop.z, loot = loot_in_use },
		container == "absent")
	reassert_timer = CONFIG.reassert_interval
	if id then
		add_wait = { id = id, at = clock }
		if container == "none" then
			container = "pending"
		end
	elseif container ~= "absent" then
		container = "absent"
		log(drop.id .. ": vanta-inventory not running; marker prompt only")
	end
end

local function start_drop(px: number, py: number, distance_min: number, distance_max: number, why: string)
	local x, y = Model.pick_point(px, py, rand, distance_min, distance_max)
	drop = Model.new_drop(next_n, x, y, CONFIG.lifetime)
	next_n += 1
	container, add_wait, loot_in_use, extensions, suspended = "none", nil, CONFIG.loot, 0, false
	remind_timer = CONFIG.remind_interval
	log(string.format("DROP %s announced (%s) at %.2f %.2f, %d m from the player", drop.id, why, x, y,
		math.floor(Model.horizontal(px, py, x, y) + 0.5)))
	notify(Model.describe(drop, px, py, CONFIG.north_is_plus_y))
	save()
end

local function end_drop(reason: string)
	local d = drop
	if d.phase == "landed" and container ~= "none" then
		local rid = send("remove_container", { id = d.id })
		if rid then
			removals[rid] = { drop = d.id, at = clock }
		end
	end
	marker_remove()
	prop_delete()
	log(string.format("DROP %s ended: %s", d.id, reason))
	if reason == "expired" then
		notify("The supply drop is gone.")
	elseif reason == "looted" then
		notify("Supply drop emptied.")
	end
	drop, container, add_wait, suspended = nil, "none", nil, false
	timer = CONFIG.interval
	emptied[d.id] = nil
	save()
end

local function land(pz: number)
	drop.phase = "landed"
	drop.z = pz
	log(string.format("DROP %s landed at %.2f %.2f %.2f", drop.id, drop.x, drop.y, pz))
	notify("You found the supply drop. Search it.")
	ask_container()
	save()
end

-- Applies vanta-inventory's answers to add_container and remove_container.
local function handle_answers()
	-- vise.events is synchronous, so an answer is usually here already; a fallback ask is
	-- answered inside this loop too (bounded).
	for _ = 1, 4 do
		if add_wait == nil or answers[add_wait.id] == nil then
			break
		end
		local a = answers[add_wait.id]
		answers[add_wait.id] = nil
		add_wait = nil
		if a.ok or a.code == "duplicate_id" then
			if container ~= "present" then
				log(string.format("%s: container %s in vanta-inventory (loot %s)", drop.id,
					if a.ok then "made" else "already there", loot_in_use))
			end
			container = "present"
		elseif container == "present" then
			-- a re-ask refused while the container exists: keep it (no marker next to a real container)
			log(drop.id .. ": re-ask answered " .. tostring(a.code) .. "; container kept")
		elseif a.code == "busy" then
			-- vanta-inventory is still deleting an old record of this id; asked again later
			if container ~= "absent" then
				log(drop.id .. ": vanta-inventory busy with this id; marker prompt until it takes it")
			end
			container = "absent"
		elseif a.code == "unknown_loot" and loot_in_use ~= CONFIG.fallback_loot then
			log(string.format("%s: vanta-inventory has no loot table %s; asking with %s", drop.id, loot_in_use,
				CONFIG.fallback_loot))
			loot_in_use = CONFIG.fallback_loot
			ask_container()
		else
			if container ~= "refused" then
				log(drop.id .. ": vanta-inventory refused the container: " .. tostring(a.code) .. "; marker prompt only")
			end
			container = "refused"
		end
	end
	if add_wait and clock - add_wait.at > CONFIG.result_timeout then
		add_wait = nil
		if container ~= "present" and container ~= "absent" then
			log(drop.id .. ": no answer to add_container (vanta-inventory without container events?); marker prompt only")
			container = "absent"
		end
	end
	for rid, r in table.clone(removals) do
		local a = answers[rid]
		if a then
			answers[rid] = nil
			removals[rid] = nil
			if a.ok or a.code == "not_found" then
				log("container " .. r.drop .. " removed from vanta-inventory")
			else
				log("container " .. r.drop .. " not removed: " .. tostring(a.code))
			end
		elseif clock - r.at > CONFIG.result_timeout then
			removals[rid] = nil
			log("no answer to the removal of container " .. r.drop)
		end
	end
	-- Answers nobody waits for (old ids) are dropped.
	for id in table.clone(answers) do
		if (add_wait == nil or add_wait.id ~= id) and removals[id] == nil then
			answers[id] = nil
		end
	end
end

-- Tick ------------------------------------------------------------------------------------------

local scan_timer = 0.0
local position_ok = true
local last_x: number?, last_y: number?, last_z: number? = nil, nil, nil

local function restore_all()
	restore_requested = false
	marker_remove()
	prop_delete()
	suspended = drop ~= nil
	log("restore_all: prompt and prop removed" .. (if suspended then " until the next drop (its container stays in vanta-inventory)" else ""))
end

local function update(dt: number)

	scan_timer -= dt
	local pressed = vise.input.just_pressed(CONFIG.key) == true
	if scan_timer <= 0 or pressed then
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
		return -- the clocks of the drop wait too: nothing happens while the player is unknown
	end
	local px, py, pz = last_x :: number, last_y :: number, last_z :: number

	if pressed then
		if drop then
			notify(Model.describe(drop, px, py, CONFIG.north_is_plus_y))
		else
			start_drop(px, py, CONFIG.test_distance, CONFIG.test_distance, "TEST key")
		end
	end

	if drop == nil then
		if CONFIG.auto then
			timer -= dt
			if timer <= 0 then
				start_drop(px, py, CONFIG.min_distance, CONFIG.max_distance, "timer")
			end
		end
		return
	end

	if emptied[drop.id] then
		end_drop("looted")
		return
	end
	if Model.step(drop, dt) then
		if drop.phase == "landed" and container == "present" and extensions < CONFIG.max_extensions
			and Model.distance(px, py, pz, drop.x, drop.y, drop.z) <= CONFIG.near_range then
			extensions += 1
			drop.left = CONFIG.near_extend
			log(string.format("%s: time ran out with the player at the drop; extended (%d/%d)", drop.id,
				extensions, CONFIG.max_extensions))
		else
			end_drop("expired")
			return
		end
	end

	if drop.phase == "falling" then
		if Model.horizontal(px, py, drop.x, drop.y) <= CONFIG.land_range then
			land(pz)
		else
			remind_timer -= dt
			if remind_timer <= 0 then
				remind_timer = CONFIG.remind_interval
				notify(Model.describe(drop, px, py, CONFIG.north_is_plus_y))
			end
		end
	end

	if drop.phase == "landed" then
		if container == "none" then
			ask_container() -- a drop resumed after a reload
		elseif add_wait == nil then
			reassert_timer -= dt
			if reassert_timer <= 0 then
				ask_container() -- idempotent: also brings the container back after vanta-inventory reloads
			end
		end
		prop_update()
		marker_update(px, py, pz)
	end

	save_timer -= dt
	if save_timer <= 0 then
		save_timer = CONFIG.save_interval
		save()
	end
end

local function step(dt: number)
	clock += dt
	if restore_requested then
		restore_all()
	end
	handle_answers()
	update(dt)
	handle_answers() -- answers to what this tick asked
end

vise.on_tick(function(dt: number)
	local ok, err = pcall(step, if finite(dt) and dt > 0 then dt else 0)
	if not ok then
		log("tick error: " .. tostring(err))
	end
end)

-- "reload": the drop is saved and resumes (vanta-inventory keeps its container; the same id is
-- asked for again). "removed": the drop ends and its container is removed. "shutdown": no natives;
-- the drop is saved and resumes at the next launch.
vise.on_unload(function(reason: string)
	if reason == "removed" and drop then
		pcall(end_drop, "script removed") -- also removes the marker and the prop
	else
		pcall(save)
	end
	if reason ~= "shutdown" and drop then
		pcall(marker_remove)
		pcall(prop_delete)
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (auto %s, loot %s, prompts %s, prop %s)", VERSION, tostring(CONFIG.auto), CONFIG.loot,
	if Prompt then "on" else "off", if CONFIG.prop then "on" else "off"))

-- For the offline tests (VISE ignores what a script returns).
return {
	VERSION = VERSION,
	CONFIG = CONFIG,
	Model = Model,
	state = function()
		return { drop = drop, container = container, timer = timer, loot = loot_in_use, marker = marker,
			next_n = next_n, prop = prop }
	end,
	set_rand = function(fn: () -> number)
		rand = fn
	end,
}
