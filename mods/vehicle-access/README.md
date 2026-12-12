# Vanta Vehicle Access — v0.15.0

**Status:** in validation   ·   **Target:** build 1.0.2.1, VISE 0.4.0

Phase 1 of the survival stack: make a vehicle findable, enterable and serviceable.

v0.15 (T-201, T-202): unlock on foot through the nearby-vehicle list, legacy
`GET_CLOSEST_VEHICLE` search removed, automatic removal OFF at every load, and key 1 turned into
a timed, self-measuring road-population test. Run in game on 2026-12-12 (ledger L-028 to L-031):
on-foot unlock, repeat unlock and on-foot damage/repair work; the road-population disable did
**not** stop traffic and that hypothesis is retired.

> **Status:** the mod moved past this README's original design twice. Traffic clearing turned
> out to remove the very vehicles it was meant to unlock, and the "nearest car" search turned
> out not to work on this build. Both were measured in game, not guessed. The experiment log
> with dates, evidence and open questions lives in
> [`probes/vehicle-targeting-1.0.2.1.md`](../../probes/vehicle-targeting-1.0.2.1.md); this page
> describes what the mod does today.

## Keys

Key space is shared with `super_powers.luau`. A key can only belong to one script.

| Key | Action |
|---|---|
| **1** | road-population test (T-202) — **retired** after DOES NOT SUPPORT (L-031); do not run again without new evidence |
| **2** | read-only nearby vehicle classification (ignored during the road test) |
| **4** | unlock: the car you are entering (≤ 4 m), otherwise the nearest vehicle on foot (≤ 6 m); repeatable |
| **6** | repair your car, or the nearest one on foot (≤ 6 m) |
| **7** | toggle frame density overrides and automatic NPC vehicle removal; **OFF at every load** (ignored during the road test) |
| **8** | manually remove one eligible occupied NPC vehicle (ignored during the road test) |
| **9** | damage your car, or the nearest one on foot (≤ 6 m) |

All keys are the normal top-row digits, not the numpad. Key **3** (VISE API dump) and the
unused NUMPAD5/NUMPAD8 bindings were removed in v0.15. No F-key is bound. Use a disposable
offline save.

## How the target vehicle is found

Two different problems, two different answers.

**The car you are entering (top-row 4).** `PED::GET_VEHICLE_PED_IS_ENTERING` (`h,b->h`) returns
the vehicle when the player is in the entry animation. This is the working path. It was found by
searching the 1.0.2.1 catalog by name and hash: the previously used
`PED::GET_VEHICLE_PED_IS_TRYING_TO_ENTER` **does not exist in this build**, and calling it with
invented signatures raised `EXCEPTION_ACCESS_VIOLATION` inside the VISE trampoline and froze the
game. The signature for `ENTERING` is still a candidate from third-party static analysis, not
from VISE; it works in the tested context and nothing more is claimed.

**The car you are sitting in.** `PED::GET_VEHICLE_PED_IS_USING` (`h,b->h`) is confirmed in game
and used for the damage and repair keys.

**The car nearest to you on foot.** `GET_CLOSEST_VEHICLE` failed at 20 m and returned a distant
vehicle (54.36 m) at 80 m with flags 70 (L-001); v0.15 no longer calls it. `PED::GET_PED_NEARBY_VEHICLES`
(`h,buf->`, L-006/L-018) enumerates the vehicles around the player; v0.15 takes the nearest one
by distance to its origin, within 6 m, for keys 4, 6 and 9. "Nearest" is not "the one in front":
with two cars close by, the closer origin wins (L-022).

**Lock read-back.** Key 4 reads `VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS` (`h->i32`, verified
statically by VISE, never run by us) before and after the setter and logs the raw numbers. What
each value means on this build is not established; the door opening is still the real check.

## Reproducing the unlock test (v0.15)

The procedure T-201 runs once and later VISE upgrades re-run. Results go to the ledger.

1. Offline story mode, disposable save. Record whether godmode (`super_powers`) is on; automatic
   removal is always off at load in v0.15 (the ready line says so).
2. Confirm `vise.log` shows `[vehicle-access] ready v0.15.0 | automatic removal OFF at load`.
3. **On foot:** stand next to a locked parked car (the game shows its break-the-window prompt)
   and press **top-row 4** without entering. Expected:
   `UNLOCK BEGIN` → `UNLOCK TARGET source=nearest distance=<d>m lock_status=<a>` (d ≤ 6) →
   `UNLOCK SETTER RETURNED value=1 count=<n>` → `UNLOCK READBACK source=nearest lock_status <a> -> <b>`.
   Then try the door: it should open without breaking the window.
