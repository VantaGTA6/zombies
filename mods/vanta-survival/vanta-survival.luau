-- Vanta Survival — v0.1.0
-- Hunger and thirst for the player: both rise over time, cross named thresholds (with a notice
-- each time a stat gets worse), are saved, and drop when the player uses water or food. Items
-- are used through the inventory owner (vanta-inventory): this script only listens for its
-- vanta_inventory:item_consumed event, so it never touches the inventory itself.
--
-- Keys: none. Display: notices in vise.log ("notice: ...") and a vanta_survival:state event for
-- other mods; no page until the inventory's UI question (T-402) is settled.
--
-- Natives: none unless CONFIG.bandage_heals is on (off by default, Manager decision for T-502).
-- Then, on the tick that applies a bandage: PLAYER::PLAYER_PED_ID, ENTITY::GET_ENTITY_HEALTH,
-- ENTITY::GET_ENTITY_MAX_HEALTH and ENTITY::SET_ENTITY_HEALTH, each in pcall (README, "Health").
--
-- Needs VISE 0.4.0: scripts\lib\vanta_core.luau and scripts\lib\vanta_core\*.luau (persistence).

local VERSION = "0.1.0"
local TAG = "[vanta-survival]"

-- Settings. Risky features: bandage_heals (off).
local CONFIG = {
	hunger_per_minute = 100 / 60, -- percent per minute of play: fed to starving in an hour
	thirst_per_minute = 100 / 40, -- hydrated to dehydrated in 40 minutes
	max_step = 1.0, -- seconds: a longer gap between ticks (loading, alt-tab) counts as this much
	save_interval = 30, -- seconds between saves while stats change
	-- A bandage reads the player's health and max health and sets current + its share of max,
	-- capped at max, all on one tick. Off until the runtime owner's probe gives a ledger row.
	bandage_heals = false,
}

-- What using an item does (items are defined by the inventory owner; unknown ids are ignored).
-- hunger/thirst: percent points; health: a share (0..1] of max health, see bandage_heals.
local EFFECTS = {
	water_bottle = { thirst = -40 },
	canned_food = { hunger = -35, thirst = 5 },
	bandage = { health = 0.25 }, -- share of max health (only with CONFIG.bandage_heals)
}

-- Levels, from the lowest value that reaches them. Level 0 is "fine".
local LEVELS = {
	hunger = {
		{ at = 50, name = "peckish", notice = "You are getting hungry." },
		{ at = 75, name = "hungry", notice = "You are hungry." },
		{ at = 95, name = "starving", notice = "You are starving." },
	},
	thirst = {
		{ at = 50, name = "thirsty", notice = "You are getting thirsty." },
		{ at = 75, name = "parched", notice = "You are parched." },
		{ at = 95, name = "dehydrated", notice = "You are dehydrated." },
	},
}
local STATS = { "hunger", "thirst" }

local core = require("vanta_core")

local function log(message: string)
	vise.log(TAG .. " " .. message)
end

-- Stat model (pure Luau, no vise: reusable by a server later) ----------------------------------

local Model = {}
Model.__index = Model
Model.RECORD_PREFIX = "vs1|"

local function clamp(v: number): number
	if v ~= v then
		return 0
	end
	return math.clamp(v, 0, 100)
end

function Model.new(levels: any)
	return setmetatable({ hunger = 0, thirst = 0, levels = levels }, Model)
end

-- The level index (0 = fine) of one stat.
function Model.level(self: any, stat: string): number
	local n = 0
	for i, l in self.levels[stat] do
		if self[stat] >= l.at then
			n = i
		end
	end
	return n
end

local function change(self: any, deltas: { [string]: number }): { any }
	local before = {}
	for _, stat in STATS do
		before[stat] = Model.level(self, stat)
	end
	for _, stat in STATS do
		local d = deltas[stat]
		if type(d) == "number" and d == d then
			self[stat] = clamp(self[stat] + d)
		end
	end
	local changes = {}
	for _, stat in STATS do
		local now = Model.level(self, stat)
		if now ~= before[stat] then
			table.insert(changes, { stat = stat, from = before[stat], to = now })
		end
	end
	return changes
