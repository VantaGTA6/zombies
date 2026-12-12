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
| L-013 | `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION` (`0x577DA37A39233D5C`) / `ENABLE_AMBIENT_ROAD_POPULATION` (`0x1ADD715E436F420B`) | `b,b->` (`true,false`) / `->` | key 1 in v0.14.9 (never run); controlled run in v0.15 | v0.15 run: baseline 19 occupied arrivals / 90 s, last 60 s of the disabled window 14 (effect needed ≤ 3.2), restored 18 / 90 s; `ROAD VERDICT DOES NOT SUPPORT`; traffic kept appearing. Details L-031 | failure-reproduced — retired; source-level traffic blocking is future research | 2026-12-12 | `vise.log` 2026-12-12, L-031 |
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

## Re-confirmation on VISE 0.4.0 (T-104, 2026-12-12)

Environment: build `1.0.2.1`, larp `1.3.1`, **VISE `0.4.0`** (installed by T-103),
`vehicle-access.luau` v0.14.9 deployed from commit `5f29d88`, offline story mode. Keys pressed by
the owner, who reported the visual results. Source for every row: `vise.log` of that session
(final copy after the game closed: 186 lines, sha256
`827AF1C239C1C9A99DD7780F47727149E1482180BE462B405EC870FB135440A3`; kept outside git), line
numbers below refer to it.

Test state: automatic removal was **on** at boot (persisted) and ran 35 scans with `eligible=0`
and `removed=0` before key 7 switched it off (log 64-108). Super Powers: F2 off (109), on (113),
off (114); its `god_protection` was `true` and the script does not clear invincibility when
switched off, so **godmode may have been active throughout**. vise-menu noclip was toggled twice
before the second key-2 preview (115-118).

| ID | Re-confirms | Check | Log excerpt | Result | Level |
|---|---|---|---|---|---|
| L-017 | — | boot | `live native handler verification: verified=6828, skipped=1`; skipped `TASK::TASK_FOLLOW_AND_CONVERSE_WITH_PED (0x18C6D4AAB7600333) [stub hash mismatch]`; `total_registered=6841`; `plugin directory load complete: loaded=4, failed=0, plain=0`; all ten `VISE::` extensions `ready` (incl. `_CREATE_PED`, `_CREATE_VEHICLE`) | none of our natives skipped (0.3.2: 6814 / 15 / 6819) | runtime-confirmed (registration only; the new `VISE::` natives are not exercised) |
| L-018 | L-006 | key 2, twice | `SWEEP PREVIEW BEGIN` → `SCAN total=5 … eligible=0` → `NO ELIGIBLE VEHICLE IN RANGE`; then `SCAN total=8 eligible=1 empty=7` → `NEAREST NPC VEHICLE 6.30m` | `GET_PED_NEARBY_VEHICLES h,buf->` still enumerates through the 0.4.0 aligned `buf` copy; no `ARRAY` error in the whole session | runtime-confirmed |
| L-019 | L-003, L-004 | F (enter) + key 4 | `UNLOCK BEGIN entering h,b->h false`, `UNLOCK TARGET distance=1.60m`, `UNLOCK SETTER RETURNED; …` | owner: the locked car opened; first run of the v0.14.9 build itself | runtime-confirmed (one scenario; visual owner-reported) |
| L-020 | L-007, L-010 | key 9, inside the car | `Damaged your car \| engine 0.50 \| body 0.88 \| parts 0 \| a tyre is burst` | wrote engine `0.9`, body `0.85`, tyre 0 burst; read **0.50 / 0.88** 0.25 s later. Damage and burst tyre confirmed by the owner, but the read-back does not equal what was written, and engine 0.50 is below the 0.6 that L-007 calls fatal; no fire was reported. No 0.3.2 read-back of this key survives, so this cannot be classed as a regression. Cause unknown | runtime-confirmed (damage applied); **read-back deviation open** |
| L-021 | L-009, L-007 | key 6, same car | `Repaired your car \| engine 1.00 \| body 1.00 \| parts 0 \| tyres ok` | per-part setters + `SET_VEHICLE_TYRE_FIXED` + `SET_VEHICLE_FIXED` restore the car | runtime-confirmed |
| L-022 | L-014 | key 8, twice | `MANUAL DELETE BEGIN` → `NEAREST NPC VEHICLE 5.58m` → `DELETE CONFIRMED total=1`; `5.19m` → `total=2` | removal works on 0.4.0. Owner: the car removed was not always the one in front. As coded: the target is the **nearest** eligible occupied NPC vehicle (3–45 m) by distance, not the one the player faces | runtime-confirmed (removal); targeting = by distance, by design |
| L-023 | L-014, L-011 | key 7 on/off, twice | first on (130-136): 4 scans, no target in 3–45 m, off; second on (149-181): `AUTO DELETE BEGIN` ×7, `DELETE CONFIRMED total=3…9` at 5.75–43.15 m; `TRAFFIC setters returned: …` each time; off: `Traffic density normal again.` | automatic removal works; spawning not measured in this session (L-011 still stands) | runtime-confirmed (removal only) |
| L-024 | — | after removals (keys 7/8) | none (visual) | owner: NPCs seen lying in the street after some vehicle removals. Not investigated; no cause assumed | observed (owner report), unexplained |

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-108 | Script tick rate on 0.4.0 | first ~60 s: `script ticks: 393 in the last 10 s (39.3 Hz / target 60 Hz)`, `43.2 Hz`, then `WARN … below configured tick_hz`: 5.2, 11.8, 15.8, 17.6 Hz, with up to 4072 `game script contexts passed over (no resource container)` per 10 s; no tick report after that in the log. Our timers use `dt`; UI kit drawing needs ≥ 60 Hz (flicker). Cause unknown | runtime-observed |
| L-109 | `vanta_console` on 0.4.0 (shared `menu_bridge`) | `[console] first sync ok, json 1006 bytes`; the menu file written at the end of the session holds the last 12 console lines (up to the final `Traffic density normal again.`), so syncing continued. The page itself was not opened on screen | runtime-confirmed (sync); on-screen page not viewed |
| L-110 | vise-menu on 0.4.0 | `vise-menu loaded (live D3D11 overlay active; press F4 or Insert)`; owner opened it with both, prefers Insert | runtime-confirmed |
| L-111 | VISE pause-row diagnostic | `[WARN] our rows went into 0 sources of the pause list since the last attach` (6×); VISE's own game-UI pause rows, not a Vanta feature | runtime-observed, not ours |

