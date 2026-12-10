--!strict
-- Zombies on VISE, version 1: the population first.
--
-- The world keeps its people but loses its traffic and its police; every ambient person near the
-- player becomes one of the dead. The dead wander and mind their own business until they notice
-- the player: a shot brings those within SHOT_RANGE, a sprint those within SPRINT_RANGE, anyone
-- closer than NEAR_RANGE notices anyway. Far enough away, they give up and wander again.
--
-- Nothing is deleted and no population is cleared: the game's own spawning fills the streets, and
-- this script only changes who the people are and what they do. (Clearing peds while the density
-- was 0 is what ended the game in VISE's menu, run larp-vise-1.)
--
-- Install: copy it to the game's scripts\ folder (next to VISE), which VISE watches and reloads on save.

---------------------------------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------------------------------

-- No keys of its own: the mod's controls are a "Zombies" page in VISE's trainer menu (F4, Extensions &
-- Custom Menus), so nothing clashes with other mods' keys (F10 was taken, 2026-12-09). VISE's own overlay
-- (vise.ui windows and HUD text) is not drawn under larp; the trainer menu is. The page talks to the
-- trainer through VISE's menu bridge (scripts\lib\menu_bridge.luau, VISE's, MIT).

-- The arcade zombies' walk on every zombie. The game's movement set "arcadezombie" (personality data,
-- 001b871000) gives men 0x346907ad and everyone else 0x3cc9ca40 beside a shared 0x5ab132a7; which of these
-- PED::_SET_PED_WALK_STYLE takes is not known yet, so the menu offers the candidates (2026-12-09).
local ZOMBIE_WALKS = {
    { name = "arcadezombie per sex (0x346907ad / 0x3cc9ca40)", male = 0x346907ad, other = 0x3cc9ca40 },
    { name = "arcadezombie shared (0x5ab132a7)", male = 0x5ab132a7, other = 0x5ab132a7 },
    { name = "the set's name (arcadezombie)", male = 0x787fa171, other = 0x787fa171 },
    { name = "the character's own walk", male = 0, other = 0 },
}
local walk_mode = 4  -- off: none of the candidates changed the walk in game (2026-12-09)

local PED_DENSITY = 2.0        -- ambient people (all of whom become zombies); the game allows 0..3
local SCENARIO_DENSITY = 0.0   -- people at scenario spots (benches, chats, phones, dog walks): none, the dead
                               -- do not keep up pedestrian life (user, 2026-12-09); 0..1
local PARKED_DENSITY = 1.0     -- parked cars stay
local TRAFFIC_DENSITY = 0.0    -- moving traffic: none

local SHOT_RANGE = 80.0        -- metres: a shot is heard this far
local SPRINT_RANGE = 25.0      -- a sprint is heard this far
local NEAR_RANGE = 8.0         -- anyone this close notices the player
local SIGHT_RANGE = 30.0       -- a zombie with a clear line of sight notices the player this far
local JOIN_RANGE = 12.0        -- an idle zombie this close to a hunter joins the hunt (a horde forms)
local STUCK_TRIES = 3          -- a hunter still stuck after this many restarts and farther than
                               -- CATCH_UP_RANGE gives up (no path to the player: 1,068 restarts in 40 s)
local MAX_HUNTERS = 40         -- at most this many hunt at once by sight or by joining (100+ stood still)
local GIVE_UP_RANGE = 150.0    -- a hunter this far away gives up
local CATCH_UP_RANGE = 20.0    -- farther than this a hunter runs to catch up; closer it shambles
local CATCH_UP_SPEED = 2.0     -- TASK_GO_TO_ENTITY speed when catching up (a run)

-- Traffic: the density natives stop new cars, the sweep removes the ones already on the road. A car
-- with anyone but the player at the wheel, moving or stopped, is removed with its people once off screen or farther than
-- TRAFFIC_CLEAR_RANGE; parked cars (nobody at the wheel) stay.
local TRAFFIC_SWEEP_MS = 1000
local TRAFFIC_CLEAR_RANGE = 35.0
local TRAFFIC_MOVING = 1.0     -- m/s: a car slower than this is not traffic
-- VEHICLE::_SET_VEHICLE_DENSITY_ON_ROADS_THIS_FRAME, not in VISE's name list (VISE's menu calls it by
-- hash for its Ghost Town mode); the other density natives leave cars on the roads without it.
local ROADS_DENSITY = "0x48E24B3273B0167D"

local SHAMBLE_RATE = 1.15      -- move rate of the dead far off (the game clamps it to 0..1.15)
local LUNGE_RATE = 1.15        -- move rate in the last metres
local LUNGE_RANGE = 5.0        -- metres: closer than this a hunter lunges
local ZOMBIE_HEALTH = 250      -- the game's ambient people have about 200

local SCAN_EVERY_MS = 500      -- how often the player's surroundings are scanned
-- GET_PED_NEARBY_PEDS gives only the 16 people closest to a ped: those beyond stayed ordinary people.
-- Each scan also asks FAN_OUT zombies (in turn) for theirs, so the dead spread through the crowd.
local FAN_OUT = 4
local CONVERT_RANGE = 120.0    -- people farther from the player than this are left for later
local CONVERT_PER_TICK = 6     -- new zombies set up per tick at most (keeps a tick short)
local THINK_PER_TICK = 16      -- zombies whose state is checked per tick (round robin)
local RETASK_MS = 3000         -- a hunter that is stuck (not moving, not fighting) is told again after this
local STRIKE_RANGE = 2.0       -- within this a hunter is in reach (zone 3): it keeps pressing in
local SHAMBLE_SPEED = 1.0      -- TASK_GO_TO_ENTITY speed far off (1 walk, 2 run, 3 sprint): a walk keeps
                               -- the zombie characters' hunched walk (a run uses ordinary clips)
local LUNGE_SPEED = 2.0        -- and within LUNGE_RANGE