end

-- Time passes: returns the level changes it caused.
function Model.advance(self: any, seconds: number, per_minute: { [string]: number }): { any }
	if type(seconds) ~= "number" or seconds ~= seconds or seconds <= 0 then
		return {}
	end
	local deltas = {}
	for _, stat in STATS do
		deltas[stat] = (per_minute[stat] or 0) * seconds / 60
	end
	return change(self, deltas)
end

-- An effect such as { thirst = -40 }: returns the level changes it caused.
function Model.apply(self: any, effect: { [string]: number }): { any }
	return change(self, effect)
end

function Model.encode(self: any): string
	return string.format("%sh=%.2f,t=%.2f", Model.RECORD_PREFIX, self.hunger, self.thirst)
end

-- Fills the model from a record; returns true, or false and a code (unsupported_version, corrupt).
function Model.decode(self: any, text: any): (boolean, string?)
	if type(text) ~= "string" then
		return false, "corrupt"
	end
	local version = string.match(text, "^vs(%d+)|")
	if version == nil then
		return false, "corrupt"
	end
	if version ~= "1" then
		return false, "unsupported_version"
	end
	local h, t = string.match(text, "^vs1|h=(%-?[%d%.]+),t=(%-?[%d%.]+)$")
	local hn, tn = tonumber(h), tonumber(t)
	if hn == nil or tn == nil then
		return false, "corrupt"
	end
	self.hunger, self.thirst = clamp(hn :: number), clamp(tn :: number)
	return true, nil
end

-- State -------------------------------------------------------------------------------------

local function check_effects()
	for id, effect in EFFECTS do
		assert(string.match(id, "^[a-z0-9][a-z0-9_.%-]*$"), TAG .. " bad item id in EFFECTS: " .. tostring(id))
		for key, v in effect do
			assert(key == "hunger" or key == "thirst" or key == "health", TAG .. " bad effect key " .. tostring(key))
			assert(type(v) == "number" and v == v, TAG .. " bad effect value for " .. id .. "." .. key)
			assert(key ~= "health" or (v > 0 and v <= 1), TAG .. " health share must be in (0, 1]: " .. id)
		end
	end
end
check_effects()

local stats = Model.new(LEVELS)
local per_minute = { hunger = CONFIG.hunger_per_minute, thirst = CONFIG.thirst_per_minute }
local store = core.persistence.vise_store(vise.storage, { prefix = "vs:" })
local RECORD_KEY = "stats"

local pending_notices: { string } = {}

local function notify(text: string)
	table.insert(pending_notices, text)
end

local function pct(v: number): string
	return string.format("%d%%", math.floor(v + 0.5))
end

local function level_name(stat: string, n: number): string
	return if n == 0 then "fine" else LEVELS[stat][n].name
end

local function emit(name: string, payload: any)
	local ok, err = pcall(vise.events.emit, name, payload)
	if not ok then
		log("emit " .. name .. " failed: " .. tostring(err))
	end
end

local function state_payload(reason: string): any
	return {
		reason = reason,
		hunger = math.floor(stats.hunger * 10 + 0.5) / 10,
		thirst = math.floor(stats.thirst * 10 + 0.5) / 10,
		hunger_level = level_name("hunger", Model.level(stats, "hunger")),
		thirst_level = level_name("thirst", Model.level(stats, "thirst")),
	}
end

-- Saving ------------------------------------------------------------------------------------

local dirty = false
local save_error: string? = nil
local save_timer = CONFIG.save_interval

local function save(why: string): boolean
	local ok, code, detail = store:write(RECORD_KEY, Model.encode(stats))
	if ok then
		if save_error then
			log("save works again (" .. why .. ")")
		end
		save_error = nil
		dirty = false
		save_timer = CONFIG.save_interval
		return true
	end
	if save_error ~= tostring(code) then
		save_error = tostring(code)
		log(string.format("save failed (%s): %s %s", why, tostring(code), tostring(detail or "")))
	end
	return false
