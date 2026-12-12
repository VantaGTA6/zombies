# Vanta Vehicle Access

Phase 1 of the survival stack: make a vehicle findable, enterable and serviceable.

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
| **1** | experimental road-population disable/enable; pauses automatic sweep and frame overrides |
| **2** | read-only nearby vehicle classification |
| **3** | inspect VISE API |
| **4** | one-shot unlock of the vehicle being entered (within 4 m); retry on NULL |
| **6** | repair current vehicle (legacy proximity fallback is unreliable) |
| **7** | toggle frame density overrides and automatic NPC vehicle removal |
| **8** | manually remove one eligible occupied NPC vehicle |
| **9** | damage current vehicle (legacy proximity fallback is unreliable) |

All keys are the normal top-row digits, not the numpad. Use a disposable offline save.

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

**The car nearest to you on foot.** GET_CLOSEST_VEHICLE failed at 20 m and returned a distant
vehicle (54.36 m) at 80 m with flags 70. The newer PED::GET_PED_NEARBY_VEHICLES (h,buf->)
successfully enumerated 10 valid vehicles, nearest 2.87 m, without attempting entry. This is
used by the traffic sweep; proximity-only unlocking is not integrated yet.

## Reproducing the unlock test (v0.14.9)

The procedure task T-104 re-runs after a VISE upgrade. Results go to the ledger (L-003, L-004).

1. Offline story mode, disposable save. Record whether godmode (`super_powers`) and automatic
   traffic removal (key 7, persisted in `.data/vehicle-access.json`) are on.
2. Confirm `vise.log` shows `[vehicle-access] ready v0.14.9`.
3. Walk to a locked parked car and start entering it (the game shows its own break-the-window
   prompt). During the entry animation press **top-row 4** once.
4. Expected log sequence:
   - `UNLOCK BEGIN entering h,b->h false`
   - either `UNLOCK ENTER NULL; no write; manual retry allowed` → start entering again and press 4
     (a NULL result does not consume the attempt),
   - or `UNLOCK TARGET distance=<d>m` with `d <= 4.0`, then `UNLOCK SETTER RETURNED; door behavior not yet verified`.
5. Check visually that the door opens without breaking the window; note it as owner-observed.
6. Only one successful attempt per script load: a second press logs `UNLOCK test already used; no
   repeat`. Bump the file (or reload the game) to test again.
7. Copy `vise.log` right away; it is overwritten at the next launch.

Last confirmed: 2026-12-12 on v0.14.9, **VISE 0.4.0** (ledger L-019: `distance=1.60m`, door
opened, owner-observed). Earlier: 2026-12-11 on v0.14.5, VISE 0.3.2.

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

## Traffic modes (v0.14.9)

Key 7 enables per-frame density overrides and one eligible occupied NPC vehicle removal per
second, at 3-45 m. Filters exclude empty vehicles, the player/entry vehicle, trains and
unrecognized/non-ambient occupants. These filters are not a guarantee against all mission
or scripted edge cases. The user's tests confirmed actual removals, but vehicles still spawn.
The setting persists; defaults OFF for new installs. Key 8 performs one manual removal.

Key 1 is an **unvalidated experiment**: one call to road population disable with vehicle=true,
pedestrian=false, followed by the matching enable call on exit. While active, automatic removal
and frame density overrides are paused. Press 1 again before reloading; restart the game if
restoration fails. Do not run alongside the Zombies density controller.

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
- Proximity-only unlock, repeat unlock, and wider traffic-filter regression tests remain pending.
- Why key 9 reads back 0.50 / 0.88 after writing 0.9 / 0.85 on VISE 0.4.0 (L-020).
- Why NPCs were seen lying in the street after removals (L-024).
