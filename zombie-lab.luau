--!strict
-- Zombie lab: one test zombie at a time, to try walks and orders without the whole mod running.
-- Controls: VISE's menu (F4) > Extensions & Custom Menus > Zombie lab. No keys of its own.
--
-- "Grab" takes the nearest person on foot (with play-larp.ps1 -Zombies the street people are the
-- game's zombie characters) and puts it 4 m in front of you, facing you, standing. The walk buttons
-- set its walk style and give it its order again; the order buttons say what it does. Each change
-- is logged in vise.log with "[lab]".
--
-- Natives run only in the tick; the menu only sets wishes (VISE rule: no natives from the menu).
-- Started 2026-12-09 because testing walks on a whole town of zombies meant reloading everything.

local N = vise.native.call

local function call(name: string, sig: string, ...: any): (boolean, ...any)
    return pcall(N, name, sig, ...)
end

local function exists(h: string): boolean
    if not vise.native.handle_valid(h) then
        return false
    end
    local ok, yes = call("ENTITY::DOES_ENTITY_EXIST", "h->b", h)
    return ok and yes == true
end

local function coords(h: string): (boolean, number, number, number)
    local ok, x, y, z = call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", h, true)
    if not ok then
        return false, 0, 0, 0
    end
    return true, x, y, z
end

local function dist(ax: number, ay: number, az: number, bx: number, by: number, bz: number): number
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local nearby_out = buffer.create(64)

local function read_entity_array(): { string }
    local out: { string } = {}
    local lo = buffer.readu32(nearby_out, 0)
    local hi = buffer.readu32(nearby_out, 4)
    local arr = hi * 4294967296 + lo
    if arr < 0x10000 then
        return out
    end
    local header = vise.memory.read(arr, 0x30)
    if header == nil then
        return out
    end
    local count = buffer.readu32(header, 0x10)
    if count == 0 or count > 256 then
        return out
    end
    local items = vise.memory.read(arr + 0x28, count * 16)
    if items == nil then
        return out
    end
    for i = 0, count - 1 do
        local h = buffer.readstring(items, i * 16, 16)
        if vise.native.handle_valid(h) then
            table.insert(out, h)
        end
    end
    return out
end

local function nearby_peds(player: string): { string }
    buffer.fill(nearby_out, 0, 0)
    if not call("PED::GET_PED_NEARBY_PEDS", "h,buf,i32->", player, nearby_out, -1) then
        return {}
    end
    return read_entity_array()
end

local function as_i32(v: number): number
    return if v >= 2147483648 then v - 4294967296 else v
end

---------------------------------------------------------------------------------------------------
-- What can be tried
---------------------------------------------------------------------------------------------------

-- Walk candidates for PED::_SET_PED_WALK_STYLE (ped, u32). What the value is (a clip set, a
-- movement set, an index) is not known: the arcade game's movement set values did nothing visible
-- on the whole town. The lab also tries names hashed with JOAAT, including walks that would be
-- easy to see (drunk, injured): if one of those changes the walk, the native works with names.
type Walk = { name: string, value: number }
local WALKS: { Walk } = {
    { name = "none (the character's own)", value = 0 },
    { name = "arcadezombie male 0x346907ad", value = 0x346907ad },
    { name = "arcadezombie other 0x3cc9ca40", value = 0x3cc9ca40 },
    { name = "arcadezombie shared 0x5ab132a7", value = 0x5ab132a7 },
    { name = "arcadezombie set 0x787fa171", value = 0x787fa171 },
}
for _, n in ipairs({ "zombie", "arcade_zombie", "move_m@zombie", "move_f@zombie", "move_zombie",
    "drunk", "move_m@drunk@verydrunk", "injured", "move_injured_generic", "move_m@injured" }) do
    table.insert(WALKS, { name = "joaat " .. n, value = vise.joaat(n) % 4294967296 })
end

type Order = { name: string }
local ORDERS: { Order } = {
    { name = "Stand" },
    { name = "Walk to me" },
    { name = "Run to me" },
    { name = "Sprint to me" },
    { name = "Wander" },
    { name = "Attack me" },
    { name = "Arcade attack" },
    { name = "Arcade enemy, no order" },
}

-- Fighting styles (2026-12-09). Read from the executable (build 1.0.2.1):
-- PED::_SET_PED_COMBAT_INFO (handler 0x3CD7C40): (ped, u32 name); looks the name up in the combat info
--   table and stores it at +0x17FC of the ped's combat part only if it exists (unknown names: nothing).
-- PED::_SET_PED_MELEE_MOVESET (handler 0x4BD9D10): (ped, u32 moveset, u32 flags); flags & 0x1B | 4,
--   queued as a request. Movesets are the 0x465a84c8 values of the melee personalities.
-- A combat info picks a melee personality (MeleePersonalityIdOverride), which picks movesets.
-- Generated 2026-12-09 from CCombatInfoMgr.xml and the melee personalities (data.rpf 0x1b871000).
local COMBAT_INFOS: { { name: string, melee: string } } = {
    { name = "PLAYER", melee = "" },
    { name = "Player_OpenWorld", melee = "" },
    { name = "Player_HitSquad", melee = "" },
    { name = "BOSS_RAINA", melee = "Boss_Raina" },
    { name = "BOSS_SHACKFIGHT", melee = "Boss_Shackfight" },
    { name = "BOSS_COKEHEAD", melee = "Boss_Cokehead" },
    { name = "ST3_ENEMY_HEAVY", melee = "ST3_Enemy_Heavy" },
    { name = "ST3_ENEMY_LIGHT", melee = "ST3_Enemy_Light" },
    { name = "AGGRO_UNTRAINED", melee = "Aggressive_Untrained" },
    { name = "AGGRO_STRONG", melee = "Aggressive_Average" },
    { name = "AGGRO_MIX", melee = "Aggressive_Average" },
    { name = "DEFAULT", melee = "Default_Weak" },
    { name = "Story_BodyBuilder", melee = "Default_Weak" },
    { name = "Player_Lucia", melee = "" },
    { name = "Player_Jason", melee = "" },
    { name = "Lucia", melee = "AI_Lucia" },
    { name = "Jason", melee = "AI_Jason" },
    { name = "GYM_BRO", melee = "Average_gym_bro" },
    { name = "STANDARD_PED_AGGRESSIVE", melee = "Default_Base" },
    { name = "WEAK_MELEE_STANDARD_PED_AGGRESSIVE", melee = "Aggressive_Untrained" },
    { name = "AVERAGE_MELEE_STANDARD_PED_AGGRESSIVE", melee = "Aggressive_Untrained" },
    { name = "STRONG_MELEE_STANDARD_PED_AGGRESSIVE", melee = "Aggressive_Average" },
    { name = "TRIGGER_HAPPY_SHOPKEEPER", melee = "Default_Base" },
    { name = "CONVINCE_LEGENDS_PED", melee = "Convince_legends_ped" },
    { name = "Dirty_Cop", melee = "" },
    { name = "Law", melee = "" },
    { name = "Law_Surveil", melee = "" },
    { name = "Law_Heli_Combat", melee = "" },
    { name = "Law_Heli_Combat_Missiles", melee = "" },
    { name = "Law_Swat", melee = "" },
    { name = "MILITARY", melee = "" },
    { name = "Law_Swat_Rappel", melee = "" },
    { name = "Police", melee = "Police_standard" },
    { name = "Police_Ambient", melee = "Police_standard" },
    { name = "Police_Ambient_Schlubby", melee = "Police_standard" },
    { name = "Police_Tactical", melee = "Police_standard" },
    { name = "Roadblock", melee = "" },
    { name = "Roadblock_Swat", melee = "" },
    { name = "Roadblock_Tactical", melee = "" },
    { name = "COMBAT_ANIMAL", melee = "" },
    { name = "GANG_FINALCHAPTER", melee = "Gang_Hard" },
    { name = "GANG_GUARDIA", melee = "Gang_Hard" },
    { name = "GANG_KINGFISHERS", melee = "Gang_Hard" },
    { name = "GANG_KOLTANDASSOC", melee = "Gang_Medium" },
    { name = "GANG_M7MARA", melee = "Gang_Hard" },
    { name = "GANG_POLILLANEGRA", melee = "Gang_Hard" },
    { name = "GANG_FAP", melee = "Gang_Medium" },
    { name = "GANG_PTT", melee = "Gang_Medium" },
    { name = "GANG_RUSSIANMAFIA", melee = "Gang_Hard" },
    { name = "GANG_MAFIA", melee = "Gang_Hard" },
    { name = "GANG_SAN4SAN", melee = "Gang_Hard" },
    { name = "GANG_3AMCLUB", melee = "Gang_Medium" },
    { name = "GANG_STANDARD", melee = "Gang_Medium" },
    { name = "GANG_STRONG", melee = "Gang_Hard" },
    { name = "GANG_AVERAGE", melee = "" },
    { name = "GANG_WEAK", melee = "Gang_Easy" },
    { name = "GUARD_TACTICAL", melee = "" },
    { name = "GUARD_PRO", melee = "" },
    { name = "GUARD_AMATEUR", melee = "" },
    { name = "GUARD", melee = "" },
    { name = "CRIMINAL_PED", melee = "" },
    { name = "SKETCHY_PED_AGGRESSIVE", melee = "Aggressive_Mix" },
    { name = "TIMID", melee = "Default_Weak" },
    { name = "SHOUTER", melee = "Default_Weak" },
    { name = "SHOVER", melee = "Default_Weak" },
    { name = "BOUNCER_STRONG", melee = "Aggressive_Average" },
}
local MOVESETS: { { value: number, owner: string } } = {
    { value = 0x7193e883, owner = "0xec896d99 Male" },
    { value = 0xd8f238fd, owner = "0xec896d99 Female" },
    { value = 0x364e54a9, owner = "0x74ff594e Male" },
    { value = 0x14ca226e, owner = "0x74ff594e Female" },
    { value = 0x4f7e43f5, owner = "0x80c742bf Male" },
    { value = 0xf33c55b6, owner = "0x80c742bf Male" },
    { value = 0x05041564, owner = "0x80c742bf Male" },
    { value = 0xb0b44457, owner = "0x80c742bf Female" },
    { value = 0x6e2e05e3, owner = "0xbc040ba7" },
    { value = 0xe9f2e0b4, owner = "0x557209ec Male" },
    { value = 0x6ed4ec8c, owner = "0x557209ec Male" },
    { value = 0x8a992c97, owner = "0x557209ec Male" },
    { value = 0xba632401, owner = "Average_gym_bro" },
    { value = 0xab9c0e59, owner = "0xb97f6b98" },
    { value = 0x99fe3947, owner = "0x6e1e3b5f" },
    { value = 0x692d0ff6, owner = "0x6e1e3b5f" },
    { value = 0x4a749632, owner = "0x6e1e3b5f" },
    { value = 0x8d632a2b, owner = "AI_Lucia" },
    { value = 0x998f5b01, owner = "AI_Jason" },
    { value = 0x60468621, owner = "0xdc0a77ed Male" },
    { value = 0x90431484, owner = "BOSS_RAINA" },
    { value = 0xb4102c2a, owner = "Boss_Shackfight" },
    { value = 0x6225e83c, owner = "BOSS_COKEHEAD" },
    { value = 0x2fb4aca0, owner = "ST3_Enemy_Heavy" },
    { value = 0xaddbd6ed, owner = "ST3_Enemy_Light" },
    { value = 0x47062cea, owner = "0xe15b424f" },
    { value = 0x7d30a04d, owner = "Gang_Easy Male" },
    { value = 0xb8081fe4, owner = "Gang_Easy Female" },
    { value = 0x8ece36b4, owner = "Gang_Medium Male" },
    { value = 0x43e2cf8c, owner = "Gang_Medium Female" },
    { value = 0x0e04fced, owner = "Gang_Hard Male" },
    { value = 0xba894563, owner = "Gang_Hard Male" },
    { value = 0xef999993, owner = "0x4512bc9d" },
    { value = 0x5ce37425, owner = "0x7e20aeb8" },
}
local combat_i = 0   -- 0: not set by the lab
local moveset_i = 0  -- 0: not set by the lab
local want_combat: number? = nil
local want_moveset: number? = nil
local want_arcade: boolean? = nil
local want_fx: { string } = {}

local ZOMBIE_GROUP = vise.joaat("REL_ARCADE_ZOMBIE")
-- What the zombie arcade sets on a zombie that attacks (watched 2026-12-09): the game's own group of the
-- player's enemies, combat movement 1 (ours 0), health 999 of 1000 (the arcade decides deaths itself).
local PLAYER_ENEMY_GROUP = vise.joaat("REL_PLAYER_ENEMY")
local NO_ENTITY = string.rep("\0", 16)
local subject_group: number? = nil

-- Personalities (data.rpf 0x1b871000, CPedModelInfo__PersonalityDataList). arcade_zombie names the
-- animation set "arcadezombie", whose options are arcade_zombie_male / arcade_zombie_female over a
-- base set 0x5ab132a7 (ordinary people: base 0x17562bf5): the game's zombie animations, fights
-- included if any. The zombie characters' definitions name no personality, so they get default.
local PERSONALITIES = {
    { name = "arcade_zombie", value = vise.joaat("arcade_zombie") % 4294967296 },
    { name = "default", value = vise.joaat("default") % 4294967296 },
}
local want_personality: number? = nil

local function personality_of(ped: string): string
    local ok, v = call("PED::_GET_PED_PERSONALITY", "h->u32", ped)
    if not ok then
        return "?"
    end
    for _, p in ipairs(PERSONALITIES) do
        if p.value == v then
            return p.name
        end
    end
    return string.format("0x%08x", v)
end
local UNARMED = vise.joaat("WEAPON_UNARMED")

---------------------------------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------------------------------

local subject: string? = nil
local walk_i = 1
local order_i = 1
local move_rate = 1.0
local status = "no test zombie: Grab one"
local check_walk_at_ms: number? = nil
local now_ms = 0.0

-- Wishes from the menu, acted on in the tick.
local want_grab = false
local want_bring = false
local want_release = false
local want_walk: number? = nil
local want_order: number? = nil
local want_rate: number? = nil

local handle_ref = buffer.create(16)

---------------------------------------------------------------------------------------------------
-- The test zombie
---------------------------------------------------------------------------------------------------

local function give_order(ped: string, player: string)
    local o = ORDERS[order_i].name
    local arcade = string.sub(o, 1, 6) == "Arcade"
    call("PED::SET_PED_MOVE_RATE_OVERRIDE", "h,f32->", ped, move_rate)
    call("TASK::CLEAR_PED_TASKS", "h,b,b->", ped, false, false)
    -- The arcade's settings on for its two orders, ours back for the others.
    call("PED::SET_PED_COMBAT_MOVEMENT", "h,i32->", ped, if arcade then 1 else 0)
    call("PED::SET_PED_MAX_HEALTH", "h,i32->", ped, if arcade then 1000 else 150)
    call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", ped, if arcade then 999 else 150, NO_ENTITY, false, false)
    if arcade then
        call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, PLAYER_ENEMY_GROUP)
    elseif subject_group ~= nil then
        call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, subject_group)
    end
    -- "no order" lets the game decide: the ped may react to events again.
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, o ~= "Arcade enemy, no order")
    if o == "Stand" then
        call("TASK::TASK_STAND_STILL", "h,i32->", ped, -1)
    elseif o == "Walk to me" then
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, 1.5, 1.0)
    elseif o == "Run to me" then
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, 1.5, 2.0)
    elseif o == "Sprint to me" then
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, 1.5, 3.0)
    elseif o == "Wander" then
        call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 10)
    elseif o == "Arcade attack" then
        call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", ped, player, 0, 16, 0, 0)
    elseif o == "Arcade enemy, no order" then
        -- nothing: does an enemy of the player come and fight by itself?
    elseif o == "Attack me" then
        call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, ZOMBIE_GROUP)
        call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", ped, player, 0, 16, 0, 0)
    end
