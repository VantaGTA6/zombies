# Survival systems: what the catalog already supports

Measured against build `1.0.2.1` and the 6,829-native catalog in this repository.
"Documented ABI" means the native has a compact ABI string (the same token format
`vise.native.call` consumes), so it can be *called* without further reverse engineering. It says
nothing about whether the call *works*: runtime results live in
[`RUNTIME-LEDGER.md`](RUNTIME-LEDGER.md), and the last column below summarises them.
"Unvalidated" means no signature from VISE, no `verified-*` tier from ScriptHook VI and no
deep-RE confirmation: it needs a probe before it can carry a system.

> **Having a signature is not having a working native.** The signature catalog suggests an ABI but cannot guarantee a call will
> not crash or that the native does what its name suggests in this build.
> `GET_CLOSEST_VEHICLE` has a signature and still returned `null` with a parked car 2 m away.
> Every system below must be confirmed in game before it is trusted, and the result belongs in
> `probes/`.

## Coverage

| System | Natives | Documented ABI | Unvalidated | Runtime evidence (2026-12-12) |
|---|---|---|---|---|
| Vehicle access | 5 | 5 | 0 | entry-context unlock confirmed in one scenario (L-003, L-004); closest-vehicle search fails (L-001) |
| World density | 6 | 6 | 0 | **setters return but traffic keeps spawning** (L-011, L-012); removal works (L-014) |
| Vehicle health | 11 | 11 | 0 | confirmed, scale 0..1 (L-007) |
| Vehicle parts | 3 | 3 | 0 | full repair reattaches parts; no per-part reattach (L-009) |
| Props / building | 3 | 3 | 0 | none |
| Ped creation | 4 | 3 / 4 | 1 | none; `VISE::_CREATE_PED` arrives with VISE 0.4.0 |
| Game inventory (`INVENTORY::`) | 97 | 29 | 55 | none |
| Item database (`ITEMDATABASE::`) | 85 | 15 | 31 | none |
| World pickups | 18 | 5 | 9 | none |
| Dealers / prices | 2 | 1 | 1 | none |

## Documented calls and what happened when we used them

```lua
-- 1. world density (multipliers apply to the current frame, so call them on tick)
--    Measured: the setters return, but ambient traffic keeps spawning (ledger L-011/L-012).
--    The pedestrian multiplier below has not been tested by us.
vise.native.call("VEHICLE::SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
vise.native.call("VEHICLE::SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.0)
vise.native.call("PED::SET_PED_DENSITY_MULTIPLIER_THIS_FRAME", "f32->", 0.2)

-- 2. target a vehicle
-- the one the player is entering (confirmed in game, signature is a candidate)
vise.native.call("PED::GET_VEHICLE_PED_IS_ENTERING", "h,b->h", ped, false)
-- the one the player is driving (confirmed in game)
vise.native.call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
-- do NOT use VEHICLE::GET_CLOSEST_VEHICLE for interaction: it misses close vehicles

-- 3. access
vise.native.call("VEHICLE::SET_VEHICLE_DOORS_LOCKED", "h,i32->", veh, 1)  -- 1 opens, confirmed
vise.native.call("VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED", "h,b->", veh, false) -- true kills the throttle

-- 4. condition: 0..1 on this build, setters land one tick late
local engine = vise.native.call("VEHICLE::GET_VEHICLE_ENGINE_HEALTH", "h->f32", veh)
local body = vise.native.call("VEHICLE::GET_VEHICLE_BODY_HEALTH", "h->f32", veh)
local lost = vise.native.call("VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS", "h->i32", veh)
vise.native.call("VEHICLE::SET_VEHICLE_ENGINE_HEALTH", "h,f32->", veh, 0.9)
vise.native.call("VEHICLE::SET_VEHICLE_TYRE_BURST", "h,i32,b,f32->", veh, 0, false, 0.0)

-- 5. repair: SET_VEHICLE_FIXED is the only path that reattaches broken-off parts
vise.native.call("VEHICLE::SET_VEHICLE_FIXED", "h->", veh)

-- 6. spawn a prop (supply drop crate)
local obj = vise.native.call("OBJECT::CREATE_OBJECT", "u64,v3,b,b,i32,b,i32,u64,i32->u64",
    model, x, y, z, true, true, false, 0, true, 0, 0)

-- 7. the game's own world prompt, with the script's own words
--    see scripts/lib/prompt_helpers.luau: at(x,y,z), on(entity), pressed(id), set_text(id)
local Prompt = require("prompt_helpers")
local id = Prompt.at(x, y, z, "E PARA NEGOCIAR")
```