## Designed in Vehicle Access v0.15, not run yet (T-201, T-202)

Static evidence for the profile entries: the installed VISE 0.4.0 profile `natives.1.0.2.1.json`
(same bytes as the verified bundle). The run procedures are in `mods/vehicle-access/README.md`.

| ID | Native / behaviour | Signature | Planned context | Evidence so far | Level |
|---|---|---|---|---|---|
| L-025 | `VEHICLE::GET_VEHICLE_DOOR_LOCK_STATUS` (`0xB0DB962C379802EB`, RVA `0x04A86480`) | `h->i32` | key 4: read before and 0.25 s after `SET_VEHICLE_DOORS_LOCKED(h, 1)`; raw value logged | in the profile; VISE v0.4.0 upstream docs list it as disasm-verified `h->i32` (`natives-verified-1.0.2.1.md`, re-deep vehicle-physics-controls). Value meanings unknown | static |
| L-026 | On-foot unlock: nearest vehicle from `GET_PED_NEARBY_VEHICLES` (L-006) within 6 m, then `SET_VEHICLE_DOORS_LOCKED(h, 1)` (L-004) | — | key 4 next to a locked parked car without entering; repeat in the same load | each half is runtime-confirmed separately; together never run | hypothesis |
| L-027 | Road-population controlled run: `DISABLE_AMBIENT_ROAD_POPULATION(true, false)` / `ENABLE_AMBIENT_ROAD_POPULATION()` (L-013) | `b,b->` / `->` | key 1: baseline 90 s, disabled 150 s, restored 90 s at one spot; occupied arrivals in the nearby list as spawn proxy; decision rule in the probes log, fixed before the run | signatures static only (VISE re-shards `corroborated`; argument names from VISE re-deep docs); the vise-menu ships a "Disable Road Population" toggle calling it with `(true, true)` | hypothesis |

## Vehicle Access v0.15 in game (T-201, T-202, 2026-12-12)

