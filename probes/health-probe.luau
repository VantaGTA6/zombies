--!strict
-- Vanta health probe (T-502 option a): read and set the player's health once, in steps, with
-- read-backs. No keys: it starts by itself when deployed, runs one step every STEP seconds and
-- then stays idle. The runtime owner removes the file after the run.
--
-- Natives (VISE 0.4.0, static until this probe has run; see research/RUNTIME-LEDGER.md):
--   PLAYER::PLAYER_PED_ID            ->h                     (used by our mods)
--   ENTITY::GET_ENTITY_HEALTH        h->i32                  0x158C3F087DC97878
--   ENTITY::GET_ENTITY_MAX_HEALTH    h->i32                  0x92E8F3C3EA28A89F; VISE's validator
--                                                            (scripts/validate-luau-scripts.py) gives
--                                                            2 cells and rejects h,b->i32
--   ENTITY::SET_ENTITY_HEALTH        h,i32,u64,u64,b,b->     0x742054EA53D89812; 7 cells, the form of
--                                                            VISE's ViseHelpers.set_entity_health
--                                                            (instigator = two zero u64, false, false)
--
-- Safety: never sets 0 or a negative value, never below half of max, never above max. Each call is
-- written to storage before it runs ("inflight"); a leftover record on the next load names the
-- call that took the game down (probes/README.md protocol).

local STEP = 2.0 -- seconds between steps; setters may land a tick late (L-007)
local DELTA = 10
local ZERO = "0x0000000000000000"

local function log(msg: string)
	vise.log("[health-probe] " .. msg)
end

local leftover = vise.storage.get("inflight")
if type(leftover) == "string" then
	log("CRASHED on previous launch during: " .. leftover)
	vise.storage.remove("inflight")
end

local function guarded(label: string, name: string, sig: string, ...): (boolean, ...any)
	vise.storage.set("inflight", label)
	local r = table.pack(pcall(vise.native.call, name, sig, ...))
	vise.storage.remove("inflight")
	if not r[1] then
		log(label .. " RAISED " .. tostring(r[2]))
	end
	return table.unpack(r, 1, r.n)
end

local function ped(): string?
	local ok, h = guarded("PLAYER_PED_ID", "PLAYER::PLAYER_PED_ID", "->h")
	if ok and type(h) == "string" and vise.native.handle_valid(h) then
		return h
	end
	return nil
end

local function read(h: string, tag: string): number?
	local ok, hp = guarded("GET_ENTITY_HEALTH " .. tag, "ENTITY::GET_ENTITY_HEALTH", "h->i32", h)
	if ok and type(hp) == "number" then
		return hp
	end
	return nil
end

local function set(h: string, value: number, tag: string): boolean
	local ok = guarded("SET_ENTITY_HEALTH " .. tag .. " " .. value, "ENTITY::SET_ENTITY_HEALTH",
		"h,i32,u64,u64,b,b->", h, value, ZERO, ZERO, false, false)
	if ok then
		log(string.format("SET %s %d returned", tag, value))
	end
	return ok
end

local step = 0
local wait = STEP
local start_hp: number = 0
local max_hp: number = 0
local expect: number? = nil
local expect_tag = ""
local results: { string } = {}

local function finish(verdict: string)
	log("VERDICT " .. verdict .. " | " .. table.concat(results, "; "))
	step = 99
end

local function check(h: string)
	if expect == nil then
		return
	end
	local got = read(h, "readback " .. expect_tag)
	local line = string.format("%s: wrote %d read %s", expect_tag, expect :: number, tostring(got))
	log("READBACK " .. line)
	table.insert(results, line)
	expect = nil
end

vise.on_tick(function(dt: number)
	if step >= 99 then
		return
	end
	wait -= dt
	if wait > 0 then
		return
	end
	wait = STEP
	local h = ped()
	if h == nil then
		log("no player ped; waiting")
		return
	end
	check(h)
	if step == 0 then
		local hp = read(h, "start")
		local okm, mx = guarded("GET_ENTITY_MAX_HEALTH", "ENTITY::GET_ENTITY_MAX_HEALTH", "h->i32", h)
		log(string.format("READ health=%s max=%s", tostring(hp), if okm then tostring(mx) else "failed"))
		if type(hp) ~= "number" or not okm or type(mx) ~= "number" or mx <= 0 or hp <= 0 or hp > mx then
			return finish("STOP: no usable health/max read, nothing set")
		end
		start_hp, max_hp = hp, mx
		table.insert(results, string.format("start %d max %d", hp, mx))
		step = 1
	elseif step == 1 then
		expect, expect_tag = start_hp, "same"
		if not set(h, start_hp, "same") then
			return finish("STOP: set same raised")
		end
		step = 2
	elseif step == 2 then
		local target = start_hp - DELTA
		if target < math.max(1, max_hp / 2) then
			return finish("STOP: health too low for a -" .. DELTA .. " step, nothing more set")
		end
		expect, expect_tag = target, "minus"
		if not set(h, target, "minus") then
			return finish("STOP: set minus raised")
		end
		step = 3
	elseif step == 3 then
		local target = math.min(start_hp, max_hp)
		expect, expect_tag = target, "restore"
		if not set(h, target, "restore") then
			return finish("STOP: set restore raised")
		end
		step = 4
	else
		finish("done")
	end
end)

log("loaded; reads and sets start in " .. STEP .. " s")