4. **While entering** (regression of L-019): start entering another locked car and press 4 during
   the entry animation. Expected `source=entering` and `distance` ≤ 4.
5. **Repeat:** press 4 again on a third car in the same load; `count` keeps increasing.
6. Failure lines: `UNLOCK NO TARGET within 6.0m (nearest <d>)`, `UNLOCK SKIPPED player is in (or
   getting into) a vehicle`, `UNLOCK SETTER ERROR`.
7. Copy `vise.log` right away; it is overwritten at the next launch.

Last confirmed: 2026-12-12 on **v0.15.0**, VISE 0.4.0: on foot, two parked cars, `distance=1.76m`
and `1.98m`, `lock_status 7 -> 1`, doors opened and the cars could be entered, repeat works
(L-028, L-029). The entering path (step 4) was last run on v0.14.9 (L-019) and not repeated on
v0.15. Earlier: 2026-12-11 on v0.14.5, VISE 0.3.2.

## Status on VISE 0.4.0 (T-104, 2026-12-12)

Every key was exercised once by the owner on VISE 0.4.0, with no crash. Ledger rows L-017 to L-024
and L-108 to L-111 have the log excerpts.

| Key | Result on 0.4.0 |
|---|---|
| 2 | works: nearby enumeration survives VISE 0.4.0's aligned `buf` copy (L-018) |
| 4 | works: unlock of the car being entered (L-019) |
| 9 | damage applied and a tyre burst, but the read-back was engine **0.50** / body **0.88** for a write of 0.9 / 0.85 (L-020, open) |
| 6 | works: back to 1.00 / 1.00, tyres fixed (L-021) |
| 8 | works: removes the **nearest** eligible occupied NPC vehicle by distance, which is not always the one in front of the player (L-022) |
| 7 | works: automatic removal, 7 confirmed deletions in one window; spawning continues (L-023, L-011) |
| console | syncs on 0.4.0; the page was not opened on screen in this run (L-109) |

Observed side effect, cause not investigated: NPCs lying in the street after some removals (L-024).
Script ticks fell as low as 5.2 Hz during the first minute of the session (L-108).

## Traffic modes (v0.15)

Key 7 enables per-frame density overrides and one eligible occupied NPC vehicle removal per
second, at 3-45 m. Filters exclude empty vehicles, the player/entry vehicle, trains and
unrecognized/non-ambient occupants. These filters are not a guarantee against all mission
or scripted edge cases. The user's tests confirmed actual removals, but vehicles still spawn.
Since v0.15 it is **OFF at every load**: a value stored by an earlier session is ignored and
reset (the T-104 run started with removal on by accident). Key 8 performs one manual removal.

## Road-population test (key 1, T-202)

The question: does `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION(true, false)` stop NPC vehicles
at the source? It is the last source-level hypothesis left (L-011 and L-012 failed); the
arguments are `bDisableVehicles`, `bDisablePeds` per the VISE re-deep docs, and VISE documents
the effect as scoped to the active script thread (static, L-013).

Key 1 runs **one** measured run with three fixed windows at the same spot:

| Window | Length | What changes |
|---|---|---|
| baseline | 90 s | nothing |
| disabled | 150 s | `DISABLE_AMBIENT_ROAD_POPULATION(true, false)` at the start |
| restored | 90 s | `ENABLE_AMBIENT_ROAD_POPULATION()` at the start |

- **Instrument:** the nearby-vehicle list, sampled once a second. A handle not seen before in
  the run is an *arrival*; an arrival with a driver is the spawn proxy. Every 15 s a `ROAD BUCKET`
  line, at the end of each window a `ROAD PHASE` line, at the end a `ROAD VERDICT` line.
- **Controls:** key 7's overrides and the automatic removal are switched off for the run; keys
  7, 2 and 8 are ignored until it ends. Godmode is not touched: record it.