Environment: build `1.0.2.1`, larp `1.3.1`, VISE `0.4.0`, `vehicle-access.luau` v0.15.0 deployed
from `436fd6e`, offline story mode; keys pressed by the owner. Source: `vise.log` of that session
(161 lines at copy time, sha256 `915BE0E3B1191A730F6F29FA9118B0B13FD652B1E94984E1FAE79B53195C5378`;
kept outside git). Boot identical to L-017 (`verified=6828, skipped=1`, `loaded=4, failed=0`),
`ready v0.15.0 | automatic removal OFF at load`.

Test state: vise-menu noclip toggled before the first road run; that run aborted itself at 37 s
(`player moved 13.0 m`) before any disable call, so nothing was changed. The unlock and condition
checks were then made, then `super_powers: Powers ON` (log 116) **just before the valid road run**:
powers and possibly godmode were on during it. Automatic removal and overrides were off (forced).

| ID | Re-confirms / resolves | Check | Log excerpt | Result | Level |
|---|---|---|---|---|---|
| L-028 | L-025 | `GET_VEHICLE_DOOR_LOCK_STATUS h->i32` before / 0.25 s after `SET_VEHICLE_DOORS_LOCKED(h,1)` on two locked parked cars | `UNLOCK TARGET … lock_status=7` → `UNLOCK READBACK … lock_status 7 -> 1` (twice) | the getter works; locked parked cars read `7`, after the setter `1`. Only these two values seen; meaning of others unknown | runtime-confirmed (read-back of value 1) |
| L-029 | L-026 | key 4 on foot, no entry, two different cars | `source=nearest distance=1.76m`, `count=1`; `distance=1.98m`, `count=2` | owner: both doors opened and the car could be entered normally; repeat unlock works | runtime-confirmed (2 cars, parked) |
| L-030 | L-020, L-021 | keys 9 then 6 on foot | `Damaged the nearest car (1.6 m) \| engine 0.50 \| body 0.88 \| … a tyre is burst`; `Repaired the nearest car (1.6 m) \| engine 1.00 \| body 1.00 \| … tyres ok` | on-foot targeting works; same 0.50/0.88 read-back as L-020 (T-205) | runtime-confirmed (targeting) |
| L-031 | L-013, L-027 | key 1 road run, player still (`moved_max=0.0m` in all three windows), `failed=0` | baseline 90 s: `new=44 occupied=19`; disabled 150 s: `new=107 occupied=27 last60s_occupied=14`; restored 90 s: `new=65 occupied=18`; `DISABLE returned`, `ENABLE returned`; `ROAD VERDICT DOES NOT SUPPORT baseline=19 disabled_last60s=14 (expected 12.7, effect if <= 3.2)` | `DISABLE_AMBIENT_ROAD_POPULATION(true,false)` called from the VISE script thread did not reduce occupied arrivals; the owner saw traffic keep appearing. Occupied arrivals per 15 s while disabled: 8,2,1,0,2,0,0,1,5,8 (a dip mid-window, then back up); the pre-registered rule decides. Hypothesis **retired**; no variants without new technical evidence | failure-reproduced |

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-112 | Vanta Console page (vise-menu, Insert) | opens and shows the lines; owner: hard to read, long lines truncated (resolves the on-screen part of L-109). Improvement noted, not implemented | runtime-confirmed (owner) |
| L-113 | Script tick rate, second 0.4.0 session | `WARN script ticks below configured tick_hz`: 27.4, 26.0, 24.6 Hz in the first 30 s, none after | runtime-observed |

## Vanta Inventory first launch (T-401, 2026-12-12)

