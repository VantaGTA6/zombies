-- Vanta Vehicle Access - phase 1 of the survival stack.
--
-- 7  toggle the traffic-density system
-- Vehicle access experiment uses top-row 4; NUMPAD8 remains Super Powers only
-- 9  damage that car (engine, body, one tyre) to test the maintenance loop
-- 6  repair it
-- 4  one-shot unlock of the vehicle being entered (within 4 m)
-- NUMPAD5 remains Super Powers only
--
-- Feedback is a game notice toast. The VISE overlay draw_text path renders
-- nothing on this install, so it is not used.
--
-- Measured on build 1.0.2.1: vehicle health is normalised 0..1, and a setter only
-- lands on the next tick. Reading back in the same tick returns the previous value,
-- which is why every write below is followed by a deferred read.

local VERSION = "0.14.9"

local DEFAULT_DENSITY = 0.0
local DEFAULT_PED_DENSITY = 0.2
local DEFAULT_LOCK = 1

local READ_DELAY = 0.25

-- How far away a car still counts as "the one I am standing next to". 20 m because
-- GET_CLOSEST_VEHICLE measures to the vehicle's origin, which for a long truck or a
-- trailer is metres behind the door you are standing at.
local SEARCH_RADIUS = 20.0
-- The block sweep: a grid of query points around the player, each covering
-- SWEEP_STEP metres. 3x3 points covers roughly a 90 m square for 9 native calls.
local SWEEP_RADIUS = 36.0
local SWEEP_STEP = 18.0

-- GET_CLOSEST_VEHICLE's last argument is a filter flag word. 70 means "every
-- vehicle class" in GTA V and is the value used here, but this build may read
-- it differently, so 0 ("no filter") is tried as a fallback and whichever one
-- answered is remembered.
local FLAG_CANDIDATES = { 70, 0 }

-- Optional: the shared in-game console page (F4). When it is missing the mod still works
-- and everything goes to vise.log alone.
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

-- A visible marker, not only the toast: the toast disappears and the log is what proves
-- when a test actually ran.
local function step(msg: string)
    log("== " .. msg)
end

local function read_number(key: string, fallback: number): number
    local v = vise.storage.get(key)
    return if type(v) == "number" then v else fallback
end

local density = read_number("density", DEFAULT_DENSITY)
local ped_density = read_number("ped_density", DEFAULT_PED_DENSITY)
local lock_value = read_number("lock", DEFAULT_LOCK)
local search_flags = read_number("search_flags", FLAG_CANDIDATES[1])

-- true = the car must be hotwired before it starts. The mod wants the opposite: every car
-- is ready to drive. Kept configurable for anyone testing the original behaviour.
local needs_hotwire = vise.storage.get("needs_hotwire")
if type(needs_hotwire) ~= "boolean" then
    needs_hotwire = false
end

-- Default OFF. Density zero and "a car to unlock" contradict each other: clearing the
-- streets removes the only vehicles GET_CLOSEST_VEHICLE can find. The street clear is a
-- deliberate choice now, never a side effect of loading the mod.
local enabled = vise.storage.get("enabled")
if type(enabled) ~= "boolean" then
    enabled = false
end

local GameUI = nil
do
    local ok, m = pcall(require, "game_ui")
    if ok and type(m) == "table" then
        GameUI = m
    end
end

-- A HUD notice, not GameUI.hint. The hint surface draws its own W/S/E/D navigation
-- footer and swallows the keyboard, which broke steering while driving. A notice
-- is a passive toast: it appears, expires, and never takes input.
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

local key_toggle = bind(0x37)
local key_cap_test = bind(0x31)
local key_probe = bind("NUMPAD8")
local key_damage = bind(0x39)
local key_repair = bind(0x36)
local key_sweep = bind(0x34)
local key_diag = bind("NUMPAD5")
local key_api = bind(0x33)

local function call(name: string, sig: string, ...): (boolean, any)
    return pcall(vise.native.call, name, sig, ...)
end

