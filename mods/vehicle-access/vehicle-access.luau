-- Vanta Vehicle Access v0.15 - phase 1 of the survival stack.
--
-- Top-row digits only. NUMPAD5/NUMPAD8, SPACE and F2 belong to super_powers.luau, F4/Insert to
-- vise-menu, F10 to the ui_kit Mods page (key map: docs/MODDING-NOTES.md).
--
--   4  unlock: the car you are entering (within 4 m), otherwise the nearest vehicle within 6 m
--   9  damage your car, or the nearest one on foot (engine, body, one tyre)
--   6  repair it
--   2  read-only classification of nearby NPC vehicles
--   8  remove ONE eligible occupied NPC vehicle (nearest, 3-45 m)
--   7  traffic suppression: frame density overrides + automatic removal. OFF at every load.
--   1  road-population test (T-202): one timed baseline / disabled / restored run
--
-- Feedback is a game notice toast plus vise.log. The VISE overlay draw_text path renders
-- nothing on this install, so it is not used.
--
-- Measured on build 1.0.2.1: vehicle health is normalised 0..1, and a setter only lands on the
-- next tick. Reading back in the same tick returns the previous value, which is why every write
-- below is followed by a deferred read.

local VERSION = "0.15.0"

local READ_DELAY = 0.25

-- SET_VEHICLE_DOORS_LOCKED value that opened a locked car in game (ledger L-004, L-019). Other
-- values of the enum were never swept.
local LOCK_UNLOCKED = 1

-- Distances are from the player to the vehicle's origin. While entering, 4 m is the limit used
-- since v0.14.3 (measured 1.50-1.60 m). On foot the origin of a long vehicle can be metres away
-- from its door, so the nearest-vehicle search allows a little more.
local ENTRY_RANGE = 4.0
local NEAR_RANGE = 6.0

-- T-202 road-population test: fixed windows, in seconds of script time.
local ROAD_BASELINE = 90
local ROAD_DISABLED = 150
local ROAD_RESTORED = 90
local ROAD_BUCKET = 15
local ROAD_LATE = 60 -- the last part of the disabled window, compared with the baseline rate
local ROAD_MIN_BASELINE = 4 -- fewer occupied arrivals than this in the baseline: inconclusive
local ROAD_MAX_MOVE = 10.0 -- metres from the start point before the run is aborted

-- Optional: the shared in-game console page. When it is missing the mod still works and
-- everything goes to vise.log alone.
local Console = nil
do
    local ok, m = pcall(require, "vanta_console")
    if ok and type(m) == "table" and type(m.log) == "function" then
        Console = m
    end
end

local function log(msg: string)
    if Console ~= nil then
        Console.log("[vehicle-access] " .. msg)
    else
        vise.log("[vehicle-access] " .. msg)
    end
end

-- A HUD notice, not GameUI.hint. The hint surface draws its own W/S/E/D navigation footer and
-- swallows the keyboard, which broke steering while driving (L-102). A notice is a passive
-- toast: it appears, expires, and never takes input (L-104).
local function notify(text: string): boolean
    if type(vise.gameui) == "table" then
        local ok, id = pcall(vise.gameui.notice, "tip", "", text, nil, 6)
        if ok and type(id) == "number" then
            log("notice: " .. text)
            return true
        end
    end
    log("no feedback channel: " .. text)
    return false
end

local MenuBridge = nil
do
    local ok, mb = pcall(require, "menu_bridge")
    if ok and type(mb) == "table" and type(mb.bind_key) == "function" then
        MenuBridge = mb
    end
end

local function bind(key: string | number)
    if MenuBridge ~= nil then
        return MenuBridge.bind_key(key, {})
    end
    return function(): boolean
        return vise.input.just_pressed(key)
    end
end

local key_road_test = bind(0x31) -- 1
local key_unlock = bind(0x34) -- 4
local key_repair = bind(0x36) -- 6
local key_toggle = bind(0x37) -- 7
local key_damage = bind(0x39) -- 9
-- 2 and 8 are read by the traffic sweep below.

-- Automatic removal always starts OFF (T-201). A value persisted by an earlier session is
-- ignored, so a test never starts with removal running by accident, as happened in T-104.
local enabled = false
local stored_enabled = vise.storage.get("enabled")
if stored_enabled ~= false then
    pcall(vise.storage.set, "enabled", false)
end

-- Native helpers ------------------------------------------------------------------------------

local function call(name: string, sig: string, ...): (boolean, ...any)
    return pcall(vise.native.call, name, sig, ...)
end

local function finite(n: any): boolean
    return type(n) == "number" and n == n and math.abs(n) < 1000000
end

local function valid_handle(h: any): boolean
    return type(h) == "string" and vise.native.handle_valid(h)