end

local function apply_walk(ped: string)
    local w = WALKS[walk_i]
    if w.value == 0 then
        call("PED::_CLEAR_PED_WALK_STYLE", "h->", ped)
        check_walk_at_ms = nil
        return
    end
    call("STREAMING::REQUEST_CLIP_SET", "i32->", as_i32(w.value))
    call("PED::_SET_PED_WALK_STYLE", "h,u32->", ped, w.value)
    check_walk_at_ms = now_ms + 1000
end

local function place_in_front(ped: string, player: string)
    local ok_p, px, py, pz = coords(player)
    local ok_h, h = call("ENTITY::GET_ENTITY_HEADING", "h->f32", player)
    if not ok_p or not ok_h then
        return
    end
    -- Headings are radians in this game; forward is (-sin h, cos h).
    local x, y = px - math.sin(h) * 4.0, py + math.cos(h) * 4.0
    call("ENTITY::SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", ped, x, y, pz, false, false, false, true, 0.0)
    call("ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, h + math.pi)
end

local function release()
    local ped = subject
    subject = nil
    if ped == nil or not exists(ped) then
        return
    end
    call("PED::SET_PED_MOVE_RATE_OVERRIDE", "h,f32->", ped, 1.0)
    call("PED::_CLEAR_PED_WALK_STYLE", "h->", ped)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, false)
    call("TASK::CLEAR_PED_TASKS", "h,b,b->", ped, false, false)
    buffer.writestring(handle_ref, 0, ped)
    call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_ref)