- **Stops and restores** when key 1 is pressed again, when the player moves more than 10 m from
  the start point, or gets into a vehicle. If that happens before the disable call, nothing
  changed and 1 starts again; after it, relaunch the game before another run (one variable per
  launch). A script reload or removal also calls the enable native from `vise.on_unload`, and a
  `vise.mods.restore_all` event aborts the run (and switches key 7 off) on the next tick. A failed
  enable is only logged: restart the game then. Closing the game needs no restore.
- **Decision rule, fixed before the run:** inconclusive if the baseline has fewer than 4
  occupied arrivals; *effect* if occupied arrivals in the last 60 s of the disabled window are at
  most a quarter of the baseline rate over 60 s; *restored* if the restored window has at least
  half the baseline's occupied arrivals. The verdict line applies this rule; the owner's view of
  the road is recorded next to it.
- **Limits of the instrument:** a car that drives into range from far away counts as an arrival
  even if it spawned before the disable, which is why the verdict looks at the end of the
  disabled window; the list was never seen above 16 entries, so a saturated list undercounts;
  whether a handle can be reused by a new entity is unknown.
- If the verdict is DOES NOT SUPPORT, the hypothesis is retired (`failure-reproduced`), not
  tuned.

**Result (2026-12-12): DOES NOT SUPPORT.** Baseline 19 occupied arrivals in 90 s; 14 in the last
60 s of the disabled window (effect would have needed ≤ 3.2); 18 after restoring. The owner saw
traffic keep coming. Hypothesis retired (L-031). **Known limitation:** Vehicle Access cannot stop NPC traffic at the
source; only removal (keys 7/8) works. Source-level blocking is future research, not an open
task. Key 1 stays in v0.15 only as the record of the run and should go in the next code change. Do not run alongside the zombie mod's density controller or the vise-menu population
  page.