`SET_VEHICLE_FIXED` repairs everything at once. A maintenance system that needs parts instead
should drive `SET_VEHICLE_ENGINE_HEALTH` / `SET_VEHICLE_BODY_HEALTH` / `SET_VEHICLE_TYRE_BURST`
piecewise, which is also the only way to make a repair feel gradual.

## Ped creation: no `CREATE_PED` in this catalog

`PED::CREATE_PED` and `PED::DELETE_PED` have **no signature** here, so the GTA V way of spawning an
NPC is not available unvalidated. Three variants carry a compact signature instead:

```
PED::_CREATE_PED_VARIANT          u32,v3,f32,b,b,b,u64,b,v2,u64,i32->u64
PED::_CREATE_PED_WITH_FLAGS       u32,v3,f32,b,b,b,u64,b,v2,u64,i32->u64
PED::_CREATE_PED_POPULATION_SET   u32,v3,f32,b,b,b,u64,b,v2,u64,i32->u64
```

Which one spawns a usable NPC is unproven. Treat this as the one probe that an NPC dealer needs,
and stage the dealer so it works without it (see the build order).

## Blocked on unknown signatures

96 natives that a survival server needs are not validated by any source
(`probes/probe_list_survival.json`). The important ones:

- **Inventory internals** (55): adding, moving and querying items. The game has a real item
  system, so this is where the inventory UI would live.
- **Item database** (31): item metadata, buyable awards, instance GUIDs.
- **Pickups** (9): placing loot in the world.
- **Dealers / prices** (1): the shop-cost path.

Only 3 of the 96 declare zero argument cells, so most need a hand-built argument layout before
they can be probed. That is the real cost of the inventory system, not the calling itself.

## Build order

1. **Vehicle access.** Prototype. The contextual target (`GET_VEHICLE_PED_IS_ENTERING`) and door
   unlocking are confirmed in one tested scenario; nearby enumeration is confirmed. Remaining:
   proximity-only unlocking, wider vehicle coverage, and re-confirmation on the target VISE
   version (tasks T-104, T-201).
2. **Vehicle condition.** Engine/body/petrol health plus broken-off parts read-outs. Partially measured; this is the state the parts economy will act on.
3. **Parts as server state.** Keep the part requirement in the server (a future server-authoritative layer), not in the client
   script: a client that decides whether you own a part is a client that can be edited.
4. **A source for items.** The inventory decision (game-native vs server-side) cannot be made
   until there is something to hold. An interaction point that hands over items, staged so it
   needs no new native, unblocks this: a fixed world prompt with its own words
   (`prompt_helpers`) is already working and can carry a dealer today.
5. **NPC dealer.** Adds a body to the point above. Depends on the `_CREATE_PED_*` probe; ship it
   as an upgrade to an interaction that already works, never as the first step.
6. **Inventory.** Decide first whether to use the game's native inventory or a server-side one.
   Mixing both is how duplication bugs are born.
7. **Supply drops and events.** Needs `OBJECT::CREATE_OBJECT` (signed) plus the pickup natives
   (unvalidated). Placeable today as a prop; lootable only after the pickups are probed.

## Rule of thumb

Anything that decides **who owns what** belongs on the server. The natives above are for making
the client *show* and *feel* the state; using them as the source of truth gives a game that can
be cheated with a script editor.