end

-- Why a nearby ped was not taken, counted for the log.
local skipped_why: { [string]: number } = {}

local function skip(why: string): boolean
    skipped_why[why] = (skipped_why[why] or 0) + 1
    return false
end

local function usable(ped: string, player: string): boolean
    if ped == player then
        return skip("you")
    end
    if not exists(ped) then
        return skip("gone")
    end
    local ok_pl, is_player = call("PED::IS_PED_A_PLAYER", "h->b", ped)
    if ok_pl and is_player then
        return skip("a player")
    end
    local ok_an, animal = call("ENTITY::GET_IS_ANIMAL", "h->b", ped)
    if ok_an and animal then
        return skip("animal")
    end
    local ok_d, dead = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true)
    if ok_d and dead then
        return skip("dead")
    end
    local ok_v, in_car = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
    if ok_v and in_car then
        return skip("in a vehicle")
    end
    return true
end

local function grab(player: string)
    release()
    local ok_p, px, py, pz = coords(player)
    local best: string? = nil
    local best_d = math.huge
    skipped_why = {}
    local near = nearby_peds(player)
    for _, ped in ipairs(near) do
        if usable(ped, player) then
            local ok_c, x, y, z = coords(ped)
            if ok_p and ok_c then
                local d = dist(px, py, pz, x, y, z)
                if d < best_d then
                    best, best_d = ped, d
                end
            end
        end
    end
    if best == nil then
        local parts: { string } = {}
        for why, n in pairs(skipped_why) do
            table.insert(parts, string.format("%d %s", n, why))
        end
        local why = if #parts > 0 then table.concat(parts, ", ") else "none"
        status = string.format("nobody to grab (%d near: %s)", #near, why)
        vise.log(string.format("[lab] grab: %d peds near, skipped: %s", #near, why))
        return
    end
    local ped = best :: string
    subject = ped
    local ok_g, g = call("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    subject_group = if ok_g then g else nil
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", ped, 0, false)
    call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, 46, true)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, UNARMED, true, 0, false, false, 4)
    call("AUDIO::_SET_SPEECH_DISABLED_FOR_PED", "h,b->", ped, true)
    place_in_front(ped, player)
    give_order(ped, player)
    local ok_m, male = call("PED::IS_PED_MALE", "h->b", ped)
    local ok_mo, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
    vise.log(string.format("[lab] grabbed a %s from %.0f m (model %s, personality %s)", if ok_m and male then "man" else "woman",
        best_d, if ok_mo then string.format("0x%x", model) else "?", personality_of(ped)))
end

---------------------------------------------------------------------------------------------------
-- The watcher (the user plays the arcade games; we read what its characters are made of)
---------------------------------------------------------------------------------------------------

-- Each person near the player is described once when first seen (model, personality, group, health,
-- weapon), then a short state line whenever it changes (weapon in
-- hand, fighting, health). The player's own ped and place are logged when they change: the arcade
-- games may hand the player another ped in another place. Lines start with "[watch]".
local watching = false
local want_watch: boolean? = nil
local seen: { [string]: string } = {}       -- ped -> last state line
local last_player = ""
local last_place_ms = 0.0
local watch_next_ms = 0.0
-- No config flag scan: how many flags GET_PED_CONFIG_FLAG takes is not known, and a read past the end
-- could take the game down while the user plays.

local NAMES: { [number]: string } = {}
for _, n in ipairs({ "REL_ARCADE_ZOMBIE", "VICECITY_LOCALS", "PLAYER", "CIVMALE", "CIVFEMALE", "COP", "GANG",
    "WEAPON_UNARMED", "WEAPON_ANIMAL", "WEAPON_MELEE_BAT", "WEAPON_MELEE_CLUB", "WEAPON_MELEE_GOLFCLUB",
    "WEAPON_MELEE_POOLCUE", "WEAPON_MELEE_KNIFE", "WEAPON_MELEE_MACHETE", "WEAPON_MELEE_HAMMER",
    "WEAPONSPEC_ANIMAL_DEFAULT", "arcade_zombie", "default" }) do
    NAMES[vise.joaat(n) % 4294967296] = n
end

-- A short id for a 16-byte handle (FNV-1a over all of it: its first word is the same for everyone).
local function hid(h: string): string
    local x = 2166136261
    for i = 1, #h do
        x = bit32.bxor(x, string.byte(h, i))
        x = (x * 16777619) % 4294967296
    end
    return string.format("%06x", x % 16777216)
end

local function named(v: number): string
    return NAMES[v] or string.format("0x%08x", v)
end

local function int_of(name: string, sig: string, ped: string): number?
    local ok, v = call(name, sig, ped)
    return if ok then v else nil
end

local function state_of(ped: string, player: string): string
    local w = int_of("WEAPON::GET_SELECTED_PED_WEAPON", "h->u32", ped)
    local ok_m, melee = call("PED::IS_PED_IN_MELEE_COMBAT", "h->b", ped)
    local ok_c, combat = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, player)
    local ok_r, ragdoll = call("PED::IS_PED_RAGDOLL", "h->b", ped)
    local hp = int_of("ENTITY::GET_ENTITY_HEALTH", "h->i32", ped)
    return string.format("weapon %s, melee %s, combat %s, ragdoll %s, health %s",
        if w then named(w) else "?", if ok_m then tostring(melee) else "?", if ok_c then tostring(combat) else "?",
        if ok_r then tostring(ragdoll) else "?", if hp then tostring(hp) else "?")
end

local function describe(ped: string, player: string, d: number)
    local model = int_of("ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
    local rel = int_of("PED::GET_PED_RELATIONSHIP_GROUP_HASH", "h->u32", ped)
    local maxhp = int_of("PED::GET_PED_MAX_HEALTH", "h->i32", ped)
    local move = int_of("PED::GET_PED_COMBAT_MOVEMENT", "h->i32", ped)
    local pop = int_of("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->u32", ped)
    local ok_m, male = call("PED::IS_PED_MALE", "h->b", ped)
    local ok_a, animal = call("ENTITY::GET_IS_ANIMAL", "h->b", ped)
    vise.log(string.format("[watch] new %s at %.0f m: %s, model %s, personality %s, group %s, max health %s, combat movement %s, population %s; %s",
        hid(ped), d,
        if ok_a and animal then "animal" elseif ok_m and male then "man" else "woman",
        if model then string.format("0x%x", model) else "?", personality_of(ped), if rel then named(rel) else "?",
        if maxhp then tostring(maxhp) else "?", if move then tostring(move) else "?", if pop then tostring(pop) else "?",
        state_of(ped, player)))
end

local function watch(player: string)
    if player ~= last_player then
        vise.log("[watch] player ped is now " .. hid(player))
        last_player = player
        seen[player] = nil
    end
    local ok_p, px, py, pz = coords(player)
    if ok_p and now_ms >= last_place_ms then
        last_place_ms = now_ms + 5000
        vise.log(string.format("[watch] player at %.1f %.1f %.1f, %s", px, py, pz, state_of(player, player)))
    end
    if now_ms < watch_next_ms then
        return
    end
    watch_next_ms = now_ms + 1000
    for _, ped in ipairs(nearby_peds(player)) do
        if ped ~= player and exists(ped) then
            local st = state_of(ped, player)
            if seen[ped] == nil then
                local ok_c, x, y, z = coords(ped)
                describe(ped, player, if ok_p and ok_c then dist(px, py, pz, x, y, z) else -1)
            elseif seen[ped] ~= st then
                vise.log(string.format("[watch] %s: %s", hid(ped), st))
            end
            seen[ped] = st
        end
    end
end

---------------------------------------------------------------------------------------------------
-- The menu page
---------------------------------------------------------------------------------------------------

local MenuBridge = require("menu_bridge")
local bridge = MenuBridge.new()
-- The click waiting in the command file when this script loads was handled before (by the previous
-- load, or in the previous game): skip that exact command, not every number up to it, because the
-- menu counts clicks from 1 again after a game restart (a remembered count ignored every new click).
local stale_cmd: string? = vise.menu.poll_cmd()
local function poll_menu()
    local raw = vise.menu.poll_cmd()
    if raw == nil or raw == stale_cmd then
        return
    end
    stale_cmd = nil
    local cmd = MenuBridge.parse_command(raw)
    if cmd and cmd.seq < bridge._last_seq then
        bridge._last_seq = 0  -- the menu started counting again
    end
    bridge:dispatch_command_json(raw)
end
-- What the zombie arcade sets on each of its zombies, read with the native-trace plugin while playing
-- it (2026-12-09). Values are the low 32 bits of each argument cell. The two action masks
-- (_SET_PED_MELEE/TARGET_ACTION_DISABLE_MASK) take a pointer to game data, so they are left out.
local ARCADE_BRAWLING_STYLE = 0xb4de951e
local ARCADE_MELEE_ABILITY = 0x0251df52
local ARCADE_COMBAT_INFO = 0x711a4ef3       -- an "Intents" entry with DisableFleeFromMeleeArmedTargetIfNotMeleeArmed
local ARCADE_DAMAGE_PROFILE = 0x10a2ef82    -- Arcade_BeatEmUp_Very_Weak_Enemy_Damage
local ARCADE_DECISION_MAKER = 0x87edb099
local ARCADE_COMBAT_GOAL = 0x215dbf20
local ARCADE_CONFIG_ON = { 0xdd, 0x91, 0x24a, 0x1fa, 0xc5, 0x13, 0x2e1, 0x1be, 0x36, 0x33b }
local ARCADE_CONFIG_OFF = { 0x90 }
local ARCADE_ATTR_ON = { 1, 0x17, 0x10, 0x55, 0x2b, 7, 0x4c, 0x11, 0x76 }
local ARCADE_ATTR_OFF = { 9, 0x66, 0x73, 0xf }

local function apply_arcade(ped: string, full: boolean)
    call("PED::_SET_PED_COMBAT_INFO", "h,u32->", ped, ARCADE_COMBAT_INFO)
    call("PED::_SET_PED_BRAWLING_STYLE", "h,u32->", ped, ARCADE_BRAWLING_STYLE)
    call("PED::_SET_PED_MELEE_ABILITY", "h,u32->", ped, ARCADE_MELEE_ABILITY)
    call("PED::SET_PED_COMBAT_ABILITY", "h,i32->", ped, 1)
    call("PED::_SET_PED_COMBAT_GOAL", "h,u32->", ped, ARCADE_COMBAT_GOAL)
    call("PED::_SET_PED_AI_FLAGS", "h,u32->", ped, 0)
    call("PED::_CLEAR_PED_MELEE_RESPONSE_FLAG", "h,u32->", ped, 3)
    call("PED::_CLEAR_PED_MELEE_RESPONSE_FLAG", "h,u32->", ped, 2)
    call("PED::_SET_PED_BLACKBOARD_HASH", "h,u32,u32,i32->", ped, 0x2aa950c7, 0x5e139a7f, -1)
    if not full then
        return
    end
    call("PED::_SET_DECISION_MAKER_OVERRIDE", "h,u32->", ped, ARCADE_DECISION_MAKER)
    call("PED::_SET_PED_DAMAGE_PROFILE", "h,u32->", ped, ARCADE_DAMAGE_PROFILE)
    for _, f in ipairs(ARCADE_CONFIG_ON) do
        call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, f, true)
    end
    for _, f in ipairs(ARCADE_CONFIG_OFF) do
        call("PED::SET_PED_CONFIG_FLAG", "h,i32,b->", ped, f, false)
    end
    for _, a in ipairs(ARCADE_ATTR_ON) do
        call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, a, true)
    end
    for _, a in ipairs(ARCADE_ATTR_OFF) do
        call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, a, false)
    end
    call("PED::SET_COMBAT_FLOAT", "h,i32,f32->", ped, 0x34, 0.0)
    call("PED::SET_COMBAT_FLOAT", "h,i32,f32->", ped, 0x14, 40.0)
    call("PED::SET_PED_TARGET_LOSS_RESPONSE", "h,i32->", ped, 1)
    call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", ped, 2, true)
    call("PED::SET_PED_CAN_RAGDOLL", "h,b->", ped, false)
    call("PED::SET_RAGDOLL_BLOCKING_FLAGS", "h,u32->", ped, 0x7fff7)
    call("PED::SET_PED_MAX_MOVE_BLEND_RATIO", "h,f32->", ped, 1.2)
    for _, f in ipairs({ 0x10, 0x8000, 0x100 }) do
        call("PED::_SET_PED_DOWNED_FLAG", "h,u32,b->", ped, f, true)
    end
