# Vanta Fuel — v0.1.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0 · **Task:** T-501

## What it does

Fuel and engine wear for the car the player drives.

1. **Fuel per vehicle.** A car seen for the first time gets 35–90 % of a 50 L tank. The amount is
   derived from its handle, so it stays the same for that car during the session.
   - While the player drives and the engine reads as running, fuel drains by 0.002 L/s at idle
     plus 0.0016 L/s per m/s of speed. At 20 m/s that is about 2 L/min, so a full tank lasts
     about 22 minutes.
   - At 0 L the engine is switched off and held off while the player sits in the car.
   - Warnings at 25 %, 10 % and empty, once each.
2. **Refuel.**
   - *Jerry can* (`jerry_can`, from `vanta-inventory`): standing next to the car you last drove,
     the game's prompt shows **REFUEL - JERRY CAN xN (pct)**. Pressing it asks `vanta-inventory`
     to take one can and adds 10 L.
     - A can used from the inventory page is applied to the car you are in or standing next to.
     - With no car nearby, the can is given back.
   - *Fuel point*: a fixed point with the prompt **FILL UP vN (pct)** that fills the last car you
     drove, if it is parked within 10 m. It is free; there is no money system yet.
     - No real station coordinates are known yet. Key **0** places a test point where you stand
       and saves it; key 0 again next to it removes it. Copy coordinates from the log into
       `FIXED_STATIONS`.
3. **Maintenance.**
   - The engine wears by 0.02 per km driven, double above 35 m/s. A worn engine burns up to 50 %
     more fuel. At 100 % wear it stops like an empty tank.
   - Condition = the worse of (1 − wear) and the game's own engine health. Engine health is read
     every 2 s while driving.
   - Next to the car, **REPAIR ENGINE - KIT xN (pct)** takes one `repair_kit`. It resets the wear
     and writes engine health **1.0**, the only value this mod ever writes (L-021). It then reads
     the value back 0.25 s later and logs both.
4. **Display.**
   - Notices only (`vise.gameui.notice`, L-104): on entering a car, at each warning level, and on
     key **3**.
   - No `ui_kit` (T-402).
   - No vise-menu or `vanta_console` page: `vise.menu.sync` writes one shared file, last writer
     wins. A page from this script would replace the console page that `vehicle-access` keeps
     there.

## Keys and settings

| Key | Action |
|---|---|
| 3 | status notice of your car, or of the last car (fuel %, litres, engine %) |
| 0 | on foot: place a test fuel point here, or remove the one within 5 m |
| Shift+3 | TEST: drain the car you are in to 1 L |
| Shift+0 | TEST: ask `vanta-inventory` for one jerry can and one repair kit (`give`) |
| the game's interaction button | the refuel / repair / fill-up prompts |

Key map (`docs/MODDING-NOTES.md` §5b): top-row 3 and 0 are not used by any listed script.
- `vehicle-access` uses 1, 2, 4, 6, 7, 8 and 9.
- No F-key is used.
- `vise.input` cannot swallow keys, so the game also sees 3 and 0.
- The Manager needs to add both keys to the map.

Settings: the `CONFIG` table at the top of the script.
- Capacity, start range, burn and wear rates, jerry-can litres, ranges, item ids and keys.
- `stop_method`, which picks how an empty car is stopped:
  - `"engine_off"` (default) calls `SET_VEHICLE_ENGINE_ON(veh, false, true, true)` whenever the
    engine reads as running, at most every 0.1 s.
  - `"hotwire"` calls `SET_VEHICLE_NEEDS_TO_BE_HOTWIRED(veh, true)` once. This was confirmed to
    disable the throttle (L-008). It is restored with `false`.

`FIXED_STATIONS` holds the fuel points that always exist; it is empty for now.

## Natives used

