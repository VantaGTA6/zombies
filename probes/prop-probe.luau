--!strict
-- Vanta prop probe (T-601): create ONE world object near the player, read back that it exists,
-- delete it, read back again. No keys: it starts by itself when deployed, runs one step every
-- STEP seconds and then stays idle. Only the runtime owner deploys and runs it; remove the file
-- after the run. Offline story mode, disposable save (a prop that cannot be deleted stays until
-- the save is reloaded).
--
-- What is NOT known (evidence card, management/handoffs/T-601.md), so each is a setting below
-- that the owner fills from a source, never from a guess:
--   * MODEL_NAME: `prop_am_laptop_01a`, an object model of build 1.0.2.1 listed by ScriptHook VI's
--     NativeDB (`nativedb/db/1794606036/names/models.tsv`, class object, CC BY 4.0; NOTICE.md).
--     Its hash is computed in game by `vise.mm3_64` and, when `scripts\lib\vanta_hash.luau` is
--     deployed, compared with that pure-Luau module, which reproduces the published
--     0x5541C19936A3746B offline (tests/vanta_hash). No hash is typed here. Never use a vehicle
--     or ped model here.
--   * CREATE_OBJECT returns a u64 (VISE gives it as a "0x..." string), not a 16-byte handle;
--     whether that value is an entity handle is unknown. The existence read-back and the delete
--     need a handle, so with a non-handle return the probe logs LEAK and asks the owner to look.
--   * The delete form (`buf->` like VEHICLE::DELETE_VEHICLE, or `h->`) is unknown: one form per
--     launch (DELETE_FORM).
--
-- Natives (VISE 0.4.0 profile, all `static` until this probe has run; research/RUNTIME-LEDGER.md):
--   PLAYER::PLAYER_PED_ID                 ->h            runtime-confirmed (our mods)
--   ENTITY::GET_ENTITY_COORDS             h,b->v3        runtime-confirmed (our mods)
--   STREAMING::IS_MODEL_VALID             u64->b         0xF848F103C6D37271 (chaos_sandbox example)
--   STREAMING::REQUEST_MODEL              u64->          0x9DB903CF05D701C5 (vise_helpers comment)
--   STREAMING::HAS_MODEL_LOADED           u64->b         0x622A2E49ED7C4747 (vise_helpers comment)
--   STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED u64->       0xD742B065B5269106
--   OBJECT::CREATE_OBJECT                 u64,v3,b,b,i32,b,i32,u64,i32->u64   0x62D7F2A8EC299D67
--       data/vise-signatures-1.0.2.1.json: model, position, isNetwork, bScriptHostObj, unused,
--       dynamic, then three slots of unknown meaning (passed as 0). Hypothesis.
--   ENTITY::DOES_ENTITY_EXIST             h->b           runtime-confirmed on vehicles only (L-014)
--   ENTITY::SET_ENTITY_AS_MISSION_ENTITY  h,b,b->        runtime-confirmed on vehicles only (L-014)
--   OBJECT::DELETE_OBJECT                 buf-> or h->   0x78DD3D9C6CE6EBD9, form unknown (catalogued)
--
-- Safety: never more than one object; nothing is created unless CREATE is true (default false);
-- each call is written to storage before it runs ("inflight"), so a leftover record on the next
-- load names the call that took the game down (probes/README.md protocol); on "reload" or
-- "removed" an object not yet confirmed deleted is deleted once more.
-- No repeat: after a crash, or after a run that made an object it did not confirm deleted, the
-- probe HALTS on every launch (records "inflight" / "created" kept in .data\prop-probe.json) until
-- the owner has recorded the result, changed one setting and deleted that file.

-- Settings (the owner edits these, one variable per launch) -----------------------------------
local MODEL: string? = nil -- "0x%016X" hash string; leave nil to use MODEL_NAME
local MODEL_NAME: string? = "prop_am_laptop_01a" -- sourced object model (see the header)
local CREATE = false -- false: stop after the model loads; true: create, read back, delete
local DELETE_FORM = "buf" -- "buf" (16-byte buffer, as VEHICLE::DELETE_VEHICLE) or "h"
local OFFSET = 3.0 -- metres east (+x) of the player where the object is created
local STEP = 2.0 -- seconds between steps (setters may land a tick late, L-007)
local LOAD_TRIES = 10 -- HAS_MODEL_LOADED polls, one per STEP