Install: VISE 0.4.0, files from main `7630fa1` (deploy record in `management/handoffs/T-401.md`).
Evidence outside git: `vise.log` (71 lines, sha256 `A3D04563…9020`) and the runner's `play.log`
(386 lines, sha256 `82032E0F…E3F6`).

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-114 | First launch with `vanta-inventory.luau` v0.1.0 active | boot normal (`verified=6828`, `loaded=4, failed=0`); `[vanta-inventory] ready v0.1.0 (player: 0 items in 0 slots, 0 containers, ui on, prompts on)`; then, first `ui_kit` use on this install: atlas `ui_kit_atlas.png` loaded 2048x1024, `ui_kit: drawing with game (game sprites)`, `[console] first sync ok`. About 47 s after start the runner logged `unhandled exception 0x80000003` (breakpoint) in the game image at `+0x193e00f`, `rax/rcx/rsi = 0x80070057` (`E_INVALIDARG`), stack game image `+0x34c001` ← `vise_core.dll+0x58185` ← … ← `vise-luau.asi` (Luau call) ← `vise_core` script-tick hook. The game closed. Reading: a Luau call through VISE into a game function returned `E_INVALIDARG` and the game asserted. Which call is **unknown**; `ui_kit` drawing is the main suspect (only new caller, `UI.tick` every tick) but not proven. No container prompt existed (0 containers) | failure-reproduced (one crash); cause unknown |

### Isolation (T-402), one variable per step, same game process for steps 2-4