All calls are inside `vise.on_tick` and wrapped in `pcall`. No call is made at load, in an event
handler, or at `shutdown`. Evidence cards came from the `native-evidence` subagent on 2026-12-12,
using the 0.4.0 bundle profile, `data/vise-signatures-1.0.2.1.json`, VISE's shipped scripts and
the ledger.

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID` (`0x6471F11FF69D8A77`) | `->h` | none of its own; same use as vehicle-access / vanta-inventory | static |
| `PED::GET_VEHICLE_PED_IS_USING` (`0xE5D157829F6B52FE`) | `h,b->h` (`false`) | L-005 | runtime-confirmed (driving) |
| `ENTITY::DOES_ENTITY_EXIST` (`0xD1F0E9882BD42914`) | `h->b` | none of its own | static |
| `VEHICLE::GET_PED_IN_VEHICLE_SEAT` (`0x8F49AC9944BF22DD`) | `h,i32->h` (seat `-1` = driver, our assumption) | used inside L-014/L-022/L-023 sweeps | static; **check step** |
| `VEHICLE::GET_IS_VEHICLE_ENGINE_RUNNING` (`0xD33613CFE552CF8A`) | `h->b` | none | static (VISE `vehicle_helpers`); **check step** |
| `ENTITY::GET_ENTITY_SPEED` (`0x5ACC207E04945AEF`) | `h->f32` (VISE treats it as m/s) | none | static; **check step** |
| `ENTITY::GET_ENTITY_COORDS` (`0x6C660BB25792A0F9`) | `h,b->v3` (`true`) | none of its own | static |
| `VEHICLE::SET_VEHICLE_ENGINE_ON` (`0x3465D18749B305EB`) | `h,b,b,b->`: `(false, true, true)` to stop, `(false, true, false)` to release | none; VISE only calls `(true, true, false)` | static; the meaning of the bools is **unknown**; **check step** |
| `VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED` (`0xE645C63385285F13`) | `h,b->` | L-008 | runtime-confirmed (only with `stop_method = "hotwire"`) |
| `VEHICLE::GET_VEHICLE_ENGINE_HEALTH` (`0xBC4DDF7E6F240053`) | `h->f32` | L-007, L-020, L-030 | runtime-confirmed; read-back deviation open (T-205) |
| `VEHICLE::SET_VEHICLE_ENGINE_HEALTH` (`0x74B9AB107423A466`) | `h,f32->` (only `1.0`) | L-007, L-021 | runtime-confirmed |
| through `prompt_helpers` (VISE 0.4.0): `PLAYER::_REGISTER_STANDALONE_INTERACTION`, `_GRANT_INTERACTION`, `_GET_HAS_INTERACTION_BEEN_COMPLETED`, `_UNREGISTER_STANDALONE_INTERACTION`, `IS_PLAYER_CONTROL_ON`, `VISE::_SET_INTERACTION_PROMPT_TEXT` | the library's | L-106, L-107 | **unvalidated** (hypothesis); never called directly |

Not used, and why:
- **No fuel native exists in the 0.4.0 profile.** There is no `GET/SET_VEHICLE_FUEL_LEVEL` or
  variant, so fuel is our own model.
- `GET/SET_VEHICLE_PETROL_TANK_HEALTH` are tank damage, not quantity.
- `SET_VEHICLE_UNDRIVEABLE` has no signature.
- `PAD::DISABLE_CONTROL_ACTION` sits in the file that is the T-402 crash suspect.

## Requirements and conflicts

- VISE 0.4.0, with `prompt_helpers.luau` in `scripts\lib\`. Without it the script still loads
  (`prompts off`): keys and notices still work, refuel and repair do not.
- `vanta-inventory` for the jerry can and the repair kit (`vise.events`).
  - This mod uses `take`, `give` and `query`, and listens to `result`, `state` and
    `item_consumed`.
  - Item ids are `CONFIG.jerry_item` / `CONFIG.kit_item` (`jerry_can`, `repair_kit`). Their
    definitions belong to S2's registry.
  - Without `vanta-inventory`, pressing a prompt says "Vanta Inventory is not running." and
    nothing is taken.
- `vehicle-access`: no shared key. Its key 9 lowers engine health; this mod reads that and shows
  the repair prompt, which is the easiest way to test a repair.
- Storage (`.data\vanta-fuel.json`): `stations` holds test fuel points as `{ id, x, y, z }`, about
  50 bytes each, 16 at most.

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-fuel` runs two files, 13 model cases and 30
whole-script cases, against a scripted world and a fake inventory on the event bus.

In game: the step-by-step script with the expected `vise.log` lines is in
`management/handoffs/T-501.md`. Every line of this mod starts with `[vanta-fuel]`:
- load and enter: `ready v0.1.0`, `new v1 fuel=…`, `ENTER v1 …`
- fuel: `FUEL LEVEL v1 0 -> 1`, `STOP v1 needed (empty)`, `STOP v1 engine-off call #1`
- refuel and fuel points: `REFUEL v1 jerry can +10.0 L`, `RELEASE v1 (refuelled)`,
  `STATION t1 placed at …`
- repair: `REPAIR v1 …`, `REPAIR READBACK v1 wrote 1.00 read …`
- unload: `unloaded (reload)`

## Known limits and unknowns

- **Persistence:** fuel and wear live in memory for the session only. No native gives a car an
  identity that survives a reload:
  - no plate-text native is in the profile;
  - `DECOR_*` has no signatures;
  - `GET_ENTITY_MODEL` names the model, not the car.

  After a reload or a new session, every car starts again from its handle-derived level. Test fuel
  points are saved.
- Handles can be reused by the game for a new car, which then inherits the old car's record. Not
  observed; not guarded.
- Whether `SET_VEHICLE_ENGINE_ON(false, true, true)` keeps the engine off under throttle, and
  whether `(false, true, false)` lets it start again after refuelling, is unknown. Both are steps
  in the in-game script, and `stop_method = "hotwire"` is the fallback.
- Engine health: the mod never writes intermediate values, because of L-020 (writing 0.9 read
  0.50). Wear lives in the model, and the game's reading only lowers the displayed condition.
  This avoids a write/read feedback loop. Whether the game's own engine damage is on the same
  0..1 scale as the L-020 read-back is T-205's question.
- Prompts: whether the game shows them, at what distance, and which button completes them is
  L-107 (hypothesis).
  - The jerry-can and repair prompts sit 0.3 m and 0.9 m above the car's origin.
  - Two prompts close together may show as one, and the interaction button may also be the
    enter-vehicle button.
  - These are check steps.
- `GET_ENTITY_SPEED` is assumed to be in m/s (VISE's own scripts assume it); if not, the burn
  rates scale.
- `vise.mods.restore_all` removes the prompts and releases every engine the mod holds off. A
  car released this way is not stopped again until it is refuelled or repaired.
- Requests to `vanta-inventory`:
  - One request per action is in flight at a time; a second press waits.
  - An answer that comes after the 3 s timeout is honoured by giving the item back.
  - A refused or unanswered give-back shows a notice ("Could not return …").
- Seat `-1` is assumed to be the driver. If the seat read fails, the player counts as the driver.
- A passenger's car is not drained. Cars the player is not in are not tracked.

## Provenance and licence

Original code for this repository (MIT). Uses VISE's `prompt_helpers` (MIT, shipped with VISE, not
copied here). API facts come from the VISE 0.4.0 bundle: `sdk/luau/vise.d.luau`,
`scripts/lib/prompt_helpers.luau`, `menu_bridge.luau` and `vehicle_helpers.luau`.