end

-- Effects the zombie arcade used, from the second native-trace run (2026-12-09). Names are known only
-- where a hash matched a word in the game's data.
local ARCADE_TIMECYCLE = 0xcc629573        -- arcade_sur_1_lf
local ARCADE_TIMECYCLE_2 = 0xddc1516d      -- set earlier in the game, name not known
local ARCADE_LIGHTING = 0x7a5a6c19         -- _LOAD_GAME_MODE_LIGHTING_PRESET
local ARCADE_MUSIC = { 0xa0762f1a, 0x4ea75308, 0xe3e6cb2f }        -- TRIGGER_MUSIC_EVENT, in play order
local ARCADE_MUSIC_CANCELLED = { 0xb067e4e3, 0x964deb90, 0xa83b8f6b } -- CANCEL_MUSIC_EVENT at the start
local HAND_SHAKE = 0xec6aa82d              -- hand_shake (SHAKE_CAM at 0.05)
local ARCADE_GLOBAL_SHAKE = 0xa2934624     -- SHAKE_SCRIPT_GLOBAL at 0.75 and 0.25
local ARCADE_PTFX_ASSET = 0x2b910781
local ARCADE_PTFX_AT_COORD = 0xd7111cca    -- looped, played at the arcade map
local ptfx_wait: number? = nil
local ptfx_handle: number? = nil