end

local function entity_exists(h: any): boolean
    if not valid_handle(h) then
        return false
    end
    local ok, ex = call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
    return ok and ex == true
end

local function is_vehicle(h: any): boolean
    if not entity_exists(h) then
        return false
    end
    local ok, v = call("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", h)
    return ok and v == true
end

-- GET_ENTITY_COORDS h,b->v3: the same shape super_powers.luau uses on this build.
local function coords(h: string): (boolean, number, number, number)
    local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
    if not ok or not (finite(x) and finite(y) and finite(z)) then
        return false, 0.0, 0.0, 0.0
    end
    return true, x, y, z
end

local function distance(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- The player ped and its position; nil when either is not available yet.
local function player(): (string?, number, number, number)
    local ok_ped, ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok_ped or not valid_handle(ped) then
        return nil, 0.0, 0.0, 0.0
    end
    local ok, x, y, z = coords(ped)
    if not ok or (x == 0 and y == 0 and z == 0) then
        return nil, 0.0, 0.0, 0.0
    end
    return ped, x, y, z
end

-- GET_VEHICLE_PED_IS_USING (h,b->h), ledger L-005: answers while the player is inside a car,
-- and possibly while getting in.
local function vehicle_ped_is_using(ped: string): string?
    local ok, veh = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not ok or not entity_exists(veh) then
        return nil
    end
    return veh
end

-- PED::GET_PED_NEARBY_VEHICLES (h,buf->), ledger L-006 and L-018. The native writes a pointer to
-- a managed array: count at +0x10, 16-byte handles from +0x28 (layout credited to Kali's zombie
-- mod in probes/vehicle-targeting-1.0.2.1.md). Returns the handles, or nil and a reason; the
-- third value is true only when the native call itself failed.
local function nearby_vehicles(ped: string): ({ string }?, string?, boolean)
    local dest = buffer.create(64)
    local ok, err = call("PED::GET_PED_NEARBY_VEHICLES", "h,buf->", ped, dest)
    if not ok then
        return nil, tostring(err), true
    end
    local addr = buffer.readu32(dest, 4) * 4294967296 + buffer.readu32(dest, 0)
    if addr < 65536 or addr >= 140737488355328 or addr % 8 ~= 0 then
        return nil, "array pointer out of range", false
    end
    local a, head = pcall(vise.memory.read, addr, 0x30)
    if not a or typeof(head) ~= "buffer" or buffer.len(head) < 0x30 then
        return nil, "array header unreadable", false
    end
    local n = buffer.readu32(head, 0x10)
    if n == 0 then
        return {}, nil, false
    end
    if n > 256 then
        return nil, "array count out of range", false
    end
    local b, items = pcall(vise.memory.read, addr + 0x28, n * 16)
    if not b or typeof(items) ~= "buffer" or buffer.len(items) < n * 16 then
        return nil, "array items unreadable", false
    end
    local out, seen = {}, {}
    for i = 0, n - 1 do
        local v = buffer.readstring(items, i * 16, 16)
        if valid_handle(v) and not seen[v] then
            seen[v] = true
            table.insert(out, v)
        end
    end
    return out, nil, false
end

-- The nearest vehicle to the player from the nearby list, by distance only: not "the one in
-- front" (L-022). Returns the vehicle within `range` (or nil), the nearest distance seen
-- (math.huge when none) and a reason when the list was unavailable.
local function nearest_vehicle(ped: string, px: number, py: number, pz: number, range: number): (string?, number, string?)
    local list, why = nearby_vehicles(ped)
    if list == nil then
        return nil, math.huge, why
    end
    local best: string? = nil
    local best_d = math.huge
    for _, v in list do
        if is_vehicle(v) then
            local ok, x, y, z = coords(v)
            if ok then
                local d = distance(x, y, z, px, py, pz)
                if d < best_d then
                    best, best_d = v, d
                end
            end
        end
    end
    if best_d > range then
        return nil, best_d, nil
    end
    return best, best_d, nil
end

-- Deferred work: setters land one tick later, so reads are queued instead of being taken
-- immediately and reported as stale numbers.
local clock = 0.0
local pending_at: number? = nil
local pending_fn: (() -> ())? = nil

local function defer(delay: number, fn: () -> ())
    pending_at = clock + delay
    pending_fn = fn
end

local function run_pending()
    if pending_at == nil or clock < pending_at then
        return
    end
    local fn = pending_fn
    pending_at = nil
    pending_fn = nil
    if fn ~= nil then
        fn()
    end
end

-- Key 4: unlock -------------------------------------------------------------------------------

-- VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS (h->i32): static evidence only, from the VISE v0.4.0
-- upstream docs (natives-verified-1.0.2.1.md, re-deep vehicle-physics-controls); first runtime
-- use here (ledger L-025). What each value means on this build is not established, so the raw
-- number is logged before and after the setter.
local function lock_status(veh: string): string
    local ok, v = call("VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS", "h->i32", veh)
    if not ok then
        return "error"
    end
    return tostring(v)
end

local unlock_ready_at = 0.0
local unlock_count = 0

-- 1. the car the player is entering (GET_VEHICLE_PED_IS_ENTERING, L-003/L-019), within 4 m;
-- 2. otherwise, on foot, the nearest vehicle within 6 m from the nearby list (L-006).
-- No limit per load: repeat unlocks are part of the T-201 evidence.
local function unlock_vehicle()
    if clock < unlock_ready_at then
        return
    end
    unlock_ready_at = clock + 0.5
    vise.log("[vehicle-access] UNLOCK BEGIN")
    local ped, px, py, pz = player()
    if ped == nil then
        vise.log("[vehicle-access] UNLOCK no player position; not attempted")
        return
    end
    local veh: string? = nil
    local source = ""
    local dist = 0.0
    local ok_enter, entering = call("PED::GET_VEHICLE_PED_IS_ENTERING", "h,b->h", ped, false)
    if not ok_enter then
        vise.log("[vehicle-access] UNLOCK ENTER ERROR " .. tostring(entering))
    elseif is_vehicle(entering) then
        local ok, x, y, z = coords(entering)
        if ok then
            local d = distance(x, y, z, px, py, pz)
            if d <= ENTRY_RANGE then
                veh, source, dist = entering, "entering", d
            else
                vise.log(string.format("[vehicle-access] UNLOCK ENTERING OUT OF RANGE %.2fm; trying nearest", d))
            end
        end
    end
    if veh == nil then
        if vehicle_ped_is_using(ped) ~= nil then
            vise.log("[vehicle-access] UNLOCK SKIPPED player is in (or getting into) a vehicle")
            notify("You are in or getting into a car: press 4 again during the entry.")
            return
        end
        local near, d, why = nearest_vehicle(ped, px, py, pz, NEAR_RANGE)
        if near == nil then
            local seen = if d < math.huge then string.format("%.2fm", d) else "none"
            vise.log(string.format("[vehicle-access] UNLOCK NO TARGET within %.1fm (nearest %s)%s",
                NEAR_RANGE, seen, if why ~= nil then "; " .. why else ""))
            notify(string.format("No car within %.0f m.", NEAR_RANGE))
            return
        end
        veh, source, dist = near, "nearest", d
    end
    local target: string = veh :: string
    local before = lock_status(target)
    vise.log(string.format("[vehicle-access] UNLOCK TARGET source=%s distance=%.2fm lock_status=%s", source, dist, before))
    local ok_lock, err = call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", target, LOCK_UNLOCKED)
    if not ok_lock then
        vise.log("[vehicle-access] UNLOCK SETTER ERROR " .. tostring(err))
        notify("Unlock failed: setter error.")
        return
    end
    unlock_count += 1
    vise.log(string.format("[vehicle-access] UNLOCK SETTER RETURNED value=%d count=%d", LOCK_UNLOCKED, unlock_count))
    defer(READ_DELAY, function()
        local after = if entity_exists(target) then lock_status(target) else "gone"
        log(string.format("UNLOCK READBACK source=%s lock_status %s -> %s; check the door", source, before, after))
        if source == "entering" then
            notify("Unlocked the car you are entering: check the door.")
        else
            notify(string.format("Unlocked the nearest car (%.1f m): check the door.", dist))
        end
    end)
end

-- Keys 9 and 6: condition --------------------------------------------------------------------

-- The car the player is in wins; on foot, the nearest vehicle within 6 m.
local function target_vehicle(): (string?, string)
    local ped, px, py, pz = player()
    if ped == nil then
        return nil, "No player position yet."
    end
    local inside = vehicle_ped_is_using(ped)
    if inside ~= nil then
        return inside, "your car"
    end
    local near, d = nearest_vehicle(ped, px, py, pz, NEAR_RANGE)
    if near ~= nil then
        return near, string.format("the nearest car (%.1f m)", d)
    end
    return nil, string.format("No car within %.0f m.", NEAR_RANGE)
end

local function report(veh: string, prefix: string, suffix: string)
    local ok_e, engine = call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", veh)
    local ok_b, body = call("VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32", veh)
    local ok_p, parts = call("VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS", "h->i32", veh)
    local ok_t, any_tyre = call("VEHICLE::_IS_VEHICLE_ANY_TYRE_BURST", "h->b", veh)
    if not (ok_e and ok_b and ok_p) then
        notify(prefix .. ": condition read failed.")
        return
    end
    local tyre = if ok_t and any_tyre == true then "a tyre is burst" else "tyres ok"
    log(string.format("%s | engine %.2f | body %.2f | parts %d | %s", prefix, engine, body, parts, tyre))
    notify(string.format("%s: engine %.0f%% | body %.0f%% | broken parts %d | %s%s",
        prefix, engine * 100.0, body * 100.0, parts, tyre, suffix))
end

-- A scrapped car: engine and body damaged, one tyre flat. Values unchanged since v0.14; why the
-- read-back differs from the write on VISE 0.4.0 is task T-205 (ledger L-020).
local function damage_vehicle()
    local veh, what = target_vehicle()
    if veh == nil then
        notify(what)
        return
    end
    -- Both units are normalised 0..1: passing 600 clamps to 1.0 (measured: no damage at all),
    -- and 0.6 was fatal in an earlier run (L-007).
    call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", veh, 0.9)
    call("VEHICLE::SET_VEHICLE_BODY_HEALTH", "h,f32->", veh, 0.85)
    call("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", veh, 0, true, 1.0)
    defer(READ_DELAY, function()
        report(veh, "Damaged " .. what, " - 6 to repair")
    end)
end

local function repair_vehicle()
    local veh, what = target_vehicle()
    if veh == nil then
        notify(what)
        return
    end
    -- Per-part setters rather than only SET_VEHICLE_FIXED: the parts economy will repair one
    -- part at a time, and this keeps the same shape.
    call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", veh, 1.0)
    call("VEHICLE::SET_VEHICLE_BODY_HEALTH", "h,f32->", veh, 1.0)
    for i = 0, 3 do
        call("VEHICLE::SET_VEHICLE_TYRE_FIXED", "h,i32->", veh, i)
    end
    -- Broken-off parts have no dedicated reset native: SET_VEHICLE_FIXED is the only path that
    -- reattaches them (L-009).
    call("VEHICLE::SET_VEHICLE_FIXED", "h->", veh)
    defer(READ_DELAY, function()
        report(veh, "Repaired " .. what, "")
    end)
end

-- Key 7: frame density overrides (L-011: they do not stop spawning on their own) -------------

local traffic_reported = false
local function apply_density()
    local a, e1 = call("VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    local b, e2 = call("VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    local c, e3 = call("0x48E24B3273B0167D", "f32->", 0.0)
    local d, e4 = call("VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 1.0)
    if not (a and b and c and d) then
        enabled = false
        pcall(vise.storage.set, "enabled", false)
        vise.log("[vehicle-access] TRAFFIC ERROR; override disabled: " .. tostring(e1) .. " / " .. tostring(e2)
            .. " / " .. tostring(e3) .. " / " .. tostring(e4))
    elseif not traffic_reported then
        traffic_reported = true
        vise.log("[vehicle-access] TRAFFIC setters returned: general=0 random=0 roads=0 parked=1; actual spawn behavior pending")
    end
end

-- Keys 2 and 8, and the automatic removal of key 7 -------------------------------------------

local traffic_sweep_tick
do
-- Traffic removal, informed by Kali's zombie mod (credited in probes/vehicle-targeting-1.0.2.1.md).
-- 2: read-only classification. 8: remove ONE eligible occupied vehicle.
-- Automatic mode follows key 7.
local clock=0
local next_at=0
local pending=nil
local disabled=false
local removed=0
local last_summary=-10
local function log(s: string) vise.log("[vehicle-access] SWEEP "..s) end
local function ambient_ped(p: string): boolean
    local a,isplayer=call("PED::IS_PED_A_PLAYER","h->b",p)
    local b,pop=call("ENTITY::GET_ENTITY_POPULATION_TYPE","h->u32",p)
    return a and isplayer==false and b and type(pop)=="number" and pop>=1 and pop<=6
end
local function classify(v: string,ped: string,mine: any,entering: any)
    if v==mine or v==entering then return "protected" end
    if not entity_exists(v) then return "invalid" end
    local a,isveh=call("ENTITY::IS_ENTITY_A_VEHICLE","h->b",v)
    if not a or isveh~=true then return "invalid" end
    local b,pop=call("ENTITY::GET_ENTITY_POPULATION_TYPE","h->u32",v)
    if not b or type(pop)~="number" or pop<1 or pop>6 then return "protected" end
    local c,model=call("ENTITY::GET_ENTITY_MODEL","h->u64",v)
    if not c or model==nil then return "unknown" end
    local d,train=call("VEHICLE::IS_THIS_MODEL_A_TRAIN","u64->b",model)
    local e,class=call("VEHICLE::GET_VEHICLE_CLASS","h->u32",v)
    if not d or not e or type(class)~="number" or train~=false or class==21 then return "protected" end
    local f,driver=call("VEHICLE::GET_PED_IN_VEHICLE_SEAT","h,i32->h",v,-1)
    if not f then return "unknown" end
    if not valid_handle(driver) then return "empty" end
    if not entity_exists(driver) or driver==ped or not ambient_ped(driver) then return "protected" end
    local g,seats=call("VEHICLE::GET_VEHICLE_MODEL_NUMBER_OF_SEATS","u64->i32",model)
    if not g or type(seats)~="number" or seats<1 or seats>16 or seats%1~=0 then return "unknown" end
    for i=0,seats-2 do
        local q,occ=call("VEHICLE::GET_PED_IN_VEHICLE_SEAT","h,i32->h",v,i)
        if not q then return "unknown" end
        if valid_handle(occ) and (not entity_exists(occ) or occ==ped or not ambient_ped(occ)) then return "protected" end
    end
    return "eligible"
end
local function run(remove: boolean, auto: boolean)
    if disabled or pending~=nil or clock<next_at then return end
    next_at=clock+1
    local a,ped=call("PLAYER::PLAYER_PED_ID","->h")
    if not a or not entity_exists(ped) then log("NO PLAYER"); return end
    local b,mine=call("PED::GET_VEHICLE_PED_IS_USING","h,b->h",ped,false)
    local c,entering=call("PED::GET_VEHICLE_PED_IS_ENTERING","h,b->h",ped,false)
    if not b or not c then log("PLAYER VEHICLE QUERY ERROR"); disabled=true; return end
    local ok,px,py,pz=coords(ped)
    if not ok then return end
    if not auto then log(if remove then "MANUAL DELETE BEGIN" else "PREVIEW BEGIN") end
    local list,why,fatal=nearby_vehicles(ped)
    if fatal then log("ARRAY ERROR "..tostring(why)); disabled=true end
    if list==nil then log("ARRAY unavailable; no deletion ("..tostring(why)..")"); return end
    local counts={eligible=0,empty=0,protected=0,unknown=0,invalid=0}
    local target=nil
    local best=math.huge
    for _,v in ipairs(list) do
        local status=classify(v,ped,mine,entering)
        counts[status]+=1
        if status=="eligible" then
            local q,x,y,z=coords(v)
            if q then
                local dist=distance(x,y,z,px,py,pz)
                if dist<best and (not remove or (dist>=3 and dist<=45)) then target=v; best=dist end
            end
        end
    end
    if not auto or clock-last_summary>=10 then
        log(string.format("SCAN total=%d eligible=%d empty=%d protected=%d unknown=%d invalid=%d removed=%d",#list,counts.eligible,counts.empty,counts.protected,counts.unknown,counts.invalid,removed))
        last_summary=clock
    end
    if target==nil then if not auto then log("NO ELIGIBLE VEHICLE IN RANGE") end; return end
    log(string.format("NEAREST NPC VEHICLE %.2fm",best))
    if not remove then return end
    if best>45 or best<3 then log("SKIP distance outside 3-45m"); return end
    if classify(target,ped,mine,entering)~="eligible" then log("RECHECK FAILED"); return end
    log(if auto then "AUTO DELETE BEGIN one vehicle" else "DELETE BEGIN one vehicle")
    local own,err=call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY","h,b,b->",target,true,true)
    if not own then log("CLAIM ERROR "..tostring(err)); disabled=true; return end
    local ref=buffer.create(16)
    buffer.writestring(ref,0,target)
    local del,reason=call("VEHICLE::DELETE_VEHICLE","buf->",ref)
    if not del then log("DELETE ERROR "..tostring(reason)); disabled=true; return end
    pending={h=target,at=clock+0.25}
    log("DELETE RETURNED; awaiting existence check")
end
-- keys_on=false while the road test runs: 2 and 8 are ignored so nothing is removed mid-measure.
traffic_sweep_tick = function(dt: number, automatic: boolean, keys_on: boolean): boolean
    clock+=dt
    if pending and clock>=pending.at then
        local a,b=call("ENTITY::DOES_ENTITY_EXIST","h->b",pending.h)
        if a and b==false then removed+=1; log("DELETE CONFIRMED total="..tostring(removed))
        else log("DELETE NOT CONFIRMED; stopped"); disabled=true end
        pending=nil
    end
    if disabled then return false end
    if not vise.native.available() then return true end
    local modified=vise.input.is_down("CTRL") or vise.input.is_down("SHIFT") or vise.input.is_down("ALT")
    local p2=not modified and vise.input.just_pressed(0x32)
    local p8=not modified and vise.input.just_pressed(0x38)
    if (p2 or p8) and not keys_on then log("keys 2/8 ignored while the road test runs")
    elseif p2 then run(false,false)
    elseif p8 then run(true,false)
    elseif automatic then run(true,true) end
    return not disabled
end
log("integrated v0.4; 7=auto with density; 2=preview; 8=manual; shared nearby list")
end

-- Key 1: road-population test (T-202) ---------------------------------------------------------
--
-- Question: does POPULATION::DISABLE_AMBIENT_ROAD_POPULATION stop NPC vehicles at the source?
-- Arguments (true, false) = bDisableVehicles, bDisablePeds per the VISE re-deep docs (static);
-- VISE also documents the effect as scoped to the active script thread. ENABLE_AMBIENT_ROAD_
-- POPULATION takes no arguments. Ledger L-013.
--
-- One controlled run, three fixed windows at the same spot, player on foot and still:
--   baseline 90 s (nothing changed), disabled 150 s, restored 90 s.
-- Instrument: the nearby-vehicle list (L-006), sampled once a second. A handle not seen before in
-- this run is an arrival; an arrival with a driver is the spawn proxy. Key 7's overrides and the
-- automatic removal stay off for the whole run, and keys 2/8 are ignored. The run aborts, and
-- restores, on key 1, if the player moves more than 10 m, or gets into a vehicle.
-- Decision rule, fixed before the run (probes/vehicle-targeting-1.0.2.1.md):
--   inconclusive  if the baseline has fewer than 4 occupied arrivals;
--   effect        if occupied arrivals in the last 60 s of the disabled window are at most a
--                 quarter of the baseline rate over 60 s;
--   restored      if the restored window has at least half the baseline's occupied arrivals.

local road_state = "idle" -- idle | baseline | disabled | restored | done
local road_disabled_now = false -- true from a DISABLE that returned until an ENABLE that returned
local road_disable_called = false -- once true, another run needs a new game launch
local road_t = 0.0
local road_next_sample = 0.0
local road_seen: { [string]: boolean } = {}
local road_x, road_y, road_z = 0.0, 0.0, 0.0
local road_phase: any = nil
local road_bucket: any = nil
local road_results: { [string]: any } = {}

local function road_log(s: string)
    vise.log("[vehicle-access] ROAD " .. s)
end

local function road_running(): boolean
    return road_state == "baseline" or road_state == "disabled" or road_state == "restored"
end

local function road_new_phase(name: string, duration: number)
    road_phase = {
        name = name, duration = duration, samples = 0, failed = 0, present_sum = 0,
        new = 0, occupied = 0, empty = 0, late_occupied = 0, pop = {}, moved = 0.0,
    }
    road_bucket = { ends = ROAD_BUCKET, samples = 0, present_sum = 0, new = 0, occupied = 0, empty = 0, moved = 0.0 }
    road_t = 0.0
    road_next_sample = 1.0
    road_state = name
end

local function pop_summary(pop: { [string]: number }): string
    local keys = {}
    for k in pairs(pop) do
        table.insert(keys, k)
    end
    table.sort(keys)
    local parts = {}
    for _, k in keys do
        table.insert(parts, k .. ":" .. tostring(pop[k]))
    end
    return if #parts > 0 then table.concat(parts, ",") else "none"
end

local function road_close_bucket()
    local b = road_bucket
    local avg = if b.samples > 0 then b.present_sum / b.samples else 0
    road_log(string.format("BUCKET %s t=%ds samples=%d present_avg=%.1f new=%d occupied=%d empty=%d moved_max=%.1fm",
        road_phase.name, b.ends, b.samples, avg, b.new, b.occupied, b.empty, b.moved))
    road_bucket = { ends = b.ends + ROAD_BUCKET, samples = 0, present_sum = 0, new = 0, occupied = 0, empty = 0, moved = 0.0 }
end

local function road_log_phase(p: any, partial: boolean)
    local avg = if p.samples > 0 then p.present_sum / p.samples else 0
    road_log(string.format("PHASE %s%s %.0fs samples=%d failed=%d present_avg=%.1f new=%d occupied=%d empty=%d last%ds_occupied=%d pop=%s moved_max=%.1fm",
        p.name, if partial then " (partial)" else "", math.min(road_t, p.duration), p.samples, p.failed, avg,
        p.new, p.occupied, p.empty, ROAD_LATE, p.late_occupied, pop_summary(p.pop), p.moved))
end

local function road_restore(why: string): boolean
    if not road_disabled_now then
        return true
    end
    local ok, err = call("POPULATION::ENABLE_AMBIENT_ROAD_POPULATION", "->")
    if not ok then
        road_log("ENABLE ERROR " .. tostring(err) .. "; restart the game to be sure traffic is back")
        notify("Road test: restoring traffic FAILED. Restart the game.")
        return false
    end
    road_disabled_now = false
    road_log("ENABLE returned (" .. why .. ")")
    return true
end

local function road_abort(reason: string)
    local phase = road_state
    road_log_phase(road_phase, true)
    road_state = "done"
    road_log(string.format("RUN ABORTED in %s at %.0fs: %s", phase, road_t, reason))
    road_restore("abort")
    if road_disable_called then
        notify("Road test aborted: " .. reason .. ". Relaunch the game before another run.")
    else
        notify("Road test aborted: " .. reason .. ". Nothing was changed; 1 starts again.")
        road_state = "idle"
    end
end

local function road_verdict(): string
    local b = road_results.baseline
    local d = road_results.disabled
    local r = road_results.restored
    local base = b.occupied
    if base < ROAD_MIN_BASELINE then
        return string.format("INCONCLUSIVE baseline occupied arrivals %d < %d; pick a busier road", base, ROAD_MIN_BASELINE)
    end
    local expected = base * ROAD_LATE / ROAD_BASELINE
    local effect_max = expected / 4
    local restore_min = base / 2
    local effect = d.late_occupied <= effect_max
    local restored = r.occupied >= restore_min
    local label = if effect and restored then "SUPPORTS"
        elseif effect then "SUPPORTS BUT NOT RESTORED (restart the game)"
        else "DOES NOT SUPPORT"
    return string.format("%s baseline=%d disabled_last%ds=%d (expected %.1f, effect if <= %.1f) restored=%d (restored if >= %.1f)",
        label, base, ROAD_LATE, d.late_occupied, expected, effect_max, r.occupied, restore_min)
end

local function road_end_phase()
    if road_bucket.samples > 0 then
        road_close_bucket()
    end
    local p = road_phase
    road_results[p.name] = p
    road_log_phase(p, false)
    if p.name == "baseline" then
        road_disable_called = true
        local ok, err = call("POPULATION::DISABLE_AMBIENT_ROAD_POPULATION", "b,b->", true, false)
        if not ok then
            road_state = "done"
            road_log("DISABLE ERROR " .. tostring(err) .. "; run stopped")
            notify("Road test: the disable call failed. See vise.log.")
            return
        end
        road_disabled_now = true
        road_log("DISABLE returned vehicles=true peds=false")
        notify(string.format("Road test: road population OFF for %d s. Stay still; 1 aborts.", ROAD_DISABLED))
        road_new_phase("disabled", ROAD_DISABLED)
    elseif p.name == "disabled" then
        road_restore("end of disabled window")
        notify(string.format("Road test: traffic restored, last %d s of measuring.", ROAD_RESTORED))
        road_new_phase("restored", ROAD_RESTORED)
    else
        road_state = "done"
        local verdict = road_verdict()
        log("ROAD VERDICT " .. verdict)
        local word = string.match(verdict, "^(%u[%u ]*%u)") or "see vise.log"
        notify("Road test done: " .. word .. ". Copy vise.log now.")
    end
end

-- One sample: returns an abort reason, or nil.
local function road_sample(): string?
    local ped, px, py, pz = player()
    if ped == nil then
        return "no player position"
    end
    if vehicle_ped_is_using(ped) ~= nil then
        return "player got into a vehicle"
    end
    local moved = distance(px, py, pz, road_x, road_y, road_z)
    if moved > ROAD_MAX_MOVE then
        return string.format("player moved %.1f m from the start point", moved)
    end
    local p, b = road_phase, road_bucket
    p.moved = math.max(p.moved, moved)
    b.moved = math.max(b.moved, moved)
    local list, why, fatal = nearby_vehicles(ped)
    if list == nil then
        if fatal then
            return "nearby list error: " .. tostring(why)
        end
        p.failed += 1
        return nil
    end
    p.samples += 1
    b.samples += 1
    p.present_sum += #list
    b.present_sum += #list
    local late = road_t > p.duration - ROAD_LATE
    for _, v in list do
        if not road_seen[v] then
            road_seen[v] = true
            local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", v, -1)
            local ok_p, pop = call("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->u32", v)
            local pop_key = if ok_p and type(pop) == "number" then tostring(pop) else "?"
            p.new += 1
            b.new += 1
            p.pop[pop_key] = (p.pop[pop_key] or 0) + 1
            if ok_d and valid_handle(driver) then
                p.occupied += 1
                b.occupied += 1
                if late then
                    p.late_occupied += 1
                end
            else
                p.empty += 1
                b.empty += 1
            end
        end
    end
    return nil
end

local function road_start()
    if road_disable_called then
        road_log("NOT STARTED: already run in this game session; relaunch the game (one variable per launch)")
        notify("Road test already run. Relaunch the game to run it again.")
        return
    end
    local ped, px, py, pz = player()
    if ped == nil then
        notify("Road test: no player position yet.")
        return
    end
    if vehicle_ped_is_using(ped) ~= nil then
        road_log("NOT STARTED: player is in a vehicle")
        notify("Road test: get out of the car first.")
        return
    end
    local list, why = nearby_vehicles(ped)
    if list == nil then
        road_log("NOT STARTED: nearby list unavailable (" .. tostring(why) .. ")")
        notify("Road test: nearby vehicle list unavailable.")
        return
    end
    if enabled then
        enabled = false
        pcall(vise.storage.set, "enabled", false)
        log("automatic removal and density overrides OFF for the road test")
    end
    road_seen = {}
    for _, v in list do
        road_seen[v] = true
    end
    road_x, road_y, road_z = px, py, pz
    road_results = {}
    road_new_phase("baseline", ROAD_BASELINE)
    road_log(string.format("RUN BEGIN baseline=%ds disabled=%ds restored=%ds bucket=%ds start=(%.1f,%.1f,%.1f) present=%d; removal and overrides off",
        ROAD_BASELINE, ROAD_DISABLED, ROAD_RESTORED, ROAD_BUCKET, px, py, pz, #list))
    notify(string.format("Road test: baseline %d s. Stand still near traffic; 1 aborts.", ROAD_BASELINE))
end

local function road_tick(dt: number)
    if not road_running() then
        return
    end
    -- Capped so a long pause or a slow tick does not skip a whole bucket.
    road_t += math.min(dt, 1.0)
    if road_t >= road_next_sample then
        road_next_sample = road_t + 1.0
        local reason = road_sample()
        if reason ~= nil then
            road_abort(reason)
            return
        end
    end
    if road_t >= road_bucket.ends then
        road_close_bucket()
    end
    if road_t >= road_phase.duration then
        road_end_phase()
    end
end

-- Lifecycle -----------------------------------------------------------------------------------

if not vise.native.available() then
    log("native runtime unavailable, nothing to do")
    return
end

-- The cross-script restore bus: the listener only sets a flag, the tick below does the work,
-- because natives run only on the tick (VISE luau-cookbook, "Clean Cleanup").
local restore_requested = false
if type(vise.events) == "table" and type(vise.events.on) == "function" then
    pcall(vise.events.on, "vise.mods.restore_all", function(_payload: any)
        restore_requested = true
    end)
end

-- Natives run in unload handlers for "reload" and "removed", which happen on the script tick;
-- not for "shutdown", when the game is closing anyway (VISE luau-cookbook). A failed enable here
-- is only logged: restart the game in that case.
if type(vise.on_unload) == "function" then
    vise.on_unload(function(reason: string)
        if reason == "shutdown" or not road_disabled_now then
            return
        end
        local ok = pcall(vise.native.call, "POPULATION::ENABLE_AMBIENT_ROAD_POPULATION", "->")
        vise.log("[vehicle-access] ROAD ENABLE on unload (" .. reason .. ") " .. (if ok then "returned" else "FAILED"))
    end)
end

vise.on_tick(function(dt: number)
    clock += dt

    if restore_requested then
        restore_requested = false
        if road_running() then
            road_abort("vise.mods.restore_all")
        end
        if enabled then
            enabled = false
            pcall(vise.storage.set, "enabled", false)
            notify("Traffic density normal again.")
        end
        log("restore_all handled")
    end

    if key_road_test() then
        if road_running() then
            road_abort("key 1 pressed")
        else
            road_start()
        end
    elseif key_toggle() then
        if road_running() then
            log("key 7 ignored while the road test runs")
            notify("Road test running: 7 is ignored. 1 aborts the test.")
        else
            traffic_reported = false
            enabled = not enabled
            pcall(vise.storage.set, "enabled", enabled)
            if enabled then
                notify("Traffic suppression and automatic NPC vehicle sweep ON. 7 to restore.")
            else
                notify("Traffic density normal again.")
            end
        end
    elseif key_damage() then
        damage_vehicle()
    elseif key_repair() then
        repair_vehicle()
    elseif key_unlock() then
        unlock_vehicle()
    end

    local testing = road_running()
    if enabled and not testing then
        apply_density()
    end

    if Console ~= nil and type(Console.tick) == "function" then
        Console.tick(dt)
    end

    if not traffic_sweep_tick(dt, enabled and not testing, not testing) and enabled then
        enabled = false
        pcall(vise.storage.set, "enabled", false)
        vise.log("[vehicle-access] TRAFFIC automatic mode disabled after sweep error")
    end
    road_tick(dt)
    run_pending()
end)

log("ready v" .. VERSION .. " | automatic removal OFF at load"
    .. (if stored_enabled == true then " (stored true ignored)" else "") .. " | road test idle")
