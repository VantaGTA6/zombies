# Runtime ledger

One row per native or behaviour **tested in game**, plus experiments that are designed but have not
run. Read it before proposing a test; do not repeat a `failure-reproduced` or HOLD row without a new,
documented reason. Levels are defined in `AGENTS.md` §4.

Environment for every row below unless stated otherwise: build `1.0.2.1`, larp `1.3.1`,
**VISE `0.3.2`**, offline story mode. Rows must be re-confirmed after a VISE upgrade (D-002).

Seeded on 2026-12-12 from `probes/vehicle-targeting-1.0.2.1.md`, `mods/vehicle-access/README.md`,
`docs/MODDING-NOTES.md` and the last `vise.log` (session of 2026-12-11). The earlier logs were
overwritten by later launches, so rows marked *(log lost)* rely on the excerpts quoted in those
documents and on the owner's report.

## Native calls

| ID | Native (hash) | Signature used | Context / arguments | Result | Level | Date | Source |
|---|---|---|---|---|---|---|---|
| L-001 | `VEHICLE::GET_CLOSEST_VEHICLE` | `v3,f32,u64,i32->h` | on foot beside a parked car; model 0; radius 20 m flags 70/0, 80 m flags 70/0 | null at 20 m (both flags) and 80 m flags 0; a car 54.36 m away at 80 m flags 70 | failure-reproduced (unfit for interaction targeting) | 2026-12-11 | targeting log v0.14.1 *(log lost)* |
| L-002 | `PED::GET_VEHICLE_PED_IS_TRYING_TO_ENTER` | guessed layouts | — | not in the 1.0.2.1 profile; `EXCEPTION_ACCESS_VIOLATION` in the VISE trampoline, game froze | failure-reproduced — **do not call** | 2026-12-10/11 | Vehicle Access README *(log lost)* |
| L-003 | `PED::GET_VEHICLE_PED_IS_ENTERING` (`0x27C85A0306D96E51`) | `h,b->h` (third-party static analysis) | player ped, `false`, during the entry animation | `ENTER HIT distance=1.50m`; first attempt in another run returned NULL | runtime-confirmed (entry context, `false` only) | 2026-12-11 | targeting log v0.14.2/v0.14.5 *(log lost)* |
| L-004 | `VEHICLE::SET_VEHICLE_DOORS_LOCKED` | `h,i32->` | vehicle from L-003, distance 1.55 m, value `1` | `UNLOCK SETTER RETURNED`; owner reports the locked car became enterable | runtime-confirmed (one scenario; visual result owner-reported) | 2026-12-11 | targeting log v0.14.5 *(log lost)* |
| L-005 | `PED::GET_VEHICLE_PED_IS_USING` | `h,b->h` | player driving, `false` | returns the current vehicle | runtime-confirmed | 2026-12-10 | Vehicle Access README *(log lost)* |
| L-006 | `PED::GET_PED_NEARBY_VEHICLES` (`0x05DEF27D30079634`) | `h,buf->`; count at +0x10, 16-byte handles from +0x28 | player on foot, read-only | `NEARBY COUNT 16`, `valid=10`, nearest 2.87 m | runtime-confirmed | 2026-12-11 | `vise.log` 2026-12-11 |
| L-007 | `VEHICLE::SET_VEHICLE_ENGINE_HEALTH` / `SET_VEHICLE_BODY_HEALTH` + getters | `h,f32->` / `h->f32` | own vehicle | scale is 0..1 both ways; 600 clamps to 1.0; 0.6 is fatal (engine dies, fire); 0.9/0.85 = damaged but drivable; a read in the same tick returns the old value | runtime-confirmed (small sample) | 2026-12-10 | commits `74de629`…`21d7f8c`, README |
| L-008 | `VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED` | `h,b->` | `true` | car starts but the throttle is disabled until the hotwire interaction completes | runtime-confirmed — pass `false` | 2026-12-10 | commit `18f0e9e`, README |
| L-009 | `VEHICLE::SET_VEHICLE_FIXED` | `h->` | car with broken-off parts | parts reattached (full repair); per-part setters do not reattach | runtime-confirmed | 2026-12-10 | commit `2b9ca68`, README |
| L-010 | `VEHICLE::SET_VEHICLE_TYRE_BURST` | `h,i32,b,f32->` | index 0, `false`, 0.0 | a tyre bursts; which corner index 0 maps to is unknown | runtime-confirmed (corner unknown) | 2026-12-10 | README |
| L-011 | `VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME`, `SET_RANDOM_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME`, `0x48E24B3273B0167D` (roads), `SET_PARKED_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME` | `f32->` each | every tick: 0 / 0 / 0 / 1 | all setters return; traffic keeps circulating (owner screenshots) | failure-reproduced (insufficient to stop spawning) | 2026-12-11 | `vise.log` + targeting log |
| L-012 | `VEHICLE::SET_AMBIENT_VEHICLE_RANGE_MULTIPLIER_THIS_FRAME` (`0xFA3FF61B2CBDA50C`) + `_CLEAR_AMBIENT_VEHICLE_RANGE_MULTIPLIER` (`0x3210EACB106ACAB4`) | `f32->` / `->` | random cap 0, then clear | `CAP TEST ON` / `OFF` logged; traffic still observed | failure-reproduced (alone it does not prevent traffic) | 2026-12-11 | `vise.log` + targeting log v0.14.8 |
| L-013 | `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION` (`0x577DA37A39233D5C`) / `ENABLE_AMBIENT_ROAD_POPULATION` (`0x1ADD715E436F420B`) | `b,b->` (`true,false`) / `->` | key 1 in v0.14.9 | **not run** — no `ROAD TEST` line in any surviving log | hypothesis (T-202) | — | targeting log v0.14.9 |
| L-014 | `ENTITY::SET_ENTITY_AS_MISSION_ENTITY` + `VEHICLE::DELETE_VEHICLE` | `h,b,b->` / `buf->` | eligible occupied ambient vehicles 3–45 m, then existence check | 40 `DELETE CONFIRMED` lines in one session (3 manual, 37 automatic across v0.14.7–v0.14.9); vehicles keep spawning | runtime-confirmed (removal only, not spawn prevention) | 2026-12-11 | `vise.log` 2026-12-11 |
| L-015 | Shape test (async LOS, then sync LOS `0x5CE1AA79C886F927`) | see `probes/vehicle-raycast.luau.disabled` | v0.1: result query after ~0.10 s; v0.2: result read in the same callback | v0.1: result handle 0 (invalid); v0.2: `RAY START OK`, then `vise.native.call failed: internal`, game crashed | failure-reproduced — **HOLD** until result marshaling is analysed statically | 2026-12-11 | targeting log *(log lost)* |
| L-016 | `MISC::SET_TIME_SCALE` | — | `0.0` | time scale locks | runtime-observed per `MODDING-NOTES.md`; original log not identified | ≤ 2026-12-12 | `docs/MODDING-NOTES.md` |