Step 1 is a cold launch; steps 2-4 were hot-loaded (`enable_luau_watch`) into that running game
(larp PID 13924, started 14:48) while the owner stood idle on foot. Evidence outside git:
`T-402-steps1-4-vise-20261212-150652.log` (sha256 `F46FC19C…BCA86`).

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-115 | Step 1: cold launch, `vanta-inventory.luau` in `scripts\.disabled\`, every other file as in L-114 | game up from 14:48 through 15:06 (18 min), no error lines, only `tick_hz` warnings | runtime-confirmed (one launch) |
| L-116 | Step 2: VISE example `ui_kit_hello.luau` (bundle 0.4.0, 827 B, sha256 `FF580637…4C3B`; binds F5 + LB/D-pad right, never pressed) hot-loaded at 14:58:08, page never opened | same `ui_kit` start lines as L-114 (`picture_load` of the 2048x1024 atlas, `drawing with game`), then lines L-114 never reached: `game ui atlas: built 2048x1024 from the game's files … in 1005 ms`, `ui_kit: text and buttons now in the game's own font and icons`; 13 × `last 600 ticks: 0 game frames without a tick`; no crash in 2 min 55 s; removed at 15:01:03 | runtime-confirmed (hot load only) |
| L-117 | Step 3: inventory v0.2.0 (main `c45da33`, one line changed `ui = true` → `ui = false`, 31114 B, sha256 `5D95F253…2F73`) hot-loaded at 15:01:28 | `ready v0.2.0 (… ui off, prompts on)`; no other line, no crash in 2 min 32 s | runtime-confirmed (hot load only) |
| L-118 | Step 4: inventory v0.2.0 exactly as committed in `c45da33` (`ui = true`, 31113 B, sha256 `F8DB309B…014C`) hot-loaded over step 3 at 15:04:12 | `unloaded (reload)`, `ready v0.2.0 (… ui on, prompts on)`, `ui_kit` start lines including the game-font atlas build, 12 × `0 game frames without a tick`; no crash in 2 min 24 s; left installed | runtime-confirmed (hot load only) |

Reading (hypothesis): neither `ui_kit` alone nor the inventory with `ui_kit` crashes when loaded
into a game that is already running. The one difference left from L-114 is **when** it loads: at
game start (scripts load before the player is ready) instead of minutes later. In L-114 the log
stops before VISE's game-font atlas build (`game ui atlas: built …`) that both hot loads logged
about 1 s after `drawing with game`; the faulting call went into game code directly (RVA
`0x0034C001`, below every native handler), as the game-UI bridge does. So the suspect is the
`ui_kit` / VISE game-UI start-up path (game atlas or game font) run early in the session, not the
inventory's own logic. Not proven: a cold launch with `ui_kit` active is the reproducing test.

### T-401 owner script and cold launch (2026-12-12)

Install: inventory v0.2.0 from main `c45da33` (ui on), same as L-118. Super Powers was on at the
start of the run (`god_protection` stored true) and switched off with F2 before step 7. Evidence
outside git: run `T-401-run-vise-20261212-160427.log` (329 lines, sha256 `2991E92B…62F3B`) and
`T-401-run-play-20261212-160427.log` (sha256 `4170A2D1…AA81`); cold launch
`T-401-cold-vise-20261212-161924.log` (127 lines, sha256 `4B9DD37D…DBCF`).

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-119 | T-401 steps 2-7 in the running game (hot-loaded install of L-118): place a test container from the page, loot it through its prompt, search it again, use an item from the page | `container p1 placed at -2035.63 -5665.44 3.16 (loot roadside)`; `container p1 rolled roadside: 4 Canned Food`; `container p1 looted: took 4 Canned Food` (prompt from `prompt_helpers`, pressed); `container p1 searched: empty` twice; `used 1 canned_food (3 left)`; page open/close through F10 (`ui_kit: pause look on/off: ok`). No error lines. Walking out of the prompt range and back is not logged by the script. The game was closed by the owner at 16:04 with no exception (`play.log`: `title: ending (suspended)`) | runtime-confirmed (one run) |
| L-120 | Cold launch with that install unchanged (the L-114 condition): `ui_kit` starts with the game | launched 16:11:51; `verified=6828`, `loaded=4, failed=0`; `ready v0.2.0 (player: 3 items in 1 slots, 1 containers, ui on, prompts on)`; `ui_kit: drawing with game`, then `game ui atlas: built 2048x1024 from the game's files … in 1103 ms` and `text and buttons now in the game's own font` — the step L-114 never reached; still running without error after 7.5 min. **L-114 did not reproduce** (one launch); its cause stays unknown, and the load-timing reading after L-118 is weakened | runtime-confirmed (one launch) |
| L-121 | Inventory persistence across a restart (`vise_store`, `.data/vanta-inventory.json`) | before the restart the file held `vc:player = vc1|1=canned_food*3`, `vc:crate:p1 = vc1|` (empty) and container `p1` with its position; after it the ready line read 3 items / 1 container, the page showed Canned Food x3, weight 1.2 / 25, slots 1 / 12 (owner's screenshot, via the Manager), and `container p1 searched: empty` | runtime-confirmed |

### Hypotheses (not run; the Manager opens a task first)

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-122 | `VEHICLE::SET_ALL_VEHICLE_GENERATORS_ACTIVE_IN_AREA` `0x62AF3F33444ECB04` (RVA `0x04A8DE20`, in the installed 0.4.0 profile) as a new cause for source-level traffic blocking (D-007, L-013). Seen in a third-party script with `v3,v3,b,b->`; VISE 0.4.0's own `vise.d.luau` gives `v3,v3,b->` `[MEDIUM] unused_trailing_params`, and its ragetools diff report lists the prototype `(Vector3, Vector3, BOOL, BOOL)` with the `v3,v3,b->` form. Which form is right, the meaning of the bools and whether it affects generators that are already streamed are unknown. Related in the profile: `SET_ALL_VEHICLE_GENERATORS_ACTIVE` `0x775FD3DBC2A69191`, `_SET_ALL_VEHICLE_GENERATORS_ACTIVE_IN_VOLUME` `0x72BB4D8B509D51E6`, `_…_WITHIN_VOLUME` `0x0F2D2B4ABDB00346` | not run | hypothesis (static: signature unresolved) |
| L-123 | `ENTITY::_GET_ENTITIES_NEAR_POINT` `0xF9ACE1E1A64A83B4` (RVA `0x03C096B0`, in the installed profile) to list entities around a point. No signature in `vise.d.luau`; a VISE re-shard gives `v3,f32,i32,i32->i32` marked `rage.tools listing-guess`; VISE's cookbook mentions it for finding a spawned vehicle | not run | hypothesis (no usable signature) |

### Combined session: fuel, health probe, hunger/thirst, dealer (2026-12-12)

Same game process as L-120 (cold launch 16:11:51). Hot-loaded from main `8972a4d`, one script per
part: `vanta-inventory` v0.2.3 (33461 B, `CCF0A7A1…C607`) and `vanta-fuel` v0.1.0 (36866 B,
`1FED287A…C101`) at 16:21:13; `probes/health-probe.luau` from `1608e67` (4930 B, `6DC07E74…1D92`)
at 16:36:30, removed after its verdict; `vanta-survival` v0.1.0 with the test rates
`hunger_per_minute = 100 / 2`, `thirst_per_minute = 100 / 1` (15194 B, `5D33FE0E…DF5D`) at 16:36:55,
replaced by the committed file (15196 B, `6476D741…A3A4`) at 16:40:25; `vanta-dealer` v0.1.0
(27070 B, `B38C5531…145A`) at 16:39:22. Backup `20261212-162101`. Super Powers off, `god_protection`
stored true (godmode may have been active). Evidence outside git:
`T-50x-combined-vise-20261212-164025.log` (296 lines, sha256 `0BBB077D…65A3`). No error lines; no crash.

| ID | Behaviour | Result | Level |
|---|---|---|---|
| L-124 | `vanta-fuel` empty-tank stop: `SET_VEHICLE_ENGINE_ON(veh, false, true, true)` (`stop_method = "engine_off"`) | car v2 drained with Shift+3, driven until `FUEL LEVEL v2 2 -> 3 (0.0 L)`, `STOP v2 needed (empty) running=true`, `STOP v2 engine-off call #1`; owner: the engine went off and the car could not be driven while holding the throttle; one call logged at first, `RELEASE v2 (refuelled) after 7 engine-off calls` at the end (the engine was cut again 6 more times while the car stood empty). Idling burns little (`idle_lps` 0.002: about 8 min per litre), so "within a minute of idling" in T-501's script is wrong: drive instead | runtime-confirmed |
| L-125 | `vanta-fuel` refuel and restart: release with `SET_VEHICLE_ENGINE_ON(veh, false, true, false)` | `REFUEL v2 station t1 +50.0 L: 0.0 -> 50.0`, `RELEASE v2 (refuelled)`; owner: the car started and drove (`EXIT v2 fuel=49.5/50`). A fuel point more than 10 m from the car refuses (`Park your car within 10 m`); the car cannot be pushed there when empty | runtime-confirmed |
| L-126 | `prompt_helpers` prompts from Vanta scripts (L-107): fuel point and dealer | prompts show and hide by distance (`prompt station:t1 shown: FILL UP v2 (0%)`) and press through (`prompt station:t1 pressed`, dealer trade). The prompt shows the glyph **F**, but **E** completed it, after about 3 presses (owner); F is also the game's enter-vehicle button, so pressing it near the car entered the car instead. Which key/hold the prompt needs is still unclear | runtime-confirmed (shown/pressed); key unclear |
| L-127 | Ped health natives (T-502 option a), VISE forms: `GET_ENTITY_HEALTH` `h->i32`, `GET_ENTITY_MAX_HEALTH` `h->i32`, `SET_ENTITY_HEALTH` `h,i32,u64,u64,b,b->` (zero instigator, false, false) | `READ health=167 max=170`; `same: wrote 167 read 167`; `minus: wrote 157 read 157`; `restore: wrote 167 read 167`; each read on the next step (2 s later). No crash. Scale for this ped: max 170. Godmode may have been on (it did not block the set) | runtime-confirmed (player ped, on foot) |
| L-128 | `vanta-survival` decay, levels and item use through `vanta_inventory:item_consumed` | at test rates: thirst `fine -> thirsty (50%)`, `-> parched (75%)`, `-> dehydrated (95%)`; hunger `-> peckish (50%)`, `-> hungry (75%)`, `-> starving (95%)`; Canned Food from the page: `used canned_food: hunger 48%`; Water Bottle bought from the dealer and used: `used water_bottle: thirst 60%`. The `notice:` lines did **not** show on screen (owner): notices are log-only. A reload logged `save failed (unload): storage_rejected …` and came back with the last periodic save (`hunger 100% starving, thirst 75% parched`) | runtime-confirmed; on-screen notices missing |
| L-129 | `vanta-dealer` trade through `vanta-inventory` events (T-602), peds off | `dealer d1 placed`; Shift+5 `give cash x20 from another mod: ok`; buy: `take cash x5 … ok`, `give water_bottle x1 … ok`, `sold 1 water_bottle for 5 cash (stock 5)`; page then showed Cash x15, Water Bottle x1 | runtime-confirmed (one buy) |

## How to add a row

Copy the native's name, hash and the exact signature string you passed, the arguments and the
scene, the log lines (paste them in the experiment log; summarise here), the level, the date and
the VISE version if it differs from the header. A row is never deleted: if a later test contradicts
it, add a new row and reference the old ID.