end

do
	local value, code, detail = store:read(RECORD_KEY)
	if value == nil and code == nil then
		-- first run: start fed and hydrated
	elseif value == nil then
		log(string.format("stats not loaded (%s %s); starting fed and hydrated", tostring(code), tostring(detail or "")))
	else
		local ok, why = Model.decode(stats, value)
		if not ok then
			log("stats not loaded (" .. tostring(why) .. "); starting fed and hydrated")
		end
	end
end

-- Level changes: a notice when a stat gets worse, a log line and an event either way.
local function report(changes: { any }, reason: string)
	if #changes == 0 then
		return
	end
	for _, c in changes do
		log(string.format("%s %s -> %s (%s, %s)", c.stat, level_name(c.stat, c.from), level_name(c.stat, c.to),
			pct(stats[c.stat]), reason))
		if c.to > c.from then
			notify(LEVELS[c.stat][c.to].notice)
		end
	end
	emit("vanta_survival:state", state_payload(reason))
	save(reason)
end

-- Health (CONFIG.bandage_heals) -------------------------------------------------------------
-- Static evidence only (T-502 native-evidence card; no ledger row yet):
--   PLAYER::PLAYER_PED_ID          "->h"
--   ENTITY::GET_ENTITY_HEALTH      "h->i32"      (0x158C3F087DC97878)
--   ENTITY::GET_ENTITY_MAX_HEALTH  "h->i32"      (0x92E8F3C3EA28A89F; 2 cells in VISE 0.4.0's
--                                  validator, EXACT_CELL_COUNT_NATIVES; "h,b->i32" is refused)
--   ENTITY::SET_ENTITY_HEALTH      "h,i32,u64,u64,b,b->" (0x742054EA53D89812; ped, health, an
--                                  empty instigator as two zero u64, false, false: the form of
--                                  VISE's ViseHelpers.set_entity_health and of S1's health probe)
-- Ped health is an integer of unknown scale, so the heal is a share of the max read now.

local ZERO_U64 = "0x0000000000000000" -- each half of the empty instigator handle
local pending_heal = 0 -- share of max health queued by item events, applied on the tick

local function is_int(v: any): boolean
	return type(v) == "number" and v == v and v == math.floor(v) and math.abs(v) < 2 ^ 31
end

-- Returns why not, or nil and the health before, after, and the max. Natives: tick only.
local function heal(share: number): (string?, number?, number?, number?)
	local ok, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
	if not ok or not vise.native.handle_valid(ped) then
		return "no player ped (" .. tostring(ped) .. ")"
	end
	local ok_h, cur = pcall(vise.native.call, "ENTITY::GET_ENTITY_HEALTH", "h->i32", ped)
	if not ok_h or not is_int(cur) then
		return "health read failed (" .. tostring(cur) .. ")"
	end
	local ok_m, max = pcall(vise.native.call, "ENTITY::GET_ENTITY_MAX_HEALTH", "h->i32", ped)
	if not ok_m or not is_int(max) or max <= 0 then
		return "max health read failed (" .. tostring(max) .. ")"
	end
	if cur <= 0 then
		return "player health is " .. cur .. " (dead or dying)"
	end
	if cur >= max then
		return nil, cur, cur, max
	end
	local target = math.min(max, cur + math.max(1, math.floor(max * share)))
	local ok_s, err = pcall(vise.native.call, "ENTITY::SET_ENTITY_HEALTH", "h,i32,u64,u64,b,b->", ped, target,
		ZERO_U64, ZERO_U64, false, false)
	if not ok_s then
		return "health set failed (" .. tostring(err) .. ")"
	end
	return nil, cur, target, max
end

-- Using items -------------------------------------------------------------------------------

local reported_errors: { [string]: boolean } = {}

local function report_once(where: string, err: any)
	local text = where .. ": " .. tostring(err)
	if not reported_errors[text] then
		reported_errors[text] = true
		log("error in " .. text)
	end