local ARCADE_FX = {
    { id = "tc", label = "screen look arcade_sur_1_lf", run = function()
        call("GRAPHICS::_SET_TIMECYCLE_MODIFIER_BY_HASH", "u32->", ARCADE_TIMECYCLE)
        call("GRAPHICS::SET_TIMECYCLE_MODIFIER_STRENGTH", "f32->", 1.0)
    end },
    { id = "tc2", label = "screen look 0xddc1516d", run = function()
        call("GRAPHICS::_SET_TIMECYCLE_MODIFIER_BY_HASH", "u32->", ARCADE_TIMECYCLE_2)
        call("GRAPHICS::SET_TIMECYCLE_MODIFIER_STRENGTH", "f32->", 1.0)
    end },
    { id = "tc_off", label = "screen look off", run = function()
        call("GRAPHICS::CLEAR_TIMECYCLE_MODIFIER", "->")
    end },
    { id = "light", label = "arcade lighting preset", run = function()
        call("GRAPHICS::_LOAD_GAME_MODE_LIGHTING_PRESET", "u32->", ARCADE_LIGHTING)
    end },
    { id = "music1", label = "music 1 (at the start)", run = function()
        call("AUDIO::TRIGGER_MUSIC_EVENT", "u32->b", ARCADE_MUSIC[1])
    end },
    { id = "music2", label = "music 2 (mid game)", run = function()
        call("AUDIO::TRIGGER_MUSIC_EVENT", "u32->b", ARCADE_MUSIC[2])
    end },
    { id = "music3", label = "music 3 (later)", run = function()
        call("AUDIO::TRIGGER_MUSIC_EVENT", "u32->b", ARCADE_MUSIC[3])
    end },
    { id = "music_off", label = "music stop", run = function()
        for _, m in ipairs(ARCADE_MUSIC) do
            call("AUDIO::CANCEL_MUSIC_EVENT", "u32->b", m)
        end
        for _, m in ipairs(ARCADE_MUSIC_CANCELLED) do
            call("AUDIO::CANCEL_MUSIC_EVENT", "u32->b", m)
        end
    end },
    { id = "shake_hand", label = "camera hand_shake", run = function()
        call("CAMERA::SHAKE_GAMEPLAY_CAM", "u32,f32->", HAND_SHAKE, 0.5)
    end },
    { id = "shake_hit", label = "camera hit shake", run = function()
        call("CAMERA::SHAKE_GAMEPLAY_CAM", "u32,f32->", ARCADE_GLOBAL_SHAKE, 0.75)
    end },
    { id = "shake_off", label = "camera shake stop", run = function()
        call("CAMERA::STOP_GAMEPLAY_CAM_SHAKING", "b->", true)
    end },
    { id = "ptfx", label = "particle effect 3 m north of me", run = function()
        call("STREAMING::REQUEST_NAMED_PTFX_ASSET", "u32->", ARCADE_PTFX_ASSET)
        ptfx_wait = now_ms + 5000
    end },
    { id = "ptfx_off", label = "particle effect stop", run = function()
        if ptfx_handle ~= nil then
            call("GRAPHICS::STOP_PARTICLE_FX_LOOPED", "i32,b->", ptfx_handle, false)
            call("GRAPHICS::REMOVE_PARTICLE_FX", "i32,b->", ptfx_handle, true)
            ptfx_handle = nil
        end
    end },
}