-- Relationship groups (from the old mod, runs mod-10 to mod-16): hunters go in the game's own
-- zombie group, which makes even unarmed people come for the player; idle ones in the town's group.
local ZOMBIE_GROUP = vise.joaat("REL_ARCADE_ZOMBIE")
local LOCALS_GROUP = vise.joaat("VICECITY_LOCALS")
-- (The arcade_zombie personality changes nothing seen: old mod run 174, and this one on 2026-12-09.
-- The zombie walk comes with the game's zombie characters, a data swap for later.)

-- The zombie characters often spawn sitting in a car and ignore orders from there (old mod, run 176):
-- a hunter in a car is told to get out, and after PULL_MS still inside is put on its feet beside it,
-- PULL_STEP metres towards the player (the old mod's VICTORY_ZOMBIES_PULL).
local PULL_MS = 3000
-- The mod's own bite, for a zombie in reach that the game does not let fight (the old mod's strike
-- before the game's blows worked: damage 6, 1.5 a second). The player has about 170 health.
local BITE_REACH = 1.3
local STOP_DISTANCE = 0.5     -- TASK_GO_TO_ENTITY stops this close
local BITE_DAMAGE = 8
local BITE_EVERY_MS = 1200
-- What a bite looks like: the game's fall-impact screen effect (VISE's verified stack 0x4C70DCAA) and
-- its damage-flash timecycle for a moment.
local IMPACT_FX = 0x4C70DCAA
local DAMAGE_TC = vise.joaat("damage")
local FLASH_MS = 250

-- TEST (Freedom City probe, side session): F8: Freedom City, Street Trash III's map. It is part of the minigame pack's sea_cargo map section
-- (game shape layers survivor_city, sscr_3 and td_main_past): sscr_3's shapes span x 2113..2168,
-- y -6435..-6306, z 43..103, survivor_city's z 150..157 at (2069, -6580). The probe holds the player
-- above the roofs for FREEDOM_HOLD_MS while it asks for collision there, logs what loaded, then lets go.
local FREEDOM_KEY = "F8"
local FREEDOM = { 2140.0, -6370.0, 115.0 }
local FREEDOM_HOLD_MS = 10000
-- F6 logs where the player and the camera are; also logged every WHERE_EVERY_MS while the camera is more
-- than WHERE_FAR m from the player (as in an arcade game on the console).
local WHERE_KEY = "F6"
local WHERE_FAR = 500.0
local WHERE_EVERY_MS = 5000
local LOOKS = {
    "ARCADE_SUR_1", "ARCADE_SUR_1_FogHigh", "ARCADE_SUR_1_FogLow", "ARCADE_SUR_1_HF", "ARCADE_SUR_1_LF",
    "ARCADE_SUR_H_1", "ARCADE_C_1", "ARCADE_C_1_F", "ARCADE_C_1_H", "ARCADE_C_1_HeartPulse", "ARCADE_C_1_P",
    "ARCADE_D_level1", "ARCADE_D_level2", "ARCADE_D_level3", "ARCADE_A_1", "ARCADE_B_1", "ARCADE_B_3",
    "ARCADE_TL_1", "ARCADE_TL_Void", "ARCADE_TD_Fog_EndSection",
}
local PULL_STEP = 5.0

local POP_STORY_MISSION = 7    -- GET_ENTITY_POPULATION_TYPE of story people: left alone
local NO_ENTITY = string.rep("\0", 16)  -- an empty 16-byte handle (no attacker)
-- PED::IS_PED_SPRINTING is not in VISE's name list; VISE's menu calls it by hash (natives.hpp).
local IS_PED_SPRINTING = "0xD3F03E97A81BA832"

---------------------------------------------------------------------------------------------------
-- Native helpers (signatures from VISE's verified 1.0.2.1 list)
---------------------------------------------------------------------------------------------------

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

-- PED::GET_PED_NEARBY_PEDS and GET_PED_NEARBY_VEHICLES write a pointer to a managed script array
-- into the buffer: array +0x10 = element count, array +0x28 = 16-byte entity handles (layout from
-- VISE's menu, scan_managed_entity_array, credited there to Kerosene).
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

local function nearby_vehicles(player: string): { string }
    buffer.fill(nearby_out, 0, 0)
    if not call("PED::GET_PED_NEARBY_VEHICLES", "h,buf->", player, nearby_out) then
        return {}
    end
    return read_entity_array()
end

---------------------------------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------------------------------

type Zombie = { hunting: boolean, last_task_ms: number, zone: number, d: number, unsticks: number,
    last_bite_ms: number, fighting: boolean, owned: boolean,
    riding_since: number?, last_pull_ms: number, speed: number, riding: boolean,
    x: number, y: number, z: number, tries: number, armed: boolean,
    state: string, state_ms: number, state_until: number, tx: number, ty: number, tz: number,
    seen_ms: number, lx: number, ly: number, lz: number }

local enabled = true
local zombies: { [string]: Zombie } = {}  -- keyed by the 16-byte handle
local order: { string } = {}               -- the same handles, for round-robin thinking
local think_cursor = 1
local skipped: { [string]: boolean } = {}  -- story people and players, not looked at again
local pending: { string } = {}             -- found by the last scan, not set up yet
local now_ms = 0
local last_scan_ms = -SCAN_EVERY_MS
local hunting_count = 0
local unstuck_total = 0
local bites_total = 0
local flash_until_ms = 0
local look_index = 0
-- The screen look is for the night only, at 5% at most; by day it is off (user, 2026-12-09: 10% all the
-- time was too much). look_strength is the night strength; it fades in from 20:00 to 21:00 and out from
-- 05:00 to 06:00 of the game clock.
local look_strength = 0.05
local LOOK_MAX = 0.05
local LOOK_STEP = 0.01
local night_now = 0      -- night_factor(), read once a second
local next_clock_ms = 0
local back_from_freedom: { number }? = nil
local freedom_hold_until_ms = 0
local freedom_next_log_ms = 0
local where_next_ms = 0
local last_traffic_ms = -TRAFFIC_SWEEP_MS
local fan_cursor = 1
local passed_over = { story = 0, far = 0, train = 0, animal = 0, dead = 0 }  -- why people were not turned
local cars_removed = 0
local noticed_by_sight = 0
local joined_horde = 0

-- 1 at night (21:00-05:00), 0 by day (06:00-20:00), in between at dusk and dawn.
local function night_factor(): number
    local okh, h = call("CLOCK::GET_CLOCK_HOURS", "->i32")
    if not okh or type(h) ~= "number" then
        return 1
    end
    local okm, m = call("CLOCK::GET_CLOCK_MINUTES", "->i32")
    local t = h + (if okm and type(m) == "number" then m / 60 else 0)
    if t >= 21 or t < 5 then
        return 1
    elseif t >= 20 then
        return t - 20
    elseif t < 6 then
        return 6 - t
    end
    return 0
end


local function test_keys()
    local ok, player = call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok or not vise.native.handle_valid(player) then
        return
    end
    -- BEGIN TEST: Freedom City probe (F8), side session
    if vise.input.just_pressed(FREEDOM_KEY) then
        if back_from_freedom then
            local to = back_from_freedom :: { number }
            back_from_freedom = nil
            freedom_hold_until_ms = 0
            call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", player, false)
            call("STREAMING::CLEAR_FOCUS", "->")
            call("ENTITY::SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", player, to[1], to[2], to[3], false, false, false, true, 0.0)
            vise.log(string.format("[zombies] freedom: back to %.0f %.0f %.0f", to[1], to[2], to[3]))
        else
            local okc, x, y, z = coords(player)
            if not okc then
                return
            end
            back_from_freedom = { x, y, z }
            -- No MISC::_GET_CURRENT_GAME_MODE_HASH here: unverified in VISE's list (flags 0), it writes
            -- through a null pointer with "->u32" and hung the game until its watchdog killed it.
            call("ENTITY::SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", player, FREEDOM[1], FREEDOM[2], FREEDOM[3], false, false, false, true, 0.0)
            call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", player, true)
            call("STREAMING::SET_FOCUS_POS_AND_VEL", "v3,v3->", FREEDOM[1], FREEDOM[2], FREEDOM[3], 0.0, 0.0, 0.0)
            freedom_hold_until_ms = now_ms + FREEDOM_HOLD_MS
            freedom_next_log_ms = now_ms
            vise.log(string.format("[zombies] freedom: holding at %.0f %.0f %.0f", FREEDOM[1], FREEDOM[2], FREEDOM[3]))
        end
    end
    if freedom_hold_until_ms > 0 then
        call("STREAMING::REQUEST_COLLISION_AT_COORD", "v3->", FREEDOM[1], FREEDOM[2], 60.0)
        if now_ms >= freedom_next_log_ms then
            freedom_next_log_ms = now_ms + 2000
            local okl, loaded = call("ENTITY::HAS_COLLISION_LOADED_AROUND_ENTITY", "h->b", player)
            vise.log(string.format("[zombies] freedom: collision around player %s",
                if okl then tostring(loaded) else "?"))
        end
        if now_ms >= freedom_hold_until_ms then
            freedom_hold_until_ms = 0
            call("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", player, false)
            call("STREAMING::CLEAR_FOCUS", "->")
            vise.log("[zombies] freedom: let go (lands on a roof if the city streamed, else in the sea)")
        end
    end
    local pressed_where = vise.input.just_pressed(WHERE_KEY)
    if pressed_where or now_ms >= where_next_ms then
        where_next_ms = now_ms + WHERE_EVERY_MS
        local okp, px, py, pz = coords(player)
        local okc, cx, cy, cz = call("CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
        if okp and okc then
            local far = dist(px, py, pz, cx, cy, cz)
            if pressed_where or far > WHERE_FAR then
                vise.log(string.format("[zombies] where: player %.1f %.1f %.1f, camera %.1f %.1f %.1f (%.0f m apart)",
                    px, py, pz, cx, cy, cz, far))
            end
        end
    end
    -- END TEST: Freedom City probe
end

-- What the menu asked for (set on the render thread, acted on in the tick).
local want_enabled: boolean? = nil
local want_walk: number? = nil
local want_look: number? = table.find(LOOKS, "ARCADE_SUR_1_LF")  -- the zombie arcade's look, at look_strength
local show_hud = true
local zombies_run = true
-- Hit blood was too big (user, 2026-12-09); SET_PARTICLE_FX_BULLET_IMPACT_SCALE did not change melee blood.
-- Test: does turning the arcade brawling style off bring the normal blood back?
local arcade_brawl = true
local want_brawl: boolean? = nil
local CATCH_UP_RANGE_ON = CATCH_UP_RANGE
local last_bite_note = ""
local fighting_count = 0
local last_report_ms = 0
local seen_last_scan = 0

local function zombie_count(): number
    return #order
end

---------------------------------------------------------------------------------------------------
-- Population: every tick while on
---------------------------------------------------------------------------------------------------

local function hold_population(player: string)
    call("PED::SET_PED_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", PED_DENSITY)
    call("PED::SET_SCENARIO_PED_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", SCENARIO_DENSITY)
    call("VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", TRAFFIC_DENSITY)
    call("VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", TRAFFIC_DENSITY)
    call("VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", PARKED_DENSITY)
    call(ROADS_DENSITY, "f32->", TRAFFIC_DENSITY)
    call("PED::SET_CREATE_RANDOM_COPS", "b->", false)
    call("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", 0)
    call("PLAYER::CLEAR_PLAYER_WANTED_LEVEL", "h->", player)
end

local function release_population()
    call("PED::SET_CREATE_RANDOM_COPS", "b->", true)
    call("PLAYER::SET_MAX_WANTED_LEVEL", "i32->", 5)
end

-- DELETE_PED / DELETE_VEHICLE take a pointer to the handle and zero it (VISE's menu, natives.hpp).
local delete_ref = buffer.create(16)

local function remove_entity(h: string, native: string)
    call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", h, true, true)
    buffer.writestring(delete_ref, 0, h)
    call(native, "buf->", delete_ref)
end

local function story_or_player(ped: string): boolean
    local ok_pl, is_player = call("PED::IS_PED_A_PLAYER", "h->b", ped)
    local ok_pt, pop_type = call("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->u32", ped)
    return (ok_pl and is_player == true) or (ok_pt and pop_type == POP_STORY_MISSION)
end

-- Trains and metros are vehicles too: removing a moving train's driver or cars, or pulling a zombie
-- driver out, breaks the train apart (2026-12-09). They and the people on them are left alone.
local train_cache: { [string]: boolean } = {}
local TRAIN_CLASS = 21         -- the train vehicle class (as in earlier games), checked besides the model

local function is_train(veh: string): boolean
    local known = train_cache[veh]
    if known ~= nil then
        return known
    end
    local yes = false
    local ok_m, model = call("ENTITY::GET_ENTITY_MODEL", "h->u64", veh)
    if ok_m then
        local ok_t, t = call("VEHICLE::IS_THIS_MODEL_A_TRAIN", "u64->b", model)
        yes = ok_t and t == true
    end
    if not yes then
        local ok_c, class = call("VEHICLE::GET_VEHICLE_CLASS", "h->u32", veh)
        yes = ok_c and class == TRAIN_CLASS
    end
    train_cache[veh] = yes
    return yes
end

local function on_a_train(ped: string): boolean
    local ok_in, inside = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
    if not (ok_in and inside == true) then
        return false  -- on foot (the vehicle lookup alone called everyone a train passenger: no zombies)
    end
    local ok_v, veh = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    return ok_v and exists(veh) and is_train(veh)
end

local function sweep_traffic(player: string)
    local ok_p, px, py, pz = coords(player)
    if not ok_p then
        return
    end
    local ok_mine, mine = call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", player, false)
    for _, veh in ipairs(nearby_vehicles(player)) do
        if not (ok_mine and veh == mine) and exists(veh) and not is_train(veh) then
            local ok_d, driver = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
            local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", veh)
            local ok_v, vpop = call("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->u32", veh)
            -- Any car with someone at the wheel, moving or not: a car stopped at a light is traffic too
            -- (user, 2026-12-09: "i still see traffic ... we want no vehicles").
            if ok_d and exists(driver) and ok_s
                and not story_or_player(driver) and not (ok_v and vpop == POP_STORY_MISSION) then
                local ok_z, vx, vy, vz = coords(veh)
                local ok_on, on_screen = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", veh)
                local far = ok_z and dist(px, py, pz, vx, vy, vz) > TRAFFIC_CLEAR_RANGE
                if far or (ok_on and not on_screen) then
                    for seat = -1, 2 do
                        local ok_o, occupant = call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, seat)
                        if ok_o and exists(occupant) and not story_or_player(occupant) then
                            remove_entity(occupant, "PED::DELETE_PED")
                        end
                    end
                    remove_entity(veh, "VEHICLE::DELETE_VEHICLE")
                    cars_removed += 1
                end
            end
        end
    end
end

---------------------------------------------------------------------------------------------------
-- Turning a person into one of the dead
---------------------------------------------------------------------------------------------------

local UNARMED = vise.joaat("WEAPON_UNARMED")

local function disarm(ped: string)
    for class = 1, 3 do
        call("WEAPON::_REMOVE_ALL_PED_WEAPONS_OF_CATEGORY", "h,i32->", ped, class)
    end
    call("WEAPON::SET_CURRENT_PED_WEAPON", "h,u32,b,i32,b,b,i32->", ped, UNARMED, true, 0, false, false, 4)
end

local function as_i32(v: number): number
    return if v >= 2147483648 then v - 4294967296 else v
end

local function apply_walk(ped: string)
    local w = ZOMBIE_WALKS[walk_mode]
    if w.male == 0 then
        return  -- the character's own walk (the game's zombie characters walk hunched by themselves)
    end
    local ok_m, male = call("PED::IS_PED_MALE", "h->b", ped)
    local style = if ok_m and male then w.male else w.other
    call("STREAMING::REQUEST_CLIP_SET", "i32->", as_i32(style))
    call("PED::_SET_PED_WALK_STYLE", "h,u32->", ped, style)
end

-- What the zombie arcade sets on its zombies for fighting (lab: "Arcade fighting style").
local ARCADE_COMBAT_INFO = 0x711a4ef3     -- an "Intents" entry: no fleeing from armed targets
local ARCADE_BRAWLING_STYLE = 0xb4de951e
local ARCADE_MELEE_ABILITY = 0x0251df52
local ARCADE_COMBAT_GOAL = 0x215dbf20
-- The game drops a move rate override after a moment (user, 2026-12-09: "applied for a second then back
-- to pedestrians"): each zombie's rate is kept here and set again every tick (hold_rates).
local rates: { [string]: number } = {}

local function set_rate(ped: string, rate: number)
    rates[ped] = rate
    call("PED::SET_PED_MOVE_RATE_OVERRIDE", "h,f32->", ped, rate)
end

local function hold_rates()
    for ped, rate in pairs(rates) do
        if vise.native.handle_valid(ped) then
            call("PED::SET_PED_MOVE_RATE_OVERRIDE", "h,f32->", ped, rate)
        else
            rates[ped] = nil
        end
    end
end

local ARCADE_PATH_PROFILES = { 0x0f03018a, 0xde93f5b3, 0xb8479ae7, 0xa83edb50, 0xd8b4a4cd }
-- Calm, the dead play their walk slowed down: a sluggish shuffle, not a pedestrian's stride (user,
-- 2026-12-09: "normal walk"). The chase sets its own rates.
local CALM_RATE = 0.75

-- Some of the dead carry a bat, a club, a golf club or a pool cue: the beat-em-up arcade's melee loadouts
-- (LO_BEAT_EM_UP_ENEMY_*_EQUIPPED), given as the arcade gives them: _GIVE_WEAPON_COLLECTION_TO_PED(ped,
-- loadout, "LoadOut") (native-trace, 2026-12-09). The weapon arrives a few seconds after the call.
local MELEE_LOADOUTS = {
    vise.joaat("LO_BEAT_EM_UP_ENEMY_BAT_EQUIPPED"), vise.joaat("LO_BEAT_EM_UP_ENEMY_CLUB_EQUIPPED"),
    vise.joaat("LO_BEAT_EM_UP_ENEMY_GOLF_EQUIPPED"), vise.joaat("LO_BEAT_EM_UP_ENEMY_POOLCUE_EQUIPPED"),
}
local LOADOUT_REASON = vise.joaat("LoadOut")
local WEAPON_SHARE = 0.15       -- share of new zombies that carry a melee weapon
local weapons_on = true
local want_weapons: boolean? = nil
local armed_given = 0

-- No pedestrian life: no phone, no idle or gesture anims, no looking at whoever talks (user, 2026-12-09:
-- "wandering like real NPCs, walking dogs out, on the phone").
local function no_ambient(ped: string)
    call("PED::SET_PED_CAN_PLAY_AMBIENT_ANIMS", "h,b->", ped, false)
    call("PED::SET_PED_CAN_PLAY_AMBIENT_BASE_ANIMS", "h,b->", ped, false)
    call("PED::SET_PED_CAN_PLAY_GESTURE_ANIMS", "h,b,i32->", ped, false, 0)
    call("PED::SET_PED_CAN_USE_AUTO_CONVERSATION_LOOKAT", "h,b->", ped, false)
    call("TASK::CLEAR_PED_SECONDARY_TASK", "h->", ped)
    -- What the zombie arcade calls on its zombies (native-trace): no greeting, chatting in groups, phone
    -- answering with the people around them.
    call("PED::_DISABLE_PED_AMBIENT_INTERACTIONS", "h,i32->", ped, 1)
end

local function make_zombie(ped: string): boolean
    -- Out of whatever pedestrian routine it was in (a dog on a leash, a phone call, a bench) at once: a
    -- gentle clear lets those run on (user, 2026-12-09).
    call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
    -- Nothing scares them and nothing distracts them; the script decides when they hunt.
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    call("PED::SET_PED_FLEE_ATTRIBUTES", "h,i32,b->", ped, 0, false)
    call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, 46, true)   -- always fights
    call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, 5, true)    -- fights the armed while unarmed
    call("PED::SET_PED_COMBAT_ATTRIBUTES", "h,i32,b->", ped, 17, false)  -- always flee: off
    -- The zombie arcade's way of fighting (traced from the arcade with native-trace, 2026-12-09;
    -- confirmed in the lab): its brawling style and melee ability give the arcade zombies' punches.
    call("PED::_SET_PED_COMBAT_INFO", "h,u32->", ped, ARCADE_COMBAT_INFO)
    if arcade_brawl then
        call("PED::_SET_PED_BRAWLING_STYLE", "h,u32->", ped, ARCADE_BRAWLING_STYLE)
    end
    call("PED::_SET_PED_MELEE_ABILITY", "h,u32->", ped, ARCADE_MELEE_ABILITY)
    call("PED::SET_PED_COMBAT_ABILITY", "h,i32->", ped, 1)
    call("PED::_SET_PED_COMBAT_GOAL", "h,u32->", ped, ARCADE_COMBAT_GOAL)
    call("PED::_SET_PED_AI_FLAGS", "h,u32->", ped, 0)
    call("PED::_CLEAR_PED_MELEE_RESPONSE_FLAG", "h,u32->", ped, 3)
    call("PED::_CLEAR_PED_MELEE_RESPONSE_FLAG", "h,u32->", ped, 2)
    call("PED::_SET_PED_BLACKBOARD_HASH", "h,u32,u32,i32->", ped, 0x2aa950c7, 0x5e139a7f, -1)
    disarm(ped)
    set_rate(ped, CALM_RATE)
    -- The zombie arcade's path profiles, in its order and with its values (native-trace): how its zombies
    -- choose routes, not as pedestrians on sidewalks and crossings (user, 2026-12-09).
    for _, profile in ipairs(ARCADE_PATH_PROFILES) do
        call("PED::_SET_PED_PATH_PROFILE", "h,u32->", ped, profile)
    end
    call("PED::SET_PED_MAX_HEALTH", "h,i32->", ped, ZOMBIE_HEALTH)
    call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", ped, ZOMBIE_HEALTH, NO_ENTITY, false, false)
    call("PED::SET_PED_KEEP_TASK", "h,b->", ped, true)
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, LOCALS_GROUP)
    call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 10)
    apply_walk(ped)
    call("AUDIO::_SET_SPEECH_DISABLED_FOR_PED", "h,b->", ped, true)  -- no small talk from the dead
    no_ambient(ped)
    if weapons_on and math.random() < WEAPON_SHARE then
        call("WEAPON::_GIVE_WEAPON_COLLECTION_TO_PED", "h,u32,u32->", ped,
            MELEE_LOADOUTS[math.random(#MELEE_LOADOUTS)], LOADOUT_REASON)
        armed_given += 1
        return true
    end
    return false
end

-- Set in the states section below (consider() needs it first).
local first_state: (z: Zombie, ped: string) -> ()

local function consider(ped: string, player: string)
    if zombies[ped] ~= nil or skipped[ped] then
        return
    end
    if not exists(ped) then
        return
    end
    local ok_p, px, py, pz = coords(player)
    local ok_c, cx, cy, cz = coords(ped)
    if ok_p and ok_c and dist(px, py, pz, cx, cy, cz) > CONVERT_RANGE then
        passed_over.far += 1
        return
    end
    local ok_pl, is_player = call("PED::IS_PED_A_PLAYER", "h->b", ped)
    local ok_pt, pop_type = call("ENTITY::GET_ENTITY_POPULATION_TYPE", "h->u32", ped)
    if (ok_pl and is_player) or (ok_pt and pop_type == POP_STORY_MISSION) then
        skipped[ped] = true
        passed_over.story += 1
        return
    end
    -- People on a train stay people (looked at again later, once off it).
    if on_a_train(ped) then
        passed_over.train += 1
        return
    end
    -- The nearby scan includes animals: they stay animals.
    -- (PED::IS_PED_HUMAN said "not human" for everyone in run larp-save100 2: no zombies at all.)
    local ok_an, animal = call("ENTITY::GET_IS_ANIMAL", "h->b", ped)
    if ok_an and animal == true then
        skipped[ped] = true
        passed_over.animal += 1
        -- A walked dog follows its owner, who is now one of the dead: it goes its own way instead.
        call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
        call("TASK::TASK_WANDER_STANDARD", "h,f32,i32->", ped, 10.0, 10)
        return
    end
    local ok_dead, dead = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true)
    if ok_dead and dead then
        passed_over.dead += 1
        return
    end
    local armed = make_zombie(ped)
    zombies[ped] = { hunting = false, last_task_ms = now_ms, zone = 0, d = 0, unsticks = 0,
        last_bite_ms = 0, fighting = false, owned = false,
        riding_since = nil, last_pull_ms = 0, speed = 0, riding = false, x = 0, y = 0, z = 0, tries = 0,
        armed = armed, state = "wander", state_ms = now_ms, state_until = now_ms, tx = 0, ty = 0, tz = 0,
        seen_ms = 0, lx = 0, ly = 0, lz = 0 }
    table.insert(order, ped)
    first_state(zombies[ped], ped)
end

---------------------------------------------------------------------------------------------------
-- Noticing and giving up
---------------------------------------------------------------------------------------------------

-- The old mod's way (runs mod-10 to 16): walk up first, fight only when in reach. A combat order
-- alone left bystanders standing.
-- Zones: 0 beyond CATCH_UP_RANGE (run), 1 far (shamble), 2 within LUNGE_RANGE (lunge),
-- 3 within STRIKE_RANGE (fight).
local function zone_of(d: number): number
    if d <= STRIKE_RANGE then
        return 3
    elseif d <= LUNGE_RANGE then
        return 2
    elseif d <= CATCH_UP_RANGE then
        return 1
    end
    return 0
end

-- SET_PED_AS_NO_LONGER_NEEDED takes a pointer to the handle (as the old mod called it).
local handle_ref = buffer.create(16)

local function own(z: Zombie, ped: string)
    if not z.owned then
        call("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
        z.owned = true
    end
end

local function give_back(z: Zombie, ped: string)
    if z.owned then
        buffer.writestring(handle_ref, 0, ped)
        call("ENTITY::SET_PED_AS_NO_LONGER_NEEDED", "buf->", handle_ref)
        z.owned = false
    end
end

local function hunt(z: Zombie, ped: string, player: string, d: number)
    own(z, ped)
    local ok_a, armed = call("WEAPON::IS_PED_ARMED", "h,i32->b", ped, 6)
    if ok_a and armed and not z.armed then
        disarm(ped)  -- a gun picked up on the way; the bats and clubs the mod gave stay
    end
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, ZOMBIE_GROUP)
    call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    local zone = zone_of(d)
    if zone == 3 then
        set_rate(ped, LUNGE_RATE)
        call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", ped, player, 0, 16, 0, 0)
    elseif zone == 2 then
        set_rate(ped, LUNGE_RATE)
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, STOP_DISTANCE, LUNGE_SPEED)
    elseif zone == 0 then
        set_rate(ped, SHAMBLE_RATE)
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, STOP_DISTANCE, CATCH_UP_SPEED)
    else
        set_rate(ped, SHAMBLE_RATE)
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, STOP_DISTANCE, SHAMBLE_SPEED)
    end
    z.zone = zone
    if not z.hunting then
        z.seen_ms = now_ms
        z.state_ms = now_ms
    end
    z.hunting = true
    z.state = "chase"
    z.last_task_ms = now_ms