end

local function on_consumed(payload: any)
	if type(payload) ~= "table" or payload.inventory ~= "player" or type(payload.item) ~= "string" then
		return
	end
	local effect = EFFECTS[payload.item]
	if effect == nil then
		return
	end
	local parts = {}
	local deltas = {}
	for _, stat in STATS do
		if effect[stat] then
			deltas[stat] = effect[stat]
		end
	end
	local changes = Model.apply(stats, deltas)
	for _, stat in STATS do
		if effect[stat] then
			table.insert(parts, stat .. " " .. pct(stats[stat]))
		end
	end
	if effect.health then
		if CONFIG.bandage_heals then
			pending_heal = math.min(1, pending_heal + effect.health)
			table.insert(parts, "heal queued")
		else
			table.insert(parts, "heal skipped (switch off)")
		end
	end
	log(string.format("used %s: %s", payload.item, table.concat(parts, ", ")))
	if next(deltas) == nil then
		return -- nothing of ours changed (a bandage): no save, no state event
	end
	do
		local shown = {}
		for _, stat in STATS do
			if deltas[stat] then
				table.insert(shown, (if stat == "hunger" then "Hunger " else "Thirst ") .. pct(stats[stat]))
			end
		end
		notify(table.concat(shown, ", ") .. ".")
	end
	dirty = true
	if #changes > 0 then
		report(changes, "use")
	else
		emit("vanta_survival:state", state_payload("use"))
		save("use")
	end
end

-- Listeners run inside the sender's emit (VISE 0.4.0: synchronously, each in its own protected
-- call); the pcall here keeps the error in our log, once.
vise.events.on("vanta_inventory:item_consumed", function(payload)
	local ok, err = pcall(on_consumed, payload)
	if not ok then
		report_once("item_consumed", err)
	end
end)

vise.events.on("vanta_survival:query", function()
	local ok, err = pcall(function()
		emit("vanta_survival:state", state_payload("query"))
	end)
	if not ok then
		report_once("query", err)
	end
end)

-- vise.mods.restore_all (MOD-CONTRACT): nothing to put back (a bandage heal is a one-off write,
-- not a state left changed); logged so a restore can be seen to reach it.
vise.events.on("vise.mods.restore_all", function()
	log("restore_all: nothing to restore (no game state changed)")
end)

-- Tick ----------------------------------------------------------------------------------------

local function step(dt: number)
	local seconds = math.clamp(if type(dt) == "number" and dt == dt then dt else 0, 0, CONFIG.max_step)
	local changes = Model.advance(stats, seconds, per_minute)
	if seconds > 0 then
		dirty = true
	end
	report(changes, "time")
	if pending_heal > 0 then
		local share = pending_heal
		pending_heal = 0
		local why, from, to, max = heal(share)
		if why then
			log("heal not applied: " .. why)
			notify("The bandage did not help.")
		elseif from == to then
			log(string.format("heal not needed: health %d of %d", from :: number, max :: number))
			notify("Already at full health.")
		else
			log(string.format("healed: health %d -> %d of %d", from :: number, to :: number, max :: number))
			notify("Bandaged.")
		end
	end
	save_timer -= seconds
	if dirty and save_timer <= 0 then
		save("interval")
		save_timer = CONFIG.save_interval -- also after a failure: retried next interval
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
	if dirty then
		save("unload") -- may be refused while VISE reloads; the interval save keeps the loss small
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log(string.format("ready v%s (hunger %s %s, thirst %s %s, bandage heals %s)", VERSION, pct(stats.hunger),
	level_name("hunger", Model.level(stats, "hunger")), pct(stats.thirst), level_name("thirst", Model.level(stats, "thirst")),
	if CONFIG.bandage_heals then "on" else "off"))

-- For the offline tests (VISE ignores what a script returns).
return {
	VERSION = VERSION,
	CONFIG = CONFIG,
	EFFECTS = EFFECTS,
	LEVELS = LEVELS,
	Model = Model,
	stats = stats,
}