local page = bridge:add_menu("zombie_lab", "Zombie lab", "One test zombie: try walks and orders on it.")

local function refresh_labels()
    page:set_label("status", "Now: " .. status)
    for i, o in ipairs(ORDERS) do
        page:set_label("order" .. i, (if i == order_i then "> " else "") .. o.name)
    end
    page:set_label("combat_next", "Combat type: " .. (if combat_i > 0 then string.format("%s (%s)", COMBAT_INFOS[combat_i].name, COMBAT_INFOS[combat_i].melee) else "not set") .. "  (next)")
    page:set_label("combat_prev", "Combat type: " .. (if combat_i > 0 then COMBAT_INFOS[combat_i].name else "not set") .. "  (previous)")
    page:set_label("moveset_next", "Melee moveset: " .. (if moveset_i > 0 then string.format("%s 0x%08x", MOVESETS[moveset_i].owner, MOVESETS[moveset_i].value) else "not set") .. "  (next)")
    page:set_label("moveset_prev", "Melee moveset: " .. (if moveset_i > 0 then MOVESETS[moveset_i].owner else "not set") .. "  (previous)")
    page:set_label("rate_up", string.format("Move rate %.2f  (+0.1)", move_rate))
    page:set_label("rate_down", string.format("Move rate %.2f  (-0.1)", move_rate))
