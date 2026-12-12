# Vehicle targeting — build 1.0.2.1

## Runtime observation (Vehicle Access v0.14.1)

2026-12-11: player on foot next to a parked car with the original game prompt `QUEBRAR JANELA` visible. Player coordinates (-2383.47, -5847.80, 3.89); density override disabled. Four manually triggered read-only queries of `VEHICLE::GET_CLOSEST_VEHICLE` (`v3,f32,u64,i32->h`, model hash 0):

| Radius | Flags | Result |
|---|---|---|
| 20 m | 70 | null |
| 20 m | 0 | null |
| 80 m | 70 | existing vehicle, 54.36 m away |
| 80 m | 0 | null |

Evidence: user screenshot and VISE console notices. The nearby car was not returned; the native is not suitable for this interaction with these arguments. This does not establish that all local targeting is impossible or that the native is universally broken.

## Next experiment (v0.14.2)

`PED::GET_VEHICLE_PED_IS_ENTERING`, hash `0x27C85A0306D96E51`, RVA `0x04BF4FC0`. Local VISE name/hash/RVA match https://gta6.gg/natives/0x27C85A0306D96E51/ which reports Ped + BOOL -> Vehicle based on static game-code analysis. Candidate compact signature `h,b->h`; BOOL semantics unknown. Runtime result pending. One manual NUMPAD4 attempt per script load, false argument, read-only; no automatic retry. Use offline throwaway save. Do not promote to verified until runtime behavior is observed.

### Runtime result — v0.14.2

User test confirmed `[vehicle-access] ENTER HIT distance=1.50m` after `ENTER BEGIN h,b->h false`; the same log was independently read from the local VISE log and Larp PID 6512 was responding. This confirms an existing entity was returned in the tested entry context. Entity type and ability to unlock are tested separately; idle proximity, BOOL true, and other vehicle models remain unverified.

### v0.14.3 — door unlock experiment

NUMPAD4: one manually triggered call with the same signature and false; require existing entity of vehicle type and distance <= 4m before calling `SET_VEHICLE_DOORS_LOCKED(h, 1)`. No hotwire, health or other setter. A successful setter return does not prove door behavior. Verify visually whether the locked car becomes enterable without breaking the window. NUMPAD8 no longer triggers Vehicle Access, avoiding conflict with Super Powers.

> Later versions moved the trigger from NUMPAD4 to **top-row 4** (NUMPAD keys belong to Super Powers). The current procedure is in `mods/vehicle-access/README.md`, section "Reproducing the unlock test".

### v0.14.5 — positive unlock result (2026-12-11)

User reports that unlocking worked. Local VISE log independently confirms first attempt returned NULL (no write), followed by a second manual attempt during entry with vehicle type/existence checks passing, distance 1.55 m, and `UNLOCK SETTER RETURNED`. Larp PID 6512 remained responding. The visual outcome is user-reported, not independently captured. This validates contextual detection + door-unlock in one tested scenario; idle proximity and broader vehicle coverage remain unverified. Top-row 4 works. No hotwire or health changes were made by this test.

### Raycast v0.1 / v0.2

v0.1 user log: async LOS probe returned id 49668 (flags 2, options 7); first result query after ~0.10s returned 0. This is an invalid result handle, not evidence of a ray miss. Hypothesis: handle lifetime or script context differs across callbacks. v0.2 tests synchronous LOS (`0x5CE1AA79C886F927`) and one result read in same callback, keeping flags and output buffers unchanged. References: https://gta6.gg/natives/0x5CE1AA79C886F927/ ; https://gta6.gg/natives/0xAEF704E212175383/ ; https://hexm.net/gta6-nativedb/shapetest/ ; https://github.com/letilav0/VISE/blob/main/docs/luau-cookbook.md . No setters; runtime outcome pending.

### Raycast v0.2 — crash (2026-12-11)

User observed `RAY START OK id=70438`, followed by `RAY RESULT ERROR vise.native.call failed: internal` and reported the game crashed. The synchronous start returned a value but neither its validity nor the output ABI is established. The exact faulting instruction is unknown; do not infer the root cause. Removed `vehicle-raycast.luau` from the active scripts root to `scripts/.disabled/vehicle-raycast.luau`; source retained in probes. Vehicle Access v0.14.5 unchanged. No further runtime raycast trials until the result marshaling and native context have been inspected statically.