## Natives used (v0.15)

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID`, `ENTITY::GET_ENTITY_COORDS`, `ENTITY::DOES_ENTITY_EXIST`, `ENTITY::IS_ENTITY_A_VEHICLE` | `->h`, `h,b->v3`, `h->b`, `h->b` | used by every row below | runtime-confirmed (as part of those paths) |
| `PED::GET_VEHICLE_PED_IS_USING` | `h,b->h` | L-005 | runtime-confirmed |
| `PED::GET_VEHICLE_PED_IS_ENTERING` | `h,b->h` (`false`) | L-003, L-019 | runtime-confirmed (entry context) |
| `PED::GET_PED_NEARBY_VEHICLES` | `h,buf->` | L-006, L-018, L-029 | runtime-confirmed (enumeration and on-foot targeting) |
| `VEHICLE::SET_VEHICLE_DOORS_LOCKED` | `h,i32->` (`1`) | L-004, L-019, L-029 | runtime-confirmed (vehicle being entered; parked car on foot) |
| `VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS` | `h->i32` | L-025, L-028 | runtime-confirmed: locked parked car `7`, after unlock `1`; other values unknown |
| `VEHICLE::SET/GET_VEHICLE_ENGINE_HEALTH`, `SET/GET_VEHICLE_BODY_HEALTH` | `h,f32->`, `h->f32` | L-007, L-020, L-021 | runtime-confirmed; read-back deviation open (T-205) |
| `VEHICLE::SET_VEHICLE_TYRE_BURST`, `SET_VEHICLE_TYRE_FIXED`, `SET_VEHICLE_FIXED` | `h,i32,b,f32->`, `h,i32->`, `h->` | L-010, L-009, L-021 | runtime-confirmed |
| `VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS`, `_IS_VEHICLE_ANY_TYRE_BURST` | `h->i32`, `h->b` | L-020, L-021 | runtime-confirmed (read) |
| density setters (general, random, roads `0x48E24B3273B0167D`, parked) | `f32->` | L-011 | runtime-confirmed; does not stop spawning |
| sweep chain: `IS_PED_A_PLAYER`, `GET_ENTITY_POPULATION_TYPE`, `GET_ENTITY_MODEL`, `IS_THIS_MODEL_A_TRAIN`, `GET_VEHICLE_CLASS`, `GET_PED_IN_VEHICLE_SEAT`, `GET_VEHICLE_MODEL_NUMBER_OF_SEATS`, `SET_ENTITY_AS_MISSION_ENTITY`, `DELETE_VEHICLE` | see code | L-014, L-022, L-023 | runtime-confirmed (removal) |
| `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION` / `ENABLE_AMBIENT_ROAD_POPULATION` | `b,b->` (`true,false`) / `->` | L-013, L-027, L-031 | failure-reproduced: calls return, traffic continues; retired |

## What is signed, what is measured

**Density overrides are signed, but insufficient to stop spawning.** The implementation uses
general/random/roads multipliers at 0 and parked at 1. The general setter also affects parked
density, so these calls do not prove that parked spawning is unchanged. Pedestrian density is
not overridden by this mod. See the probe log for the failed persistent-cap test and pending
road-population experiment.

**Vehicle health is 0..1 on this build, in both directions.** This cost two wrong runs:

- `SET_VEHICLE_ENGINE_HEALTH(h, 600)` clamps to `1.0`: the car is pristine, not wounded.
- `SET_VEHICLE_ENGINE_HEALTH(h, 0.6)` is already fatal: the engine dies, then catches fire.
  GTA V's 0..1000 scale does not apply here, and 60% is past the wreck threshold.
- A wounded-but-drivable car lives at **0.9 engine / 0.85 body**.

**Setters land one tick late.** Reading back in the same tick returns the previous value, so every
write is followed by a deferred read (`READ_DELAY = 0.25`) before anything is reported. Without it
the toast announced 100% after writing 25%.

**Broken-off parts have no reset native.** `SET_VEHICLE_FIXED` is the only path that reattaches
them; the per-part numeric setters do not. A parts system that repairs one piece at a time
therefore cannot use `SET_VEHICLE_FIXED` without also resetting everything else.

**Hotwire is inverted from the name.** `SET_VEHICLE_NEEDS_TO_BE_HOTWIRED(h, true)` makes the car
require a hotwire, and in doing so it disables the throttle until the minigame is done: the car
starts and then does not move. Pass `false` for "get in and drive".

**Door lock value `1` opens the door** and was confirmed in game; other enum values were never
swept.

## Feedback and logging

A `vise.gameui.notice` toast reports results. Two UI paths are avoided on this install:

- The VISE overlay `draw_text` path renders nothing here.
- `GameUI.hint` draws its own W/S/E/D navigation footer that captures the keyboard, which broke
  steering mid-drive.

A notice is passive: it appears, expires, never takes input.

Bare function keys (F7/F8) were the first binding and were abandoned: `vise.input` only observes
keys, it cannot swallow them, so every press also reached the game (F8 moved the clock from
08:43 to 10:49). `MenuBridge.bind_key` chords do not block it either. Top-row digit keys are used; the game can still receive them.

## Watching it happen

`vise.log` is buffered, so it looks frozen until enough lines accumulate. A live shell view is
clearer than the in-game menu:

```powershell
Get-Content -LiteralPath '<LarpRoot>\bin\vise.log' -Wait -Tail 40 | Select-String 'vehicle-access'
```

The bundled `scripts\reminder.luau` example logs a line per second and drowns everything else; it
lives in `scripts\.disabled\` here.

Runtime results for every native this mod uses are in
[`research/RUNTIME-LEDGER.md`](../../research/RUNTIME-LEDGER.md). Rows L-001 to L-014 were recorded
on VISE 0.3.2; L-017 to L-024 re-confirm the ones this mod depends on, on VISE 0.4.0.

## Known unknowns

- The BOOL argument of `GET_VEHICLE_PED_IS_ENTERING`. Only `false` was exercised.
- Which tyre index `SET_VEHICLE_TYRE_BURST` maps to which corner. `0` bursts a tyre; the corner
  is unverified.
- Whether road-population disable works globally and can be restored across script contexts.
- The entering path of key 4 on v0.15 (unchanged code, not re-run), unlock on trucks, bikes or
  occupied cars, and whether the unlocked car needs a hotwire to drive away. Wider traffic-filter
  regression tests remain pending.
- How to stop NPC road traffic at the source: frame multipliers (L-011), the random density cap
  (L-012) and the road-population disable (L-031) all failed from this script context.
- Improvement noted, not built: the Vanta Console page is hard to read and truncates long lines
  (L-112).
- What the values of `GET_VEHICLE_DOOR_LOCK_STATUS` mean on this build (L-025).
- Whether a handle in the nearby list can be reused by a newly created entity (matters for the
  road test's arrival count).
- Why key 9 reads back 0.50 / 0.88 after writing 0.9 / 0.85 on VISE 0.4.0 (L-020).
- Why NPCs were seen lying in the street after removals (L-024).