end

page:add_action("grab", "Grab a test zombie (nearest on foot)", "Puts it 4 m in front of you, facing you.", function()
    want_grab = true
end)
page:add_action("status", "Now: -", "What the test zombie is doing (updated every second).", function() end)
page:add_action("bring", "Bring it back in front of me", "Puts the test zombie 4 m in front of you again.", function()
    want_bring = true
end)
for i, o in ipairs(ORDERS) do
    page:add_action("order" .. i, o.name, "What the test zombie does; > marks the current order.", function()
        want_order = i
    end)
end
page:add_action("arcade_fight", "Arcade fighting style (brawling style, melee ability, combat info)", "The values the zombie arcade sets on its zombies (traced 2026-12-09), only the fighting part; then the order again.", function()
    want_arcade = false
end)
page:add_action("arcade_full", "Arcade full setup (everything the arcade sets)", "Fighting style plus the arcade's flags, combat attributes, decision maker, ragdoll and downed flags; then the order again.", function()
    want_arcade = true
end)
page:add_action("combat_st3", "Combat type: ST3_ENEMY_LIGHT (Street Trash III)", "Jumps to the arcade enemies' combat type.", function()
    for i, c in ipairs(COMBAT_INFOS) do
        if c.name == "ST3_ENEMY_LIGHT" then
            want_combat = i
        end
    end
end)
page:add_action("combat_next", "Combat type", "The game's combat types (each with its melee personality); then the order again.", function()
    want_combat = combat_i % #COMBAT_INFOS + 1
end)
page:add_action("combat_prev", "Combat type", "The game's combat types, backwards.", function()
    want_combat = if combat_i <= 1 then #COMBAT_INFOS else combat_i - 1
end)
page:add_action("moveset_next", "Melee moveset", "Every melee moveset in the game's data (named by the melee personality that uses it); then the order again.", function()
    want_moveset = moveset_i % #MOVESETS + 1
end)
page:add_action("moveset_prev", "Melee moveset", "Melee movesets, backwards.", function()
    want_moveset = if moveset_i <= 1 then #MOVESETS else moveset_i - 1
end)
page:add_action("rate_up", "Move rate", "How fast its legs move (the game allows 0 to 1.15).", function()
    want_rate = math.min(move_rate + 0.1, 1.15)
end)
page:add_action("rate_down", "Move rate", "How fast its legs move (the game allows 0 to 1.15).", function()
    want_rate = math.max(move_rate - 0.1, 0.1)
end)
-- No walk buttons: the zombie characters walk hunched on their own, and none of 15 values tried with
-- _SET_PED_WALK_STYLE (the arcade set's, joaat of zombie/drunk/injured names) was a clip set the game
-- knows (HAS_CLIP_SET_LOADED false for all, 2026-12-09). apply_walk stays for later tries.
for i, pe in ipairs(PERSONALITIES) do
    page:add_action("pers" .. i, "Personality: " .. pe.name, "Sets the personality (its animation set: arcade_zombie has the game's zombie set), then the order again.", function()
        want_personality = i
    end)
end
for _, fx in ipairs(ARCADE_FX) do
    page:add_action("fx_" .. fx.id, "FX: " .. fx.label, "What the zombie arcade does (native-trace, 2026-12-09); logged as [fx] in vise.log.", function()
        table.insert(want_fx, fx.id)
    end)
end
page:add_toggle("watch", "Watch everyone near me (log)", "For the arcade games: logs each character near you once in full, then when its weapon, fight or health changes ([watch] in vise.log).", false, function(on: boolean)
    want_watch = on
end)
page:add_action("release", "Let it go", "It goes back to being a street person.", function()
    want_release = true
end)
refresh_labels()
bridge:sync(true)

---------------------------------------------------------------------------------------------------
-- The tick
---------------------------------------------------------------------------------------------------

local sync_s = 0.0
local label_s = 0.0

vise.on_tick(function(dt: number)
    local step = if dt > 0 and dt < 0.25 then dt else 1 / 60
    poll_menu()
    sync_s += step
    label_s += step
    if label_s >= 1.0 then
        label_s = 0.0
        refresh_labels()
    end
    if bridge:is_dirty() and sync_s >= 0.25 then
        sync_s = 0.0
        bridge:sync(false)
    end
    if not vise.native.available() then
        return
    end
    now_ms += step * 1000

    local ok, player = call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok or not vise.native.handle_valid(player) then
        return
    end

    if want_watch ~= nil then
        watching = want_watch :: boolean
        want_watch = nil
        seen = {}
        last_player = ""
        vise.log("[watch] " .. (if watching then "on" else "off"))
    end
    if watching then
        watch(player)
    end
    if want_release then
        want_release = false
        release()
        status = "let go; Grab another"
        vise.log("[lab] let go")
    end
    if want_grab then
        want_grab = false
        grab(player)
    end
    local ped = subject
    if ped ~= nil and not exists(ped) then
        subject = nil
        ped = nil
        status = "the test zombie is gone (despawned); Grab another"
    end

    if want_rate ~= nil then
        move_rate = want_rate :: number
        want_rate = nil
        if ped then
            call("PED::SET_PED_MOVE_RATE_OVERRIDE", "h,f32->", ped, move_rate)
        end
        vise.log(string.format("[lab] move rate %.2f", move_rate))
    end
    if want_order ~= nil then
        order_i = want_order :: number
        want_order = nil
        if ped then
            give_order(ped, player)
        end
        vise.log("[lab] order: " .. ORDERS[order_i].name)
    end
    if want_walk ~= nil then
        walk_i = want_walk :: number
        want_walk = nil
        if ped then
            apply_walk(ped)
            give_order(ped, player)
        end
        vise.log("[lab] walk: " .. WALKS[walk_i].name)
    end
    if want_personality ~= nil then
        local pe = PERSONALITIES[want_personality :: number]
        want_personality = nil
        if ped then
            local before = personality_of(ped)
            call("PED::_SET_PED_PERSONALITY", "h,u32->", ped, pe.value)
            give_order(ped, player)
            vise.log(string.format("[lab] personality %s: was %s, now %s", pe.name, before, personality_of(ped)))
        end
    end
    if want_combat ~= nil then
        combat_i = want_combat :: number
        want_combat = nil
        local c = COMBAT_INFOS[combat_i]
        if ped then
            call("PED::_SET_PED_COMBAT_INFO", "h,u32->", ped, vise.joaat(c.name) % 4294967296)
            give_order(ped, player)
        end
        vise.log(string.format("[lab] combat type %s (melee %s)", c.name, c.melee))
        refresh_labels()
    end
    if want_moveset ~= nil then
        moveset_i = want_moveset :: number
        want_moveset = nil
        local m = MOVESETS[moveset_i]
        if ped then
            call("PED::_SET_PED_MELEE_MOVESET", "h,u32,u32->", ped, m.value, 0)
            give_order(ped, player)
        end
        vise.log(string.format("[lab] melee moveset 0x%08x (%s)", m.value, m.owner))
        refresh_labels()
    end
    while #want_fx > 0 do
        local id = table.remove(want_fx, 1)
        for _, fx in ipairs(ARCADE_FX) do
            if fx.id == id then
                local ok_run, err = pcall(fx.run, player)
                vise.log(string.format("[fx] %s%s", fx.label, if ok_run then "" else " failed: " .. tostring(err)))
            end
        end
    end
    if ptfx_wait ~= nil then
        local ok_l, loaded = call("STREAMING::HAS_NAMED_PTFX_ASSET_LOADED", "u32->b", ARCADE_PTFX_ASSET)
        if ok_l and loaded then
            ptfx_wait = nil
            local ok_c, x, y, z = coords(player)
            if ok_c then
                call("GRAPHICS::USE_PARTICLE_FX_ASSET", "u32->", ARCADE_PTFX_ASSET)
                local ok_s, h = call("GRAPHICS::_START_PTFX_LOOPED_AT_COORD", "i32,v3,v3,f32,b,b,b,b,i32->i32",
                    as_i32(ARCADE_PTFX_AT_COORD), x, y + 3, z, 0.0, 0.0, 0.0, 1.0, false, false, false, false, 0)
                if ok_s then
                    ptfx_handle = h
                end
                vise.log(string.format("[fx] particle effect 0x%08x started 3 m north of you: %s", ARCADE_PTFX_AT_COORD, tostring(h)))
            end
        elseif now_ms > (ptfx_wait :: number) then
            ptfx_wait = nil
            vise.log("[fx] particle asset did not load in 5 s")
        end
    end
    if want_arcade ~= nil then
        local full = want_arcade :: boolean
        want_arcade = nil
        if ped then
            apply_arcade(ped, full)
            give_order(ped, player)
        end
        vise.log("[lab] arcade " .. (if full then "full setup" else "fighting style") .. " applied")
    end
    if want_bring then
        want_bring = false
        if ped then
            place_in_front(ped, player)
            give_order(ped, player)
        end
    end

    if ped == nil then
        return
    end
    if check_walk_at_ms ~= nil and now_ms >= (check_walk_at_ms :: number) then
        check_walk_at_ms = nil
        local w = WALKS[walk_i]
        local ok_l, loaded = call("STREAMING::HAS_CLIP_SET_LOADED", "i32->b", as_i32(w.value))
        vise.log(string.format("[lab] walk %s: clip set %s", w.name,
            if not ok_l then "check failed" elseif loaded then "loaded" else "NOT loaded (the game doesn't know it as a clip set)"))
    end
    if label_s == 0.0 then
        local ok_p, px, py, pz = coords(player)
        local ok_c, x, y, z = coords(ped)
        local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
        if ok_p and ok_c then
            status = string.format("%s, %.0f m away, %.1f m/s, personality %s", ORDERS[order_i].name,
                dist(px, py, pz, x, y, z), if ok_s then speed else 0, personality_of(ped))
        end
    end
end)

vise.on_unload(function(_reason: string)
    release()
end)

vise.log("[lab] loaded: VISE's menu (F4) > Extensions & Custom Menus > Zombie lab")