### Kali Zombies audit and independent follow-up

Source: the team's zombie mod by Kali (private team repository; not reproduced here). That source attributes the managed entity array layout to VISE/Kerosene. `PED::GET_PED_NEARBY_VEHICLES` hash `0x05DEF27D30079634`, RVA `0x04BCB6A0`, candidate `h,buf->`; output pointer to array, count at +0x10, 16-byte handles beginning +0x28. Independent read-only probe `vehicle-nearby.luau` on top-row 2, one manual attempt. Runtime validation pending. No zombie code installed and no deletion performed.

Vehicle Access v0.14.6: top-row 7 toggles traffic generation policy (general/random/roads=0, parked=1), no pedestrian override. Road hash `0x48E24B3273B0167D` corroborated by local signature catalog. No active vehicle sweep yet: existing occupied cars may persist. Kali's code intentionally preserves trains, mission entities and nearby visible traffic, and is not proof of universal zero traffic. Do not enable both density controllers together. That source carried no licence file when it was consulted; implementation independently written from observed ABI and behavior, credited above; no publication.

### Nearby array positive result and traffic override limitation

User test: `NEARBY COUNT 16`, `DONE valid=10 nearest=2.87m`, with four valid vehicles within 10m. This confirms `PED::GET_PED_NEARBY_VEHICLES` and the managed array decoding in the tested context. Traffic override returned all four setters successfully, but user screenshots and observation show vehicles still circulating. New probe `vehicle-traffic-sweep.luau`: top-row 2 classifies only; 8 requests deletion of one eligible ambient occupied vehicle 3–45m away, with exclusions for player/entry vehicle, trains, empty cars, and unknown/non-ambient occupants. No direct ped deletion, no automatic removal, and deferred existence verification. New classification and deletion behavior not yet validated. Existing vehicle access unlock behavior retained.

### Persistent spawn cap experiment (v0.14.8)

v0.14.7 automatic deletion works (30 confirmed removals in local logs), but ambient vehicles continue appearing. VISE `docs/re-deep/ped-spawning-population-1.0.2.1.md` section 3.3 identifies `VEHICLE::SET_AMBIENT_VEHICLE_RANGE_MULTIPLIER_THIS_FRAME` (`0xFA3FF61B2CBDA50C`, f32) as a misnamed persistent random density cap setter, distinct from the parked cap. Paired `_CLEAR_AMBIENT_VEHICLE_RANGE_MULTIPLIER` (`0x3210EACB106ACAB4`, no args) restores 1.0. Top-row 1 toggles this experimental cap at zero, pauses automatic deletion and per-frame density overrides, and leaves parked cap untouched. Top-row 7 also exits cap test before toggling normal suppression. Reset before hot-reload or restart game if needed. Test in offline disposable save; runtime outcome unverified. VISE also documents `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION` (two bools; script-thread-specific), with matching enable native; semantics of arguments not yet established. Avoid guessing. General per-frame multiplier affects both parked and random density, so parked=1 after general=0 is not proof parked spawn is preserved.

### Road population disable experiment (v0.14.9)

v0.14.8 persistent random density cap alone did not prevent user-observed traffic. User confirmed CAP TEST OFF and reset before upgrade. VISE source commit b76f6f2a453f370260f043af51156bcf8b14eb5f, docs/re-deep/zones-pathfind-scripts-1.0.2.1.md lines 155-157, identifies the two boolean arguments of POPULATION::DISABLE_AMBIENT_ROAD_POPULATION as bDisableVehicles and bDisablePeds. Top-row 1 now toggles a single call with true,false, paired with ENABLE_AMBIENT_ROAD_POPULATION on exit. Both frame overrides and automatic deletion are paused during this experiment. The call is scoped to an active scrThread; persistent global suppression and restoration across thread changes remain unverified. No population clear or other new calls in this experiment. Test in disposable save; if restoration fails, restart game.

Publication audit: failed raycast source retained as vehicle-raycast.luau.disabled, not a runnable probe. Road disable remains experimental; do not interpret successful setter return as a spawn-block guarantee.