end

local function riding(ped: string): boolean
    local ok, yes = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", ped, false, false, false)
    return ok and yes == true
end

-- Out of the car: told once, then put on its feet beside it towards the player.
local function pull(z: Zombie, ped: string, px: number, py: number, pz: number,
    zx: number, zy: number, zz: number)
    if z.riding_since == nil then
        z.riding_since = now_ms
        call("TASK::TASK_LEAVE_ANY_VEHICLE", "h,i32,i32->", ped, 0, 0)
        return
    end
    if now_ms - (z.riding_since :: number) < PULL_MS or now_ms - z.last_pull_ms < 2000 then
        return
    end
    z.last_pull_ms = now_ms
    local dx, dy = px - zx, py - zy
    local flat = math.max(math.sqrt(dx * dx + dy * dy), 0.1)
    local step = math.max(math.min(PULL_STEP, flat - 2.0), 0.0)
    local tz = if math.abs(zz - pz) < 2.5 then pz else zz
    call("ENTITY::SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", ped,
        zx + dx / flat * step, zy + dy / flat * step, tz, false, false, false, true, 0.0)
    z.last_task_ms = 0  -- give it its orders again at once
end

local function forget(index: number)
    local ped = order[index]
    if exists(ped) then
        give_back(zombies[ped], ped)  -- a fallen zombie: the game clears the body away
    end
    zombies[ped] = nil
    rates[ped] = nil
    order[index] = order[#order]
    order[#order] = nil
end

-- ENTITY::HAS_ENTITY_CLEAR_LOS_TO_ENTITY (h,h,b,b->b in VISE's 1.0.2.1 shard; the two flags are
-- unnamed, false keeps the plain check). A failed call counts as not seen.
local function sees(ped: string, player: string): boolean
    local ok, yes = call("ENTITY::HAS_ENTITY_CLEAR_LOS_TO_ENTITY", "h,h,b,b->b", ped, player, false, false)
    return ok and yes == true
end

---------------------------------------------------------------------------------------------------
-- States: idle (stands), wander (the game's sidewalk wander), roam (walks to a far spot and mills
-- there), investigate (walks to a noise), search (looks around where it was), alert (has seen something:
-- comes closer, slowly), chase (hunt(): the zones, the fight). The dead mind their own business until
-- they hear or see the player.
---------------------------------------------------------------------------------------------------

local IDLE_MS = { 3000, 8000 }    -- short: several standing together look like a chatting group
local WANDER_MS = { 20000, 60000 }
local ROAM_MS = 90000            -- a roam ends here at the latest
local ROAM_ARRIVE = 20.0         -- metres from the roam spot: arrived (then it mills there, then wanders)
local ROAM_DIST = { 50.0, 120.0 }
local INVESTIGATE_MS = 45000
local INVESTIGATE_ARRIVE = 6.0
local SEARCH_MS = { 10000, 20000 }
local ALERT_MS = 1500            -- an alert zombie looks again after this: still seen, it gives chase
local LOSE_MS = 10000            -- a chaser that has not seen the player this long goes to where it last saw them
local FOV_COS = 0.5              -- 120 degree field of view (beyond NEAR_RANGE)
local ALERT_RATE = 0.9
local state_counts: { [string]: number } = {}

local function rand_between(r: { number }): number
    return r[1] + math.random() * (r[2] - r[1])
end

local function leave_chase(z: Zombie, ped: string)
    call("PED::SET_PED_RELATIONSHIP_GROUP_HASH", "h,u32->", ped, LOCALS_GROUP)
    give_back(z, ped)
    z.hunting = false
end

-- Into a state other than the chase (which is hunt()). tx/ty/tz is where roam, investigate and search go.
local function set_state(z: Zombie, ped: string, state: string, tx: number?, ty: number?, tz: number?, player: string?)
    if z.hunting then
        leave_chase(z, ped)
    end
    if tx ~= nil then
        z.tx, z.ty, z.tz = tx, ty :: number, tz :: number
    end
    call("TASK::CLEAR_PED_TASKS", "h,b,b->", ped, false, false)
    call("TASK::CLEAR_PED_SECONDARY_TASK", "h->", ped)
    set_rate(ped, CALM_RATE)  -- alert sets its own below
    if state == "idle" then
        local ms = rand_between(IDLE_MS)
        call("TASK::TASK_STAND_STILL", "h,i32->", ped, math.floor(ms))
        z.state_until = now_ms + ms
    elseif state == "roam" then
        call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", ped, z.tx, z.ty, z.tz, 15.0, 2.0, 4.0, false)
        z.state_until = now_ms + ROAM_MS
    elseif state == "investigate" then
        call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", ped, z.tx, z.ty, z.tz, 4.0, 1.0, 2.0, false)
        z.state_until = now_ms + INVESTIGATE_MS
    elseif state == "search" then
        call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", ped, z.tx, z.ty, z.tz, 12.0, 1.0, 3.0, false)
        z.state_until = now_ms + rand_between(SEARCH_MS)
    elseif state == "alert" and player ~= nil then
        set_rate(ped, ALERT_RATE)
        call("TASK::TASK_GO_TO_ENTITY", "h,h,i32,f32,f32->", ped, player, -1, STOP_DISTANCE, SHAMBLE_SPEED)
        z.state_until = now_ms + ALERT_MS
    else
        -- Aimless: to a point within 30 m of where it stands, a few seconds still, the next point. (The
        -- sidewalk wander, TASK_WANDER_STANDARD, makes them pedestrians: phones, dogs, chats.)
        state = "wander"
        local ok, x, y, zz = coords(ped)
        if ok then
            call("TASK::TASK_WANDER_IN_AREA", "h,v3,f32,f32,f32,b->", ped, x, y, zz, 30.0, 2.0, 8.0, false)
        end
        z.state_until = now_ms + rand_between(WANDER_MS)
    end
    z.state = state
    z.state_ms = now_ms
    z.last_task_ms = now_ms
end

-- A roam: to a spot ROAM_DIST away in some direction, on the navmesh; a wander if there is none.
-- (GET_SAFE_COORD_FOR_PED would put the spot on the navmesh, but it writes its answer with an aligned store
-- that faults on a Luau buffer; the area wander finds its own way around the spot.)
local function start_roam(z: Zombie, ped: string, fx: number, fy: number)
    local a = math.random() * 2 * math.pi
    local r = rand_between(ROAM_DIST)
    set_state(z, ped, "roam", fx + math.cos(a) * r, fy + math.sin(a) * r, z.z)
end

first_state = function(z: Zombie, ped: string)
    if math.random() < 0.1 then
        set_state(z, ped, "idle")
    else
        set_state(z, ped, "wander")
    end
end

-- The old name: out of a chase, back to wandering.
local function calm(z: Zombie, ped: string)
    set_state(z, ped, "wander")
end

-- Where a state's time is up or its goal is reached: what comes next. Night makes them restless.
local function next_state(z: Zombie, ped: string, zx: number, zy: number, zz: number)
    local st = z.state
    local restless = 0.2 + 0.2 * night_now
    if st == "idle" then
        if math.random() < restless then start_roam(z, ped, zx, zy) else set_state(z, ped, "wander") end
    elseif st == "wander" then
        local r = math.random()
        if r < restless then
            start_roam(z, ped, zx, zy)
        elseif r < restless + 0.12 * (1 - 0.5 * night_now) then
            set_state(z, ped, "idle")
        else
            set_state(z, ped, "wander")
        end
    elseif st == "investigate" then
        set_state(z, ped, "search", zx, zy, zz)
    else
        set_state(z, ped, "wander")  -- roam, search, and an investigate that never arrived
    end
end

-- Noises: made where the player is, heard by every zombie within the radius at once. Those close come at a
-- run (the chase); the rest walk over to have a look (investigate), each to a spot near the noise.
local noises_heard = 0
local scenario_breaks = 0
local last_noise_ms: { [string]: number } = {}

local function noise(kind: string, every_ms: number, radius: number, px: number, py: number, pz: number,
    player: string)
    if now_ms - (last_noise_ms[kind] or -1e9) < every_ms then
        return
    end
    last_noise_ms[kind] = now_ms
    radius *= 1 + 0.2 * night_now
    for _, ped in ipairs(order) do
        local z = zombies[ped]
        if not z.hunting and not z.riding then
            local d = dist(px, py, pz, z.x, z.y, z.z)
            if d < radius then
                noises_heard += 1
                if d < NEAR_RANGE * 1.5 and hunting_count < MAX_HUNTERS then
                    hunt(z, ped, player, d)
                else
                    local again = z.state == "investigate" and now_ms - z.state_ms < 3000
                        and dist(px, py, pz, z.tx, z.ty, z.tz) < 8
                    if not again then
                        local j = 2 + d * 0.08
                        local a = math.random() * 2 * math.pi
                        set_state(z, ped, "investigate", px + math.cos(a) * j, py + math.sin(a) * j, pz)
                    end
                end
            end
        end
    end
end

-- The player's noises this tick.
local IS_PED_RUNNING = "PED::IS_PED_RUNNING"
local MELEE_RANGE = 18.0
local RUN_RANGE = 12.0
local EXPLOSION_RANGE = 150.0

local function player_noises(player: string, px: number, py: number, pz: number): (boolean, number)
    local ok_v, in_car = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", player, false, false, false)
    local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", player)
    speed = if ok_s then speed else 0
    local driving = ok_v and in_car == true
    local ok_shoot, shooting = call("PED::IS_PED_SHOOTING", "h->b", player)
    if ok_shoot and shooting then
        noise("shot", 500, SHOT_RANGE, px, py, pz, player)
    end
    local ok_x, boom = call("FIRE::IS_EXPLOSION_IN_SPHERE", "i32,v3,f32->b", -1, px, py, pz, 120.0)
    if ok_x and boom then
        noise("explosion", 1000, EXPLOSION_RANGE, px, py, pz, player)
    end
    if driving then
        if speed > 3 then
            noise("car", 1500, math.min(20 + speed * 1.5, 60), px, py, pz, player)
        end
        return true, speed
    end
    local ok_m, melee = call("PED::IS_PED_IN_MELEE_COMBAT", "h->b", player)
    if ok_m and melee then
        noise("melee", 1500, MELEE_RANGE, px, py, pz, player)
    end
    local ok_sp, sprinting = call(IS_PED_SPRINTING, "h->b", player)
    if ok_sp and sprinting then
        noise("sprint", 1000, SPRINT_RANGE, px, py, pz, player)
    else
        local ok_r, running = call(IS_PED_RUNNING, "h->b", player)
        if ok_r and running then
            noise("run", 1500, RUN_RANGE, px, py, pz, player)
        end
    end
    return false, speed
end

-- Sight: shorter at night, longer for a player who runs or drives, shorter for one who stands still; a
-- 120 degree field of view beyond NEAR_RANGE; and a clear line.
local function sight_range(player_speed: number, driving: boolean): number
    local move = if driving then 1.2 elseif player_speed < 0.5 then 0.6 elseif player_speed > 3.0 then 1.3 else 1.0
    return SIGHT_RANGE * (1 - 0.4 * night_now) * move
end

local function can_see(ped: string, player: string, d: number, range: number, zx: number, zy: number,
    px: number, py: number): boolean
    if d > range then
        return false
    end
    if d > NEAR_RANGE then
        local ok_f, fx, fy = call("ENTITY::GET_ENTITY_FORWARD_VECTOR", "h->v3", ped)
        if ok_f then
            local dx, dy = (px - zx) / d, (py - zy) / d
            if fx * dx + fy * dy < FOV_COS then
                return false
            end
        end
    end
    return sees(ped, player)
end

local function think(player: string)
    local ok_p, px, py, pz = coords(player)
    if not ok_p then
        return
    end
    local driving, player_speed = player_noises(player, px, py, pz)
    local range = sight_range(player_speed, driving)

    -- Chasers near the player: an idle zombie close to one of them joins in (a horde forms).
    local pack: { Zombie } = {}
    for _, hp in ipairs(order) do
        local hz = zombies[hp]
        if hz.hunting and hz.d < SIGHT_RANGE then
            table.insert(pack, hz)
        end
    end

    local n = #order
    local budget = math.min(n, THINK_PER_TICK)
    local i = 0
    while i < budget and #order > 0 do
        i += 1
        if think_cursor > #order then
            think_cursor = 1
        end
        local ped = order[think_cursor]
        local z = zombies[ped]
        local ok_dead, dead = call("PED::IS_PED_DEAD_OR_DYING", "h,b->b", ped, true)
        if not exists(ped) or (ok_dead and dead) then
            forget(think_cursor)  -- the last one moved into this slot: look at it next
        else
            local ok_z, zx, zy, zz = coords(ped)
            if ok_z then
                local d = dist(px, py, pz, zx, zy, zz)
                z.d = d
                z.x, z.y, z.z = zx, zy, zz
                local ok_s, speed = call("ENTITY::GET_ENTITY_SPEED", "h->f32", ped)
                z.speed = if ok_s then speed else 0
                z.riding = riding(ped)
                if not z.riding then
                    z.riding_since = nil
                end
                if z.hunting and z.zone == 3 then
                    local ok_c, fighting = call("PED::IS_PED_IN_COMBAT", "h,h->b", ped, player)
                    z.fighting = ok_c and fighting == true
                    if not z.fighting and d <= BITE_REACH and now_ms - z.last_bite_ms >= BITE_EVERY_MS then
                        z.last_bite_ms = now_ms
                        local ok_h, hp = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", player)
                        if ok_h and hp > 0 then
                            call("ENTITY::SET_ENTITY_HEALTH", "h,i32,h,b,b->", player,
                                math.max(hp - BITE_DAMAGE, 0), NO_ENTITY, false, false)
                            call("GRAPHICS::_PLAY_ANIMPOSTFX_STACKHASH", "u32->", IMPACT_FX)
                            call("GRAPHICS::_SET_TIMECYCLE_MODIFIER_BY_HASH", "u32->", DAMAGE_TC)
                            call("GRAPHICS::SET_TIMECYCLE_MODIFIER_STRENGTH", "f32->", 0.8)
                            flash_until_ms = now_ms + FLASH_MS
                            local ok_after, after = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", player)
                            last_bite_note = string.format("%d->%s", hp, if ok_after then tostring(after) else "?")
                        end
                        bites_total += 1
                    end
                else
                    z.fighting = false
                end
                if z.hunting and z.riding and on_a_train(ped) then
                    calm(z, ped)  -- never pulled off a train
                elseif z.hunting and z.riding then
                    pull(z, ped, px, py, pz, zx, zy, zz)
                elseif z.hunting then
                    -- The chase: it keeps track of where it last saw the player; out of sight too long, it
                    -- goes to look there instead.
                    if d < NEAR_RANGE or (d < range * 1.5 and sees(ped, player)) then
                        z.seen_ms = now_ms
                        z.lx, z.ly, z.lz = px, py, pz
                    end
                    if d > GIVE_UP_RANGE then
                        calm(z, ped)
                    elseif now_ms - z.seen_ms > LOSE_MS and d > 12 then
                        set_state(z, ped, "investigate", z.lx, z.ly, z.lz)
                    elseif zone_of(d) ~= z.zone then
                        hunt(z, ped, player, d)
                    elseif now_ms - z.last_task_ms > RETASK_MS then
                        local stuck: boolean
                        if z.zone == 3 then
                            stuck = false
                            if not z.fighting then
                                call("TASK::TASK_COMBAT_PED", "h,h,u32,i32,i32,i32->", ped, player, 0, 16, 0, 0)
                            end
                            z.last_task_ms = now_ms
                        else
                            stuck = z.speed < 0.3
                        end
                        if stuck and z.tries >= STUCK_TRIES and d > CATCH_UP_RANGE then
                            z.tries = 0
                            calm(z, ped)
                        elseif stuck then
                            -- A scenario (sitting, leaning) or the zombie characters' own wish to go back
                            -- to their car holds them: cleared at once, then ordered again.
                            call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
                            z.unsticks += 1
                            z.tries += 1
                            hunt(z, ped, player, d)
                        else
                            z.tries = 0
                            z.last_task_ms = now_ms
                        end
                    end
                elseif z.riding and z.speed >= TRAFFIC_MOVING then
                    -- A driver in a moving car does not notice: told to come for the player it drives
                    -- at them. The car goes on its way and the traffic sweep removes it.
                elseif z.state == "alert" then
                    if now_ms >= z.state_until then
                        if can_see(ped, player, d, range * 1.2, zx, zy, px, py) and hunting_count < MAX_HUNTERS then
                            noticed_by_sight += 1
                            hunt(z, ped, player, d)
                        else
                            set_state(z, ped, "investigate", z.lx, z.ly, z.lz)
                        end
                    end
                elseif d < NEAR_RANGE * 0.5 then
                    hunt(z, ped, player, d)  -- bumped into
                elseif hunting_count < MAX_HUNTERS and d < range and can_see(ped, player, d, range, zx, zy, px, py) then
                    z.lx, z.ly, z.lz = px, py, pz
                    if d < range * 0.5 or z.state == "investigate" or z.state == "search" then
                        noticed_by_sight += 1
                        hunt(z, ped, player, d)
                    else
                        set_state(z, ped, "alert", nil, nil, nil, player)
                    end
                else
                    local joined = false
                    if hunting_count < MAX_HUNTERS then
                        for _, hz in ipairs(pack) do
                            if dist(zx, zy, zz, hz.x, hz.y, hz.z) < JOIN_RANGE then
                                joined_horde += 1
                                hunt(z, ped, player, d)
                                joined = true
                                break
                            end
                        end
                    end
                    -- Fallen into a pedestrian routine anyway (a scenario: a chat, a bench, a phone): out
                    -- of it at once, back to wandering.
                    local ok_sc, in_scenario = call("PED::IS_PED_USING_ANY_SCENARIO", "h,b->b", ped, false)
                    if not joined and ok_sc and in_scenario == true then
                        call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
                        no_ambient(ped)
                        set_state(z, ped, "wander")
                        scenario_breaks += 1
                        joined = true
                    end
                    if not joined then
                        local arrived = false
                        if z.state == "roam" then
                            arrived = dist(zx, zy, zz, z.tx, z.ty, z.tz) < ROAM_ARRIVE
                                and now_ms - z.state_ms > 20000
                        elseif z.state == "investigate" then
                            arrived = dist(zx, zy, zz, z.tx, z.ty, z.tz) < INVESTIGATE_ARRIVE
                        end
                        if arrived or now_ms >= z.state_until then
                            next_state(z, ped, zx, zy, zz)
                        end
                    end
                end
            end
            think_cursor += 1
        end
    end
    unstuck_total = 0
    fighting_count = 0
    local hunting = 0
    local counts: { [string]: number } = {}
    for _, ped in ipairs(order) do
        local z = zombies[ped]
        if z.hunting then
            hunting += 1
        end
        if z.fighting then
            fighting_count += 1
        end
        counts[z.state] = (counts[z.state] or 0) + 1
        unstuck_total += z.unsticks
    end
    hunting_count = hunting
    state_counts = counts
end

---------------------------------------------------------------------------------------------------
-- The spawn director: the street's people are all zombies (the data mod), and the game places them out
-- of sight as it places people. The director keeps a number of them around the player: one left behind
-- (farther than RECYCLE_RANGE, off screen, minding its own business) is moved, with up to PACK_MAX
-- others, to a spot SPAWN_RING away that the camera cannot see, ahead of the player when they move, and
-- sets off as a small pack on a roam.
---------------------------------------------------------------------------------------------------

local director_on = true
local POOL_TARGET = 35           -- zombies within ACTIVE_RANGE the director keeps (more at night)
local ACTIVE_RANGE = 100.0
local RECYCLE_RANGE = 110.0
local SPAWN_RING = { 55.0, 105.0 }
local SPAWN_MIN = 50.0
local PACK_MAX = 4
local DIRECTOR_MS = 1000
local last_director_ms = 0
local last_px, last_py = 0.0, 0.0
local moved_total = 0
local director_note = ""

local function off_screen(ped: string): boolean
    local ok, on = call("ENTITY::IS_ENTITY_ON_SCREEN", "h->b", ped)
    return ok and on == false
end

-- Ground someone stood on: the player's trail on foot (a crumb every 8 m, the last 80) and where the dead
-- stand. Of those in the ring and out of the camera's view, one ahead of a moving player is preferred.
local crumbs: { { number } } = {}
local CRUMB_STEP = 8.0
local CRUMBS_MAX = 80

local function drop_crumb(px: number, py: number, pz: number, driving: boolean)
    if driving then
        return
    end
    local last = crumbs[#crumbs]
    if last == nil or dist(px, py, pz, last[1], last[2], last[3]) >= CRUMB_STEP then
        table.insert(crumbs, { px, py, pz })
        if #crumbs > CRUMBS_MAX then
            table.remove(crumbs, 1)
        end
    end
end

local function spawn_spot(px: number, py: number, pz: number, vx: number, vy: number): (number?, number?, number?)
    local moving = vx * vx + vy * vy > 1.0
    local speed = math.sqrt(vx * vx + vy * vy)
    local ahead: { { number } } = {}
    local any: { { number } } = {}
    local function offer(x: number, y: number, z: number)
        local d = dist(px, py, pz, x, y, z)
        if d < SPAWN_RING[1] or d > SPAWN_RING[2] then
            return
        end
        if moving and ((x - px) * vx + (y - py) * vy) / (d * speed) > 0.3 then
            table.insert(ahead, { x, y, z })
        else
            table.insert(any, { x, y, z })
        end
    end
    for _, c in ipairs(crumbs) do
        offer(c[1], c[2], c[3])
    end
    for _, ped in ipairs(order) do
        local z = zombies[ped]
        if z.d <= RECYCLE_RANGE and not z.riding then
            offer(z.x, z.y, z.z)
        end
    end
    for _, list in ipairs({ ahead, any }) do
        for _ = 1, math.min(#list, 6) do
            local c = list[math.random(#list)]
            local ok_v, visible = call("CAMERA::IS_SPHERE_VISIBLE", "v3,f32->b", c[1], c[2], c[3] + 1.0, 2.5)
            if ok_v and visible == false then
                return c[1], c[2], c[3]
            end
        end
    end
    return nil, nil, nil
end

local function direct(player: string)
    if not director_on or now_ms - last_director_ms < DIRECTOR_MS then
        return
    end
    local dt = math.max((now_ms - last_director_ms) / 1000, 0.001)
    last_director_ms = now_ms
    local ok_p, px, py, pz = coords(player)
    if not ok_p then
        return
    end
    local ok_v, in_car = call("PED::IS_PED_IN_ANY_VEHICLE", "h,b,b,b->b", player, false, false, false)
    drop_crumb(px, py, pz, ok_v and in_car == true)
    local vx, vy = (px - last_px) / dt, (py - last_py) / dt
    if math.abs(vx) > 60 or math.abs(vy) > 60 then
        vx, vy = 0, 0  -- a jump (teleport, load)
    end
    last_px, last_py = px, py

    local near = 0
    local spare: { string } = {}
    for _, ped in ipairs(order) do
        local z = zombies[ped]
        if z.d <= ACTIVE_RANGE then
            near += 1
        elseif z.d > RECYCLE_RANGE and not z.hunting and not z.riding and z.state ~= "investigate"
            and z.state ~= "alert" then
            table.insert(spare, ped)
        end
    end
    local target = math.floor(POOL_TARGET * (1 + 0.3 * night_now))
    director_note = string.format("%d near of %d wanted, %d spare", near, target, #spare)
    if near >= target or #spare == 0 then
        return
    end
    local x, y, zz = spawn_spot(px, py, pz, vx, vy)
    if x == nil then
        return
    end
    local want = math.min(PACK_MAX, target - near, #spare)
    local moved: { string } = {}
    for _, ped in ipairs(spare) do
        if #moved >= want then
            break
        end
        if exists(ped) and off_screen(ped) then
            local jx, jy = (math.random() * 2 - 1) * 1.5, (math.random() * 2 - 1) * 1.5
            call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
            call("ENTITY::SET_ENTITY_COORDS", "h,v3,b,b,b,b,f32->", ped, (x :: number) + jx, (y :: number) + jy,
                zz :: number, false, false, false, true, 0.0)
            local z = zombies[ped]
            z.x, z.y, z.z = x :: number, y :: number, zz :: number
            z.d = dist(px, py, pz, z.x, z.y, z.z)
            table.insert(moved, ped)
        end
    end
    if #moved == 0 then
        return
    end
    -- The pack roams together: one spot for all of them.
    local lead = zombies[moved[1]]
    lead.z = zz :: number
    start_roam(lead, moved[1], x :: number, y :: number)
    for k = 2, #moved do
        local z = zombies[moved[k]]
        if lead.state == "roam" then
            set_state(z, moved[k], "roam", lead.tx, lead.ty, lead.tz)
        else
            set_state(z, moved[k], "wander")
        end
    end
    moved_total += #moved
end

---------------------------------------------------------------------------------------------------
-- Turning off: the dead go back to being people
---------------------------------------------------------------------------------------------------

---------------------------------------------------------------------------------------------------
-- The arcade's atmosphere (native-trace of the zombie arcade and the beat-em-up data, 2026-12-09)
---------------------------------------------------------------------------------------------------

-- One timecycle modifier is shown at a time; by priority: the bite flash, the heartbeat at low health,
-- then the night look (fog or ARCADE_SUR_1_LF), faded by night_now. 0 = cleared, -1 = set it again.
local HEART_TC = vise.joaat("ARCADE_C_1_HeartPulse")
local FOG_TC = vise.joaat("ARCADE_SUR_1_FogLow")
local heart_on = true
local fog_on = true
local fog_strength = 0.10
local FOG_MAX = 0.5
local FOG_STEP = 0.05
local hp_share = 1.0             -- the player's health over its maximum, from shake_on_damage
local LOW_SHARE = 0.35           -- the heartbeat starts below this share (as the hand shake)
local applied_tc = -1
local applied_strength = -1.0

local function heart_strength(): number?
    if not heart_on or hp_share <= 0 or hp_share >= LOW_SHARE then
        return nil
    end
    local low = 1 - hp_share / LOW_SHARE                 -- 0 at the edge, 1 near death
    local bpm = 70 + 70 * low
    local phase = (now_ms / 1000 * bpm / 60) % 1
    local function bump(centre: number, width: number): number
        local x = (phase - centre) / width
        return if math.abs(x) < 1 then 1 - x * x else 0
    end
    return (0.25 + 0.35 * low) * math.max(bump(0.08, 0.08), 0.7 * bump(0.30, 0.08))  -- lub, dub
end

local function update_look()
    if flash_until_ms > 0 then
        return
    end
    local tc, strength = 0, 0.0
    local heart = heart_strength()
    if heart ~= nil then
        tc, strength = HEART_TC, heart
    elseif fog_on then
        tc, strength = FOG_TC, fog_strength * night_now
    elseif look_index > 0 then
        tc, strength = vise.joaat(LOOKS[look_index]), look_strength * night_now
    end
    strength = math.floor(strength * 1000 + 0.5) / 1000
    if tc == 0 or (strength <= 0 and tc ~= HEART_TC) then
        if applied_tc ~= 0 then
            call("GRAPHICS::CLEAR_TIMECYCLE_MODIFIER", "->")
            applied_tc = 0
            applied_strength = 0
        end
        return
    end
    if tc ~= applied_tc then
        call("GRAPHICS::_SET_TIMECYCLE_MODIFIER_BY_HASH", "u32->", tc)
        applied_tc = tc
        applied_strength = -1
    end
    if strength ~= applied_strength then
        call("GRAPHICS::SET_TIMECYCLE_MODIFIER_STRENGTH", "f32->", strength)
        applied_strength = strength
    end
end

-- The arcade's lighting preset (_LOAD_GAME_MODE_LIGHTING_PRESET 0x7a5a6c19) at night; the reset takes no
-- arguments (read with dumpbin: a lock and the reset routine).
local NIGHT_LIGHTING = 0x7a5a6c19
local light_on = true
local light_loaded = false

local function update_lighting(want: boolean)
    if want == light_loaded then
        return
    end
    if want then
        call("GRAPHICS::_LOAD_GAME_MODE_LIGHTING_PRESET", "u32->", NIGHT_LIGHTING)
    else
        call("GRAPHICS::_UNSET_GAME_MODE_LIGHTING_PRESET", "->")
    end
    light_loaded = want
    vise.log("[zombies] arcade lighting " .. (if want then "on" else "off"))
end

-- The zombie arcade's music (TRIGGER_MUSIC_EVENT, in its play order) while a horde hunts you: it starts
-- at HORDE_MUSIC[1] hunters and steps up at the next counts; it stops MUSIC_QUIET_MS after the last
-- hunter gives up (CANCEL_MUSIC_EVENT on all, as the arcade cancels at its start).
local ARCADE_MUSIC = { 0xa0762f1a, 0x4ea75308, 0xe3e6cb2f }
local ARCADE_MUSIC_OTHERS = { 0xb067e4e3, 0x964deb90, 0xa83b8f6b }
local HORDE_MUSIC = { 3, 12, 25 }
local MUSIC_CALM_MS = 20000      -- no damage from the dead this long: the music stops (user, 2026-12-09)
local music_on = true
local music_level = 0
local music_check_ms = 0
local last_hurt_ms = -1e9        -- set by shake_on_damage
local music_started_ms = 0
local music_rested = false       -- stopped for calm: starts again only after the horde is over or a new hurt
-- CANCEL_MUSIC_EVENT does not stop music that plays (user, 2026-12-09), and PREPARE_MUSIC_EVENT answers true
-- for any name, so which stop events this game has is not known: the fade-style names go first, and if music
-- still plays 4 s later the hard kill names follow. Unknown names do nothing.
local FADE_EVENTS = {
    "MUSIC_FADE_OUT", "FADE_OUT_MUSIC", "MUSIC_FADEOUT", "MP_MC_STOP", "SCORE_STOP", "STOP_SCORE", "ARCADE_STOP",
    "ARCADE_MUSIC_STOP", "ARCADE_STOP_MUSIC", "ARC_STOP", "ARC_MUSIC_STOP", "ST3_STOP", "ST3_MUSIC_STOP",
    "STREET_TRASH_STOP", "MG_STOP", "MG_MUSIC_STOP", "MINIGAME_STOP", "MINIGAME_MUSIC_STOP", "MISSION_STOP",
    "MISSION_MUSIC_STOP", "MUS_STOP", "MUSIC_END", "END_MUSIC", "MUSIC_STOP", "STOP_MUSIC",
}
local KILL_EVENTS = {
    "GLOBAL_KILL_MUSIC", "KILL_MUSIC", "MUSIC_KILL", "STOP_ALL_MUSIC", "ALL_MUSIC_STOP", "GLOBAL_STOP", "SILENCE",
    "MUSIC_SILENCE", "MUTE_MUSIC", "MUSIC_OFF",
}
local music_kill_ms = 0
local music_probed = true  -- nothing to probe (see above)

local function probe_music() end

local function trigger_all(names: { string })
    for _, name in ipairs(names) do
        call("AUDIO::TRIGGER_MUSIC_EVENT", "u32->b", vise.joaat(name))
    end
end

local function stop_music()
    for _, m in ipairs(ARCADE_MUSIC) do
        call("AUDIO::CANCEL_MUSIC_EVENT", "u32->b", m)
    end
    trigger_all(FADE_EVENTS)
    if music_level > 0 then
        vise.log("[zombies] horde music: fade-out sent")
        music_kill_ms = now_ms + 4000
    end
    music_level = 0
end

local function update_music()
    if music_kill_ms > 0 and now_ms >= music_kill_ms and music_level == 0 then
        music_kill_ms = 0
        local ok, playing = call("AUDIO::AUDIO_IS_MUSIC_PLAYING", "->b")
        if ok and playing then
            trigger_all(KILL_EVENTS)
            music_check_ms = now_ms + 2000
            vise.log("[zombies] horde music still playing 4 s after the fade: kill sent")
        else
            vise.log("[zombies] horde music faded out")
        end
    end
    if music_check_ms > 0 and now_ms >= music_check_ms then
        music_check_ms = 0
        local ok, playing = call("AUDIO::AUDIO_IS_MUSIC_PLAYING", "->b")
        vise.log("[zombies] music still playing 2 s after the kill: " .. tostring(ok and playing))
    end
    if not music_on then
        if music_level > 0 then
            stop_music()
        end
        return
    end
    if not music_probed then
        probe_music()
    end
    local level = 0
    for i, n in ipairs(HORDE_MUSIC) do
        if hunting_count >= n then
            level = i
        end
    end
    if music_rested then
        -- Stopped for calm: not again until the horde is over or the dead hurt the player again.
        if level == 0 or now_ms - last_hurt_ms < 1000 then
            music_rested = false
        end
        return
    end
    if music_level > 0 and now_ms - math.max(last_hurt_ms, music_started_ms) >= MUSIC_CALM_MS then
        stop_music()
        music_rested = true
        return
    end
    if level > music_level then
        call("AUDIO::TRIGGER_MUSIC_EVENT", "u32->b", ARCADE_MUSIC[level])
        if music_level == 0 then
            music_started_ms = now_ms
        end
        music_level = level
        vise.log(string.format("[zombies] horde music %d (%d hunting)", level, hunting_count))
    end
end

-- Everything above off (the mod turned off).
local function atmosphere_off()
    call("GRAPHICS::CLEAR_TIMECYCLE_MODIFIER", "->")
    applied_tc = 0
    applied_strength = 0
    update_lighting(false)
    stop_music()
end

-- Camera shakes the zombie arcade uses (native-trace, 2026-12-09): a jolt when you lose health and
-- hand_shake while your health is low. SHAKE_GAMEPLAY_CAM replaces the running shake, so the low-health
-- shake starts again a moment after a jolt.
local HIT_SHAKE = 0xa2934624          -- the arcade's hit shake
local HAND_SHAKE = 0xec6aa82d         -- hand_shake
local HIT_SHAKE_AMOUNT = 0.75
local LOW_SHAKE_AMOUNT = 0.6
local LOW_HEALTH = 0.35               -- share of max health below which the hands shake
local HIT_MIN_LOSS = 3                -- smaller drops (bleeding, falls of a step) don't jolt
local last_hp = -1
local low_shaking = false
local low_resume_ms = 0.0

local function shake_on_damage(player: string)
    local ok_h, hp = call("ENTITY::GET_ENTITY_HEALTH", "h->i32", player)
    local ok_m, maxhp = call("PED::GET_PED_MAX_HEALTH", "h->i32", player)
    if not ok_h or not ok_m or maxhp <= 0 then
        return
    end
    if last_hp >= 0 and hp > 0 and last_hp - hp >= HIT_MIN_LOSS then
        call("CAMERA::SHAKE_GAMEPLAY_CAM", "u32,f32->", HIT_SHAKE, HIT_SHAKE_AMOUNT)
        last_hurt_ms = now_ms
        low_shaking = false        -- the jolt replaced it
        low_resume_ms = now_ms + 700
    end
    last_hp = hp
    hp_share = hp / maxhp
    local low = hp > 0 and hp < maxhp * LOW_HEALTH
    if low and not low_shaking and now_ms >= low_resume_ms then
        call("CAMERA::SHAKE_GAMEPLAY_CAM", "u32,f32->", HAND_SHAKE, LOW_SHAKE_AMOUNT)
        low_shaking = true
    elseif not low and low_shaking then
        call("CAMERA::STOP_GAMEPLAY_CAM_SHAKING", "b->", true)
        low_shaking = false
    end
end

local function release_all()
    table.clear(rates)
    for _, ped in ipairs(order) do
        if exists(ped) then
            call("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
            set_rate(ped, 1.0)
            call("PED::SET_PED_KEEP_TASK", "h,b->", ped, false)
            if walk_mode ~= 4 then
                call("PED::_CLEAR_PED_WALK_STYLE", "h->", ped)
            end
            call("AUDIO::_SET_SPEECH_DISABLED_FOR_PED", "h,b->", ped, false)
            call("TASK::CLEAR_PED_TASKS", "h,b,b->", ped, false, false)
            give_back(zombies[ped], ped)
        end
    end
    zombies = {}
    order = {}
    pending = {}
    skipped = {}
    train_cache = {}
    think_cursor = 1
    hunting_count = 0
    release_population()
end

---------------------------------------------------------------------------------------------------
-- The tick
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
local page = bridge:add_menu("zombies", "Zombies", "The zombie mod: on and off, the walk, how far they notice you.")
local sync_s = 0.0
local label_s = 0.0

local function walk_label(i: number): string
    return string.format("%sWalk %d: %s", if i == walk_mode then "> " else "", i, ZOMBIE_WALKS[i].name)
end

local function refresh_labels()
    page:set_label("status", string.format("Now: %d dead near, %d hunting, %d cars removed", #order, hunting_count, cars_removed))
    page:set_label("states", string.format("Idle %d, wander %d, roam %d, investigate %d, search %d, alert %d, chase %d",
        state_counts.idle or 0, state_counts.wander or 0, state_counts.roam or 0, state_counts.investigate or 0,
        state_counts.search or 0, state_counts.alert or 0, state_counts.chase or 0))
    page:set_label("pool_up", string.format("Zombies kept around you: %d  (+5)", POOL_TARGET))
    page:set_label("pool_down", string.format("Zombies kept around you: %d  (-5)", POOL_TARGET))
    page:set_label("sight_up", string.format("Sight range: %d m  (+5)", math.floor(SIGHT_RANGE)))
    page:set_label("sight_down", string.format("Sight range: %d m  (-5)", math.floor(SIGHT_RANGE)))
    page:set_label("cap_up", string.format("Most hunting at once: %d  (+10)", MAX_HUNTERS))
    page:set_label("cap_down", string.format("Most hunting at once: %d  (-10)", MAX_HUNTERS))
    page:set_label("shot_up", string.format("Gunshot heard: %d m  (+20)", math.floor(SHOT_RANGE)))
    page:set_label("shot_down", string.format("Gunshot heard: %d m  (-20)", math.floor(SHOT_RANGE)))
    page:set_label("look_next", "Screen look: " .. (if look_index > 0 then LOOKS[look_index] else "none") .. "  (next)")
    page:set_label("look_up", string.format("Night screen look: %d%%  (+1)", math.floor(look_strength * 100 + 0.5)))
    page:set_label("look_down", string.format("Night screen look: %d%%  (-1)", math.floor(look_strength * 100 + 0.5)))
    page:set_label("fog_up", string.format("Night fog: %d%%  (+5)", math.floor(fog_strength * 100 + 0.5)))
    page:set_label("fog_down", string.format("Night fog: %d%%  (-5)", math.floor(fog_strength * 100 + 0.5)))
end

page:add_toggle("on", "Zombies on", "Off: the dead go back to being people.", true, function(on: boolean)
    want_enabled = on
end)
page:add_action("status", "Now: -", "What the mod sees (updated every 2 s).", function() end)
page:add_action("states", "States: -", "What the dead are doing (updated every 2 s).", function() end)
page:add_toggle("director", "Spawn director", "Moves zombies left behind to spots around you that you cannot see.", true, function(on: boolean)
    director_on = on
end)
page:add_action("pool_up", "Zombies kept around you", "How many the director keeps within 100 m (30% more at night).", function()
    POOL_TARGET = math.min(POOL_TARGET + 5, 120)
end)
page:add_action("pool_down", "Zombies kept around you", "How many the director keeps within 100 m (30% more at night).", function()
    POOL_TARGET = math.max(POOL_TARGET - 5, 0)
end)
-- No walk rows: the characters walk hunched on their own (walk_mode 4); see zombie-lab.luau.
page:add_toggle("run", "Run to catch up", "Off: they never run, they only shamble.", true, function(on: boolean)
    zombies_run = on
    CATCH_UP_RANGE = if on then CATCH_UP_RANGE_ON else 100000.0
end)
page:add_action("sight_up", "Sight range", "How far a zombie that can see you notices you.", function()
    SIGHT_RANGE = math.min(SIGHT_RANGE + 5, 80)
end)
page:add_action("sight_down", "Sight range", "How far a zombie that can see you notices you.", function()
    SIGHT_RANGE = math.max(SIGHT_RANGE - 5, 5)
end)
page:add_action("cap_up", "Most hunting", "How many hunt you at once by sight or by joining others.", function()
    MAX_HUNTERS = math.min(MAX_HUNTERS + 10, 150)
end)
page:add_action("cap_down", "Most hunting", "How many hunt you at once by sight or by joining others.", function()
    MAX_HUNTERS = math.max(MAX_HUNTERS - 10, 10)
end)
page:add_action("shot_up", "Gunshot heard", "How far a shot brings them.", function()
    SHOT_RANGE = math.min(SHOT_RANGE + 20, 200)
end)
page:add_action("shot_down", "Gunshot heard", "How far a shot brings them.", function()
    SHOT_RANGE = math.max(SHOT_RANGE - 20, 20)
end)
page:add_action("look_next", "Screen look", "The arcade game's colour looks, one after another, then none.", function()
    want_look = (look_index + 1) % (#LOOKS + 1)
end)
page:add_action("look_up", "Screen look strength", "How strong the screen look is.", function()
    look_strength = math.min(look_strength + LOOK_STEP, LOOK_MAX)
    want_look = look_index
end)
page:add_action("look_down", "Screen look strength", "How strong the screen look is.", function()
    look_strength = math.max(look_strength - LOOK_STEP, 0.0)
    want_look = look_index
end)
page:add_toggle("fog", "Night fog", "At night the arcade's low fog instead of the night screen look.", true, function(on: boolean)
    fog_on = on
end)
page:add_action("fog_up", "Night fog", "How thick the night fog is.", function()
    fog_strength = math.min(fog_strength + FOG_STEP, FOG_MAX)
end)
page:add_action("fog_down", "Night fog", "How thick the night fog is.", function()
    fog_strength = math.max(fog_strength - FOG_STEP, 0.0)
end)
page:add_toggle("light", "Arcade lighting at night", "The zombie arcade's lighting preset from dusk to dawn.", true, function(on: boolean)
    light_on = on
end)
page:add_toggle("heart", "Heartbeat at low health", "The arcade's heartbeat pulse on the screen below 35% health.", true, function(on: boolean)
    heart_on = on
end)
page:add_toggle("music", "Horde music", "The zombie arcade's music while a horde hunts you.", true, function(on: boolean)
    music_on = on
end)
page:add_toggle("weapons", "Some carry bats and clubs", "15% of new zombies carry a melee weapon; off takes them away.", true, function(on: boolean)
    want_weapons = on
end)
page:add_toggle("brawl", "Arcade brawling style", "The arcade zombies' brawling style; off puts the zombies near you back to their own.", true, function(on: boolean)
    want_brawl = on
end)
refresh_labels()
bridge:sync(true)

vise.on_tick(function(dt: number)
    poll_menu()
    sync_s += if dt > 0 and dt < 0.25 then dt else 1 / 60
    label_s += if dt > 0 and dt < 0.25 then dt else 1 / 60
    if label_s >= 2.0 then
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
    now_ms += dt * 1000

    if want_enabled ~= nil and want_enabled ~= enabled then
        enabled = want_enabled :: boolean
        if enabled then
            vise.log("[zombies] on")
        else
            release_all()
            atmosphere_off()
            if low_shaking then
                call("CAMERA::STOP_GAMEPLAY_CAM_SHAKING", "b->", true)
                low_shaking = false
            end
            vise.log("[zombies] off: the dead are people again")
        end
    end
    want_enabled = nil
    if want_look ~= nil then
        look_index = want_look :: number
        want_look = nil
        night_now = night_factor()
        applied_tc = -1
        local _, hour = call("CLOCK::GET_CLOCK_HOURS", "->i32")
        vise.log(string.format("[zombies] look: %s, night %d%% (game clock %s:00)", if look_index > 0 then LOOKS[look_index] else "none",
            math.floor(night_now * 100 + 0.5), tostring(hour)))
    end
    if want_weapons ~= nil then
        weapons_on = want_weapons :: boolean
        want_weapons = nil
        if not weapons_on then
            for _, ped in ipairs(order) do
                local z = zombies[ped]
                if z.armed and exists(ped) then
                    disarm(ped)
                end
                z.armed = false
            end
        end
        vise.log("[zombies] melee weapons " .. (if weapons_on then "on" else "off"))
    end
    test_keys()
    if want_brawl ~= nil then
        arcade_brawl = want_brawl :: boolean
        want_brawl = nil
        for _, ped in ipairs(order) do
            if exists(ped) then
                if arcade_brawl then
                    call("PED::_SET_PED_BRAWLING_STYLE", "h,u32->", ped, ARCADE_BRAWLING_STYLE)
                else
                    call("PED::_RESET_PED_BRAWLING_STYLE", "h->", ped)
                end
            end
        end
        vise.log("[zombies] arcade brawling style " .. (if arcade_brawl then "on" else "off"))
    end
    if not enabled then
        return
    end

    local ok, player = call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok or not vise.native.handle_valid(player) then
        return
    end

    hold_population(player)
    if want_walk ~= nil then
        walk_mode = want_walk :: number
        want_walk = nil
        -- A walk style is taken up with the next order: every zombie gets its order again.
        for _, ped in ipairs(order) do
            if exists(ped) then
                apply_walk(ped)
                local z = zombies[ped]
                if z.hunting then
                    hunt(z, ped, player, z.d)
                else
                    set_state(z, ped, "wander")
                end
            end
        end
        -- Whether the game knows the candidates as clip sets it can load (asked again 1 s later).
        local w = ZOMBIE_WALKS[walk_mode]
        if w.male ~= 0 then
            local function loaded(v: number): string
                local ok_l, yes = call("STREAMING::HAS_CLIP_SET_LOADED", "i32->b", as_i32(v))
                return if not ok_l then "?" elseif yes then "loaded" else "not loaded"
            end
            vise.timer.after(1000, function()
                vise.log(string.format("[zombies] walk clip sets after 1 s: 0x%08x %s, 0x%08x %s", w.male, loaded(w.male),
                    w.other, loaded(w.other)))
            end)
        end
        vise.log(string.format("[zombies] walk: %s on %d zombies", ZOMBIE_WALKS[walk_mode].name, #order))
    end
    if now_ms - last_traffic_ms >= TRAFFIC_SWEEP_MS then
        last_traffic_ms = now_ms
        sweep_traffic(player)
    end

    if now_ms - last_scan_ms >= SCAN_EVERY_MS then
        last_scan_ms = now_ms
        pending = nearby_peds(player)
        seen_last_scan = #pending
        for _ = 1, math.min(FAN_OUT, #order) do
            if fan_cursor > #order then
                fan_cursor = 1
            end
            local from = order[fan_cursor]
            fan_cursor += 1
            if exists(from) then
                for _, ped in ipairs(nearby_peds(from)) do
                    if zombies[ped] == nil and not skipped[ped] then
                        table.insert(pending, ped)
                    end
                end
            end
        end
    end
    local converted = 0
    while converted < CONVERT_PER_TICK and #pending > 0 do
        local ped = table.remove(pending) :: string
        local before = zombie_count()
        consider(ped, player)
        if zombie_count() > before then
            converted += 1
        end
    end

    think(player)
    hold_rates()
    direct(player)
    shake_on_damage(player)

    if flash_until_ms > 0 and now_ms >= flash_until_ms then
        flash_until_ms = 0
        applied_tc = -1
    end
    if now_ms >= next_clock_ms then
        -- (The game clock moves a minute every two seconds or so: once a second follows dusk and dawn.)
        next_clock_ms = now_ms + 1000
        local nf = night_factor()
        if nf ~= night_now then
            night_now = nf
            vise.log(string.format("[zombies] night %d%%", math.floor(nf * 100 + 0.5)))
        end
        update_lighting(light_on and night_now >= 0.5)
    end
    update_look()
    update_music()

    if now_ms - last_report_ms >= 10000 then
        last_report_ms = now_ms
        local ds = {}
        for _, ped in ipairs(order) do
            local z = zombies[ped]
            if z.hunting and #ds < 20 then
                table.insert(ds, string.format("%.0f%s@%.1f", z.d, if z.riding then "car" else "", z.speed))
            end
        end
        vise.log(string.format("[zombies] states: idle %d, wander %d, roam %d, investigate %d, search %d, alert %d, chase %d; heard %d; director: %s, moved %d",
            state_counts.idle or 0, state_counts.wander or 0, state_counts.roam or 0, state_counts.investigate or 0,
            state_counts.search or 0, state_counts.alert or 0, state_counts.chase or 0, noises_heard, director_note, moved_total))
        vise.log(string.format("[zombies] pulled out of pedestrian scenarios: %d", scenario_breaks))
        vise.log(string.format("[zombies] %d dead tracked, %d hunting (m: %s), %d people near at the last scan, %d unsticks, %d in combat, %d bites (last %s), %d cars removed, noticed by sight %d, joined %d, armed %d, music %d; passed over: story/player %d, far %d, train %d, animal %d, dead %d",
            #order, hunting_count, table.concat(ds, " "), seen_last_scan, unstuck_total, fighting_count, bites_total,
            last_bite_note, cars_removed, noticed_by_sight, joined_horde, armed_given, music_level, passed_over.story, passed_over.far,
            passed_over.train, passed_over.animal, passed_over.dead))
    end
end)

vise.on_unload(function(reason: string)
    if reason ~= "shutdown" then
        release_all()
    end
end)

if vise.ui.available() then
    vise.ui.on_hud(function()
        if enabled and show_hud then
            vise.ui.draw_text(24, 24, string.format("ZOMBIES  %d dead near  %d hunting", #order, hunting_count),
                0.9, 0.25, 0.25, 0.9)
        end
    end)
end

vise.log("[zombies] loaded: its controls are in VISE's menu (F4), Extensions & Custom Menus, Zombies")