L-003 note: VISE documents no signature for this hash; `h,b->h` comes from third-party static
analysis. The ScriptHook VI cross-check lists **3** argument cells (return `entity`, `corroborated`)
while `h,b->h` passes 2. Unexplained; it worked with `false` in the tested context, but treat the
layout as a candidate until the difference is understood.

Rows L-003/L-004 were produced by v0.14.2 and v0.14.5; v0.14.9 uses the same code path but has not
been re-run. Reproduction steps: `mods/vehicle-access/README.md`, "Reproducing the unlock test".

## VISE and UI behaviour

| ID | Behaviour | Result | Level | Source |
|---|---|---|---|---|
| L-101 | `vise.input` key events | observed only, not swallowed: F8 also moved the game clock (08:43 → 10:49); `MenuBridge.bind_key` chords do not block either | runtime-confirmed | Vehicle Access README |
| L-102 | `GameUI.hint` | its W/S/E/D footer captured the keyboard and broke steering | runtime-confirmed — avoid while driving | README |
| L-103 | VISE overlay `draw_text` | renders nothing on this install (`enable_overlay=false` in the log) | runtime-confirmed | README, `vise.log` |
| L-104 | `vise.gameui.notice` toast | displays and expires, never takes input | runtime-confirmed | README |
| L-105 | Luau source encoding | a UTF-8 BOM makes the script fail at line 1 (`U+feff`) | runtime-confirmed | `docs/MODDING-NOTES.md` |
| L-106 | `VISE::_SHOW_HINT`, `_SET_INTERACTION_PROMPT_TEXT`, `_SET_TEXT_LABEL`, `_CLEAR_TEXT_LABEL`, `_ADD_TEXT_MESSAGE` | all five reported `ready` at boot | catalogued in runtime (boot log); behaviour not tested by us | `vise.log` 2026-12-11 |
| L-107 | `prompt_helpers` world prompt with custom text | described as working in earlier notes; no Vanta log of it | hypothesis until a test is recorded | `research/survival-systems.md` |

## How to add a row

Copy the native's name, hash and the exact signature string you passed, the arguments and the
scene, the log lines (paste them in the experiment log; summarise here), the level, the date and
the VISE version if it differs from the header. A row is never deleted: if a later test contradicts
it, add a new row and reference the old ID.