### v0.15 — road-population controlled run, protocol fixed before the run (T-202, 2026-12-12)

The v0.14.9 key-1 toggle never ran (L-013). v0.15 replaces it with a single self-measuring run so
the outcome is decided by numbers in `vise.log`, not by an impression of the street. Ledger L-027.

- **Hypothesis:** `POPULATION::DISABLE_AMBIENT_ROAD_POPULATION(true, false)` stops ambient road
  vehicles from being created while it is in effect, and `ENABLE_AMBIENT_ROAD_POPULATION()`
  undoes it. Static basis: VISE v0.4.0 re-deep docs (`bDisableVehicles`, `bDisablePeds`;
  "for active scrThread"). VISE's own menu calls it with `(true, true)`; v0.15 keeps peds out of
  the variable.
- **Single variable:** the disable call. Key 7's frame overrides and automatic removal are off for
  the whole run (forced off at start, key 7 ignored); keys 2/8 ignored; no clear or fill native.
  Godmode is not touched and must be recorded.
- **Windows:** baseline 90 s → disable → 150 s → enable → 90 s, player on foot within 10 m of the
  start point (otherwise the run aborts, and restores if needed).
- **Measure:** the nearby-vehicle list (L-006) once a second; an *arrival* is a handle not seen
  before in the run (the list at start is pre-seeded); arrivals with a driver are counted as
  *occupied*. Bucket lines every 15 s, a phase line per window, raw population-type histogram of
  arrivals (values logged, meaning not assumed).
- **Decision rule:** inconclusive if baseline occupied arrivals < 4. *Effect* if occupied arrivals
  in the last 60 s of the disabled window ≤ ¼ × (baseline occupied × 60/90). *Restored* if the
  restored window has ≥ ½ × baseline occupied arrivals. Verdicts: SUPPORTS, SUPPORTS BUT NOT
  RESTORED, DOES NOT SUPPORT, INCONCLUSIVE.
- **Outcomes:** SUPPORTS → `runtime-confirmed` (this spot, this duration) and the basis for a
  source-level traffic switch in Vehicle Access. DOES NOT SUPPORT → `failure-reproduced`, the
  hypothesis is retired, no variants without a new documented cause. INCONCLUSIVE → one rerun at
  a busier road in a new launch.
- **Known limits:** cars that spawned before the disable and drive into range still count as
  arrivals (hence the late window); the list was never seen above 16 entries; handle reuse by a
  new entity is unknown; the clock is script time capped at 1 s per tick.
- **Offline check, not evidence:** the script ran under `luau` 0.750 against a mock `vise` with
  simulated traffic: effect → SUPPORTS, no effect → DOES NOT SUPPORT, move/abort/reload/
  restore_all all restore and gate a rerun as intended.

### Result — DOES NOT SUPPORT, hypothesis retired (2026-12-12)

**T-202 retired.** Known limitation: no tested native stops NPC road traffic from a VISE script.
Blocking traffic at the source is future research, not an open task (owner, 2026-12-12).

One valid run (a first one aborted itself at 37 s after the player moved 13 m, before any
disable). Player still in all windows, no read failures, both calls returned:

| Window | Samples | New | Occupied | Occupied, last 60 s |
|---|---|---|---|---|
| baseline 90 s | 88 | 44 | 19 | 7 |
| disabled 150 s | 147 | 107 | 27 | **14** |
| restored 90 s | 88 | 65 | 18 | 10 |

`ROAD VERDICT DOES NOT SUPPORT baseline=19 disabled_last60s=14 (expected 12.7, effect if <= 3.2)`.
The owner saw traffic keep appearing. Super Powers was switched on just before the run (possible
godmode); not a plausible cause of more traffic, but recorded. Ledger L-031:
`failure-reproduced`. With L-011 (frame multipliers) and L-012 (random density cap), every
source-level lever tested so far has failed to stop road traffic from this script context. Per
the protocol: no variants (`true,true`, other thread, longer window, `_CLEAR_AMBIENT_ROAD_POPULATION`)
without a new documented technical cause, for example evidence of which script thread the flag
binds to.