-- Deferred work: setters land one tick later, so reads are queued instead of being
-- taken immediately and reported as stale numbers.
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

-- Traffic-only policy, informed by Kali's zombie mod (credited in probes/vehicle-targeting-1.0.2.1.md).
-- No pedestrian overrides, no deletion, preserve parked vehicles.
-- VISE zones-pathfind-scripts RE: bDisableVehicles, bDisablePeds.
-- This is scoped to the active game script thread; global effectiveness is unverified.
local cap_test = false
local function set_cap_test(on: boolean): boolean
    local ok,err
    if on then
        ok,err = call("0x577DA37A39233D5C", "b,b->", true, false)
    else
        ok,err = call("0x1ADD715E436F420B", "->")
    end
    if not ok then
        vise.log("[vehicle-access] ROAD ERROR "..tostring(err))
        return false
    end
    cap_test = on
    vise.log(if on then "[vehicle-access] ROAD TEST ON vehicles=true peds=false; sweep and frame overrides paused" else "[vehicle-access] ROAD TEST OFF enable returned")
    notify(if on then "Road population test ON; 1 to restore." else "Road population test OFF; previous mode restored.")
    return true
end

local traffic_reported = false
local function apply_density()
    local a,e1 = call("VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    local b,e2 = call("VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
    local c,e3 = call("0x48E24B3273B0167D", "f32->", 0.0)
    local d,e4 = call("VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 1.0)
    if not (a and b and c and d) then
        enabled = false
        vise.storage.set("enabled", false)
        vise.log("[vehicle-access] TRAFFIC ERROR; override disabled: "..tostring(e1).." / "..tostring(e2).." / "..tostring(e3).." / "..tostring(e4))
    elseif not traffic_reported then
        traffic_reported = true
        vise.log("[vehicle-access] TRAFFIC setters returned: general=0 random=0 roads=0 parked=1; actual spawn behavior pending")
    end
end

local function player_ped(): (string?, number, number, number)
    local ok_ped, ped = call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok_ped or not vise.native.handle_valid(ped) then
        return nil, 0.0, 0.0, 0.0
    end
    -- GET_ENTITY_COORDS is used by super_powers.luau on this same build with this
    -- exact shape, including the bool, so h,b->v3 is already proven here.
    local ok_pos, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok_pos or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        return ped, 0.0, 0.0, 0.0
    end
    return ped, x, y, z
end

local function valid_handle(h: any): boolean
    return type(h) == "string" and vise.native.handle_valid(h)
end

-- GET_VEHICLE_PED_IS_USING takes (ped, bool); the VISE vehicle_helpers module uses the
-- same h,b->h shape, so this is confirmed by two independent sources. It only answers
-- while the player is inside a car.
local function vehicle_ped_is_using(ped: string): string?
    local ok_veh, veh = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not ok_veh or not valid_handle(veh) then
        return nil
    end
    local ok_ex, exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", veh)
    if not ok_ex or exists ~= true then
        return nil
    end
    return veh
end

local function closest_vehicle_at(x: number, y: number, z: number, radius: number): string?
    local flags = search_flags
    local ok, veh = call("VEHICLE::GET_CLOSEST_VEHICLE", "v3,f32,u64,i32->h", x, y, z, radius, 0, flags)
    if (not ok or not valid_handle(veh)) then
        for _, alt in FLAG_CANDIDATES do
            if alt ~= flags then
                local ok_alt, veh_alt = call(
                    "VEHICLE::GET_CLOSEST_VEHICLE", "v3,f32,u64,i32->h", x, y, z, radius, 0, alt
                )
                if ok_alt and valid_handle(veh_alt) then
                    if alt ~= search_flags then
                        search_flags = alt
                        vise.storage.set("search_flags", alt)
                        log("closest-vehicle filter flag: " .. tostring(alt) .. " answered")
                    end
                    return veh_alt
                end
            end
        end
        return nil
    end
    return veh
end

-- The car the player is in wins; otherwise the closest one on the street. This is the
-- whole point of the rewrite: being on foot is the normal case when you want a car.
local function target_vehicle(): (string?, string)
    local ped, x, y, z = player_ped()
    if ped == nil then
        return nil, "No player ped yet."
    end
    local inside = vehicle_ped_is_using(ped)
    if inside ~= nil then
        return inside, "your car"
    end
    local near = closest_vehicle_at(x, y, z, SEARCH_RADIUS)
    if near ~= nil then
        return near, "the nearest car"
    end
    return nil, string.format("No car within %.0f m.", SEARCH_RADIUS)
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

local function unlock(veh: string)
    call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", veh, lock_value)
    call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", veh, needs_hotwire)
end

-- Diagnostic surface. vise.log is not being flushed on this build, so the toast is the
-- only channel that actually reaches the player: everything the probe learns has to fit
-- in a notice.
local function shorten(v: any): string
    local t = type(v)
    if t == "nil" then
        return "nil"
    elseif t == "string" then
        if #v <= 12 then
            return "s:" .. v
        end
        return "h#" .. string.sub(v, 1, 8)
    elseif t == "number" then
        return string.format("%.6g", v)
    end
    return t
end

-- Hex, not raw: a handle is a binary string, and a null handle is sixteen zero bytes
-- that render as nothing at all. Printing the bytes is what separates "no vehicle" from
-- "the call itself failed".
local function hexhead(v: any): string
    if type(v) ~= "string" then
        return shorten(v)
    end
    local out = {}
    for i = 1, math.min(#v, 8) do
        out[#out + 1] = string.format("%02X", string.byte(v, i))
    end
    return table.concat(out, "")
end

local function probe_call(label: string, sig: string, ...): string
    local ok, a = pcall(vise.native.call, label, sig, ...)
    if not ok then
        return "ERR(" .. string.sub(tostring(a), 1, 40) .. ")"
    end
    local ok_ex, exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", a)
    local tail = if ok_ex then tostring(exists) else "?"
    return hexhead(a) .. "|ex=" .. tail
end

-- Measured 2026-12-10: a 300 m query returned a real, existing vehicle while 10 m and
-- 40 m returned a null handle, with the player standing beside a truck. So the native
-- works and something about the sphere does not. Sweeping radii and reporting the
-- returned vehicle's distance from the player says which: if the 300 m hit is the truck
-- two metres away, small radii are broken; if it is a car in the next district, the
-- search is not centred on the player at all.
local RADII = { 5.0, 10.0, 20.0, 40.0, 80.0, 150.0, 300.0 }

local function distance_to(veh: string, px: number, py: number, pz: number): number
    local ok, cx, cy, cz = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", veh, true)
    if not ok or type(cx) ~= "number" then
        return -1.0
    end
    local dx, dy, dz = cx - px, cy - py, cz - pz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- v0.14.2 observed a valid existing entity 1.50 m away during entry.
-- v0.14.3 isolates door unlocking; no hotwire setter or health changes.
local enter_test_used = false
local enter_retry_at = 0.0
local function diagnose()
    if clock < enter_retry_at then return end
    if enter_test_used then
        vise.log("[vehicle-access] UNLOCK test already used; no repeat")
        return
    end
    local ped, px, py, pz = player_ped()
    if ped == nil then
        vise.log("[vehicle-access] UNLOCK no player; not attempted")
        return
    end
    enter_test_used = true
    vise.log("[vehicle-access] UNLOCK BEGIN entering h,b->h false")
    local ok, veh = call("PED::GET_VEHICLE_PED_IS_ENTERING", "h,b->h", ped, false)
    if not ok then
        vise.log("[vehicle-access] UNLOCK ENTER ERROR " .. tostring(veh))
        notify("UNLOCK ENTER ERROR")
        return
    end
    if not valid_handle(veh) then
        enter_test_used = false
        enter_retry_at = clock + 0.5
        vise.log("[vehicle-access] UNLOCK ENTER NULL; no write; manual retry allowed")
        notify("Try entering the vehicle, then press 4 again")
        return
    end
    local ok_ex, exists = call("ENTITY::DOES_ENTITY_EXIST", "h->b", veh)
    local ok_type, isveh = false, false
    if ok_ex and exists == true then
        ok_type, isveh = call("ENTITY::IS_ENTITY_A_VEHICLE", "h->b", veh)
    end
    if not ok_type or isveh ~= true then
        vise.log("[vehicle-access] UNLOCK INVALID VEHICLE; no write")
        return
    end
    local ok_pos, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", veh, true)
    if not ok_pos or type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        vise.log("[vehicle-access] UNLOCK COORD ERROR; no write")
        return
    end
    if px == 0 and py == 0 and pz == 0 then
        vise.log("[vehicle-access] UNLOCK PLAYER COORD ERROR; no write")
        return
    end
    local dx,dy,dz = x-px,y-py,z-pz
    local dist = math.sqrt(dx*dx+dy*dy+dz*dz)
    vise.log(string.format("[vehicle-access] UNLOCK TARGET distance=%.2fm",dist))
    if not (dist >= 0 and dist <= 4.0) then
        vise.log("[vehicle-access] UNLOCK OUT OF RANGE; no write")
        return
    end
    local ok_lock, err = call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", veh, 1)
    if not ok_lock then
        vise.log("[vehicle-access] UNLOCK SETTER ERROR " .. tostring(err))
        notify("UNLOCK SETTER ERROR")
        return
    end
    vise.log("[vehicle-access] UNLOCK SETTER RETURNED; door behavior not yet verified")
    notify("Unlock requested; check door")
end

local function probe_api()
    local parts = {}
    local groups = { "menu", "ui", "gameui", "input", "storage", "log", "native" }
    for _, g in groups do
        local t = vise[g]
        if type(t) == "table" then
            local keys = {}
            for k in pairs(t) do keys[#keys + 1] = tostring(k) end
            table.sort(keys)
            parts[#parts + 1] = g .. "(" .. #keys .. "):" .. table.concat(keys, ",")
        else
            parts[#parts + 1] = g .. "=" .. type(t)
        end
    end
    for _, s in parts do notify(s) end
end
local function probe_and_unlock()
    step("NUMPAD8 pressed, density " .. tostring(enabled) .. " (false = streets populated)")
    local veh, what = target_vehicle()
    if veh == nil then
        notify(what)
        log("unlock skipped: " .. what)
        return
    end
    unlock(veh)
    defer(READ_DELAY, function()
        report(veh, "Unlocked " .. what, "")
    end)
end

-- A scrapped car: engine and body damaged, one tyre flat. Not low enough to catch fire,
-- because a burned wreck is not what the maintenance loop needs to demonstrate.
local function damage_vehicle()
    local veh, what = target_vehicle()
    if veh == nil then
        notify(what)
        return
    end
    -- Both units are normalised 0..1: passing 600 clamps to 1.0 (measured: no damage at
    -- all). But 0.6 is already fatal in this build - the engine dies, then burns. So a
    -- wounded-but-drivable car lives at 0.9, and the wreck threshold is far higher than
    -- in GTA V, where 0.6 was perfectly healthy.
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
    -- Per-part setters rather than SET_VEHICLE_FIXED: the parts economy will repair one
    -- part at a time, and this keeps the same shape.
    call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", veh, 1.0)
    call("VEHICLE::SET_VEHICLE_BODY_HEALTH", "h,f32->", veh, 1.0)
    for i = 0, 3 do
        call("VEHICLE::SET_VEHICLE_TYRE_FIXED", "h,i32->", veh, i)
    end
    -- Broken-off parts have no dedicated reset native: SET_VEHICLE_FIXED is the only
    -- path that reattaches them. Numeric health is still set per part above, so a
    -- real parts system can repair one piece without calling this.
    call("VEHICLE::SET_VEHICLE_FIXED", "h->", veh)
    defer(READ_DELAY, function()
        report(veh, "Repaired " .. what, "")
    end)
end

-- Unlock every car on the block. GET_CLOSEST_VEHICLE always answers with the single
-- closest vehicle and has no "skip these handles" argument, so the sweep queries a
-- grid of points around the player and de-duplicates by handle instead.
local function sweep_block()
    local _, x, y, z = player_ped()
    if x == 0.0 and y == 0.0 and z == 0.0 then
        notify("No player position yet.")
        return
    end
    local seen: { [string]: boolean } = {}
    local count = 0
    local steps = math.floor(SWEEP_RADIUS / SWEEP_STEP)
    for ix = -steps, steps do
        for iy = -steps, steps do
            local veh = closest_vehicle_at(x + ix * SWEEP_STEP, y + iy * SWEEP_STEP, z, SWEEP_STEP + 4.0)
            if veh ~= nil then
                local key = tostring(veh)
                if not seen[key] then
                    seen[key] = true
                    unlock(veh)
                    count += 1
                end
            end
        end
    end
    if count == 0 then
        notify("No cars found on the block.")
    else
        notify(string.format("Unlocked %d car(s) around you.", count))
    end
    log(string.format("sweep: %d car(s), flags %d", count, search_flags))
end

local traffic_sweep_tick
do
-- Traffic removal experiment, informed by Kali's zombie mod (credited in probes/vehicle-targeting-1.0.2.1.md).
-- 2: read-only classification. 8: remove ONE eligible occupied vehicle.
-- Integrated controller; automatic mode follows Vehicle Access key 7.
local clock=0
local next_at=0
local pending=nil
local disabled=false
local removed=0
local last_summary=-10
local function log(s: string) vise.log("[vehicle-access] SWEEP "..s) end
local function call(n: string,s: string,...) return pcall(vise.native.call,n,s,...) end
local function finite(n: any): boolean return type(n)=="number" and n==n and math.abs(n)<1000000 end
local function valid(h: any): boolean return type(h)=="string" and vise.native.handle_valid(h) end
local function exists(h: any): boolean
    if not valid(h) then return false end
    local a,b=call("ENTITY::DOES_ENTITY_EXIST","h->b",h)
    return a and b==true
end
local function nearby(ped: string)
    local dest=buffer.create(64)
    local ok,err=call("PED::GET_PED_NEARBY_VEHICLES","h,buf->",ped,dest)
    if not ok then log("ARRAY ERROR "..tostring(err)); disabled=true; return nil end
    local addr=buffer.readu32(dest,4)*4294967296+buffer.readu32(dest,0)
    if addr<65536 or addr>=140737488355328 or addr%8~=0 then return nil end
    local a,h=pcall(vise.memory.read,addr,0x30)
    if not a or typeof(h)~="buffer" or buffer.len(h)<0x30 then return nil end
    local n=buffer.readu32(h,0x10)
    if n==0 then return {} end
    if n>256 then log("ARRAY count out of range"); return nil end
    local b,items=pcall(vise.memory.read,addr+0x28,n*16)
    if not b or typeof(items)~="buffer" or buffer.len(items)<n*16 then return nil end
    local out,seen={},{}
    for i=0,n-1 do
        local v=buffer.readstring(items,i*16,16)
        if valid(v) and not seen[v] then seen[v]=true; table.insert(out,v) end
    end
    return out
end
local function ambient_ped(p: string): boolean
    local a,isplayer=call("PED::IS_PED_A_PLAYER","h->b",p)
    local b,pop=call("ENTITY::GET_ENTITY_POPULATION_TYPE","h->u32",p)
    return a and isplayer==false and b and type(pop)=="number" and pop>=1 and pop<=6
end
local function classify(v: string,ped: string,mine: any,entering: any)
    if v==mine or v==entering then return "protected" end
    if not exists(v) then return "invalid" end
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
    if not valid(driver) then return "empty" end
    if not exists(driver) or driver==ped or not ambient_ped(driver) then return "protected" end
    local g,seats=call("VEHICLE::GET_VEHICLE_MODEL_NUMBER_OF_SEATS","u64->i32",model)
    if not g or type(seats)~="number" or seats<1 or seats>16 or seats%1~=0 then return "unknown" end
    for i=0,seats-2 do
        local q,occ=call("VEHICLE::GET_PED_IN_VEHICLE_SEAT","h,i32->h",v,i)
        if not q then return "unknown" end
        if valid(occ) and (not exists(occ) or occ==ped or not ambient_ped(occ)) then return "protected" end
    end
    return "eligible"
end
local function run(remove: boolean, auto: boolean)
    if disabled or pending~=nil or clock<next_at then return end
    next_at=clock+1
    local a,ped=call("PLAYER::PLAYER_PED_ID","->h")
    if not a or not exists(ped) then log("NO PLAYER"); return end
    local b,mine=call("PED::GET_VEHICLE_PED_IS_USING","h,b->h",ped,false)
    local c,entering=call("PED::GET_VEHICLE_PED_IS_ENTERING","h,b->h",ped,false)
    if not b or not c then log("PLAYER VEHICLE QUERY ERROR"); disabled=true; return end
    local ok,px,py,pz=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",ped,true)
    if not ok or not (finite(px) and finite(py) and finite(pz)) then return end
    if not auto then log(if remove then "MANUAL DELETE BEGIN" else "PREVIEW BEGIN") end
    local list=nearby(ped)
    if list==nil then log("ARRAY unavailable; no deletion"); return end
    local counts={eligible=0,empty=0,protected=0,unknown=0,invalid=0}
    local target=nil
    local best=math.huge
    for _,v in ipairs(list) do
        local status=classify(v,ped,mine,entering)
        counts[status]+=1
        if status=="eligible" then
            local q,x,y,z=call("ENTITY::GET_ENTITY_COORDS","h,b->v3",v,true)
            if q and finite(x) and finite(y) and finite(z) then
                local dx,dy,dz=x-px,y-py,z-pz
                local dist=math.sqrt(dx*dx+dy*dy+dz*dz)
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
    local del,why=call("VEHICLE::DELETE_VEHICLE","buf->",ref)
    if not del then log("DELETE ERROR "..tostring(why)); disabled=true; return end
    pending={h=target,at=clock+0.25}
    log("DELETE RETURNED; awaiting existence check")
end
traffic_sweep_tick = function(dt: number, automatic: boolean): boolean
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
    if not modified and vise.input.just_pressed(0x32) then run(false,false)
    elseif not modified and vise.input.just_pressed(0x38) then run(true,false)
    elseif automatic then run(true,true) end
    return not disabled
end
log("integrated v0.3; 7=auto with density; 2=preview; 8=manual")
end

if not vise.native.available() then
    log("native runtime unavailable, nothing to do")
    return
end

vise.on_tick(function(dt: number)
    clock += dt

    if key_cap_test() then
        set_cap_test(not cap_test)
    elseif key_toggle() then
        if cap_test and not set_cap_test(false) then return end
        traffic_reported = false
        enabled = not enabled
        vise.storage.set("enabled", enabled)
        if enabled then
            notify("Traffic suppression and automatic NPC vehicle sweep ON. 7 to restore.")
        else
            notify("Traffic density normal again.")
        end
    elseif key_damage() then
        damage_vehicle()
    elseif key_repair() then
        repair_vehicle()
    elseif key_sweep() then
        diagnose()
    elseif key_api() then
        probe_api()
    end

    if enabled and not cap_test then
        apply_density()
    end

    if Console ~= nil and type(Console.tick) == "function" then
        Console.tick(dt)
    end

    if not traffic_sweep_tick(dt, enabled and not cap_test) and enabled then
        enabled = false
        vise.storage.set("enabled", false)
        vise.log("[vehicle-access] TRAFFIC automatic mode disabled after sweep error")
    end
    run_pending()
end)

log("ready v" .. VERSION .. " | density " .. tostring(density) .. " | enabled " .. tostring(enabled))