local ZERO = "0x0000000000000000"
local NATIVES = {
	"STREAMING::IS_MODEL_VALID", "STREAMING::REQUEST_MODEL", "STREAMING::HAS_MODEL_LOADED",
	"STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "OBJECT::CREATE_OBJECT", "ENTITY::DOES_ENTITY_EXIST",
	"ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "OBJECT::DELETE_OBJECT",
}

local function log(msg: string)
	vise.log("[prop-probe] " .. msg)
end

local halted = false
local leftover = vise.storage.get("inflight")
if type(leftover) == "string" then
	-- Kept on purpose: the same call is not repeated until the owner deletes .data\prop-probe.json.
	log("CRASHED on previous launch during: " .. leftover)
	halted = true
end
local made_before = vise.storage.get("created")
if made_before ~= nil then
	log("a previous run created an object not confirmed deleted (" .. tostring(made_before) .. ")")
	halted = true
end
if halted then
	log("HALTED: record the result, change one setting, delete .data\\prop-probe.json, then reload")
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

local function describe(v: any): string
	if type(v) == "string" then
		if vise.native.handle_valid(v) then
			return "handle(16 bytes)"
		end
		local printable = not string.find(v, "[^%w%p ]")
		return string.format("string len %d%s", #v, if printable then " \"" .. v .. "\"" else "")
	end
	return type(v) .. " " .. tostring(v)
end

local model: string? = MODEL
if model == nil and MODEL_NAME ~= nil then
	model = vise.mm3_64(MODEL_NAME)
	-- Cross-check VISE's hash with the offline-tested module, when it is deployed.
	local ok, Hash = pcall(require, "vanta_hash")
	if ok and type(Hash) == "table" and type(Hash.mm3_64) == "function" then
		local mine = (Hash :: any).mm3_64(MODEL_NAME)
		log(string.format("hash %s: vise.mm3_64 %s, vanta_hash %s (%s)", MODEL_NAME, tostring(model), mine,
			if mine == model then "same" else "DIFFERENT"))
	else
		log("hash " .. MODEL_NAME .. ": vise.mm3_64 " .. tostring(model) .. " (vanta_hash not deployed)")
	end
end

local step = 0
local wait = STEP
local tries = 0
local requested = false
local object: string? = nil -- the handle, when CREATE_OBJECT returned one
local deleted = false
local results: { string } = {}

local function finish(verdict: string)
	if requested and model then
		guarded("SET_MODEL_AS_NO_LONGER_NEEDED", "STREAMING::SET_MODEL_AS_NO_LONGER_NEEDED", "u64->", model)
	end
	log("VERDICT " .. verdict .. " | " .. table.concat(results, "; "))
	step = 99
end

local function exists(h: string, tag: string): boolean?
	local ok, b = guarded("DOES_ENTITY_EXIST " .. tag, "ENTITY::DOES_ENTITY_EXIST", "h->b", h)
	if ok and type(b) == "boolean" then
		return b
	end
	return nil
end

local function delete(h: string): boolean
	guarded("SET_ENTITY_AS_MISSION_ENTITY", "ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", h, true, true)
	if DELETE_FORM == "buf" then
		local ref = buffer.create(16)
		buffer.writestring(ref, 0, h)
		return (guarded("DELETE_OBJECT buf", "OBJECT::DELETE_OBJECT", "buf->", ref))
	end
	return (guarded("DELETE_OBJECT h", "OBJECT::DELETE_OBJECT", "h->", h))
end

local function player_position(): (number?, number?, number?)
	local ok, ped = guarded("PLAYER_PED_ID", "PLAYER::PLAYER_PED_ID", "->h")
	if not ok or type(ped) ~= "string" or not vise.native.handle_valid(ped) then
		return nil, nil, nil
	end
	local ok2, x, y, z = guarded("GET_ENTITY_COORDS", "ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
	if not ok2 or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
		return nil, nil, nil
	end
	return x, y, z
end

vise.on_tick(function(dt: number)
	if halted or step >= 99 then
		return
	end
	wait -= dt
	if wait > 0 then
		return
	end
	wait = STEP
	if step == 0 then
		for _, name in NATIVES do
			local ok, hash = pcall(vise.native.resolve, name)
			local line = name .. " " .. (if ok and hash then tostring(hash) else "NOT RESOLVED")
			log("RESOLVE " .. line)
			if not (ok and hash) then
				table.insert(results, line)
			end
		end
		if #results > 0 then
			return finish("STOP: a native is missing from the installed profile")
		end
		if model == nil then
			return finish("BLOCKED: no prop model hash with a source; set MODEL or MODEL_NAME")
		end
		log("model " .. tostring(model) .. (if MODEL_NAME then " (" .. MODEL_NAME .. ")" else ""))
		step = 1
	elseif step == 1 then
		local ok, valid = guarded("IS_MODEL_VALID", "STREAMING::IS_MODEL_VALID", "u64->b", model)
		log("IS_MODEL_VALID " .. (if ok then tostring(valid) else "raised"))
		table.insert(results, "valid " .. tostring(valid))
		if not ok or valid ~= true then
			return finish("STOP: model not valid, nothing requested")
		end
		if not guarded("REQUEST_MODEL", "STREAMING::REQUEST_MODEL", "u64->", model) then
			return finish("STOP: REQUEST_MODEL raised")
		end
		requested = true
		step = 2
	elseif step == 2 then
		tries += 1
		local ok, loaded = guarded("HAS_MODEL_LOADED", "STREAMING::HAS_MODEL_LOADED", "u64->b", model)
		log(string.format("HAS_MODEL_LOADED try %d: %s", tries, if ok then tostring(loaded) else "raised"))
		if ok and loaded == true then
			table.insert(results, "loaded after " .. tries .. " polls")
			if not CREATE then
				return finish("model loads; CREATE is false, no object made")
			end
			step = 3
		elseif not ok or tries >= LOAD_TRIES then
			return finish("STOP: model did not load in " .. tries .. " polls")
		end
	elseif step == 3 then
		local x, y, z = player_position()
		if x == nil then
			log("no player position; waiting")
			return
		end
		local px, py, pz = (x :: number) + OFFSET, y :: number, z :: number
		log(string.format("CREATE_OBJECT at %.2f %.2f %.2f (player %.2f %.2f %.2f)", px, py, pz, x :: number, y :: number, z :: number))
		local ok, ret = guarded("CREATE_OBJECT", "OBJECT::CREATE_OBJECT", "u64,v3,b,b,i32,b,i32,u64,i32->u64",
			model, px, py, pz, false, true, 0, false, 0, ZERO, 0)
		if not ok then
			return finish("STOP: CREATE_OBJECT raised")
		end
		vise.storage.set("created", "at " .. string.format("%.1f %.1f %.1f", px, py, pz))
		local line = "create returned " .. describe(ret)
		log("CREATE " .. line)
		table.insert(results, line)
		if type(ret) == "string" and vise.native.handle_valid(ret) then
			object = ret
			step = 4
		else
			return finish("LEAK? the return is not a handle: existence cannot be read and nothing can be "
				.. "deleted with a known form. OWNER: is an object visible " .. OFFSET .. " m east of the "
				.. "player? Reload the save to clear it.")
		end
	elseif step == 4 then
		local e = exists(object :: string, "after create")
		log("READBACK after create: exists=" .. tostring(e))
		table.insert(results, "exists after create " .. tostring(e))
		local ok = delete(object :: string)
		log("DELETE (" .. DELETE_FORM .. ") " .. (if ok then "returned" else "raised"))
		table.insert(results, "delete " .. DELETE_FORM .. " " .. (if ok then "returned" else "raised"))
		step = 5
	elseif step == 5 then
		local e = exists(object :: string, "after delete")
		log("READBACK after delete: exists=" .. tostring(e))
		table.insert(results, "exists after delete " .. tostring(e))
		deleted = e == false
		if deleted then
			vise.storage.remove("created")
		end
		finish(if deleted then "DELETE CONFIRMED" else "NOT CONFIRMED: object may remain; reload the save")
	end
end)

vise.on_unload(function(reason: string)
	-- Natives work on "reload" and "removed", not on "shutdown".
	if reason ~= "shutdown" and object ~= nil and not deleted then
		local ok = pcall(delete, object :: string)
		log("unload (" .. reason .. "): delete of the probe object " .. (if ok then "attempted" else "raised")
			.. "; not confirmed, so the next load halts")
	end
	log("unloaded (" .. tostring(reason) .. ")")
end)

log("loaded; steps start in " .. STEP .. " s (model " .. tostring(model) .. ", create " .. tostring(CREATE)
	.. ", delete form " .. DELETE_FORM .. ")")
