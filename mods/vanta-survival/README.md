# Vanta Survival — v0.1.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0

## What it does

Hunger and thirst for the player (T-502).

1. Both stats go from 0 % (fed, hydrated) to 100 % with play time: hunger in 60 minutes, thirst in
   40 minutes. Time is the script tick's `dt`. A gap longer than one second between ticks
   (loading, alt-tab) counts as one second.
2. Each stat has three levels. Hunger has peckish at 50 %, hungry at 75 % and starving at 95 %.
   Thirst has thirsty, parched and dehydrated at the same values. Getting worse writes a
   notice. Every level change writes a log line and sends `vanta_survival:state`.
3. Using an item through the inventory owner (`vanta-inventory`'s page or its `vanta_inventory:use`
   event) lowers the stats:

   | Item | Effect |
   |---|---|
   | `water_bottle` | thirst −40 |
   | `canned_food` | hunger −35, thirst +5 |
   | `bandage` | health +25 % of max, only with `CONFIG.bandage_heals` (off; see Health) |

   This script only listens for `vanta_inventory:item_consumed` from the player's inventory. It
   never changes an inventory, and the owner's logic is untouched. Unknown items and other
   inventories are ignored.
4. The stats are saved in `vise.storage` and read back at load. Saves happen on every level change
   or item use, and every 30 s while playing. A refused save is logged once and retried at the
   next interval.

**Display.** There is no page: notices go to `vise.log` as `[vanta-survival] notice: …` (for
example `notice: You are getting thirsty.`). Until the inventory's UI question (T-402) is
settled, a page or HUD can listen for `vanta_survival:state`.

## Health

The Manager's decision for T-502 is option (a): the bandage heals through a health read and a
health write, behind `CONFIG.bandage_heals`, which is **off** by default.

- **Off (default):** the bandage changes nothing and logs `used bandage: heal skipped (switch
  off)`. No native is called.
- **On:** the use is queued, and on the next tick the script does the following:
  - reads the player ped, its health and its max health;
  - computes current + 25 % of max (at least 1), capped at max;
  - sets that value.

  The read and the write happen on the same tick, from the value just read.

  | Case | Result |
  |---|---|
  | health already at max | no write; logs `heal not needed: health H of M`, notice "Already at full health." |
  | health 0 or below, a failed or non-integer read, max ≤ 0, or no valid ped | no write; logs `heal not applied: …`, notice "The bandage did not help." |
  | a refused write | logged the same way |
  | success | logs `healed: health A -> B of M`, notice "Bandaged." |

  Two bandages used on one tick add their shares, up to 100 %.
- The value written is never 0 or below, and never above the max read on that tick.
- A bandage whose heal fails is still used up. The inventory removed it before announcing the
  use, and this script never gives items back.
- **Evidence:** the signatures are `static` (T-502 `native-evidence` card). No ped health native
  has a ledger row, and ped health is an integer of unknown scale, which is why the heal is a
  share of the max. Vehicle health is 0..1 (L-007), and that does not carry over to peds.
- **Before switching it on:** the runtime owner runs the probe in the team's internal test notes (T-502).
  The switch goes on only after that probe gives a ledger row.

## Keys and settings

No keys. Settings are in the `CONFIG` table at the top of the script: the two rates per minute,
`max_step`, `save_interval`, and `bandage_heals` (off). Effects are in `EFFECTS`, and levels and their notices are in
`LEVELS`.

## Natives used

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| none with `bandage_heals` off (default) | — | — | no `vise.native` call at all |
| `PLAYER::PLAYER_PED_ID` | `->h` | none of its own; same use as `vanta-inventory` | static |
| `ENTITY::GET_ENTITY_HEALTH` (`0x158C3F087DC97878`) | `h->i32` | none | static (xcheck verified-high) |
| `ENTITY::GET_ENTITY_MAX_HEALTH` (`0x92E8F3C3EA28A89F`) | `h->i32` (2 cells, as VISE 0.4.0's validator requires) | none | static |
| `ENTITY::SET_ENTITY_HEALTH` (`0x742054EA53D89812`) | `h,i32,u64,u64,b,b->` (ped, value, `"0x0000000000000000"` twice as the empty instigator, `false`, `false`) | none | static (VISE's own `ViseHelpers.set_entity_health` form); **unvalidated** |

The last four run only with `bandage_heals` on, only on the tick, each in `pcall`. The ped handle
is checked with `vise.native.handle_valid`.

There is no `ENTITY::DOES_ENTITY_EXIST` check (MOD-CONTRACT rule 3 asks for one before
mutating). The handle comes from `PLAYER_PED_ID` on the same tick, as in `vanta-inventory`, and the
health read just before the write fails on a bad entity, so the write is skipped. Adding that
check would add a fifth native with no evidence.

The probe in the handoff tests the exact argument set before the switch goes on, including the
empty instigator. The two calls use the forms VISE ships and S1's health probe uses. Whether the
game accepts a null instigator is not shown in game yet.

`vise.mods.restore_all` is answered with a log line only (`restore_all: nothing to restore`).
The script leaves nothing to put back: a bandage heal is a one-off write to health, not a
state that stays changed.

## Requirements and conflicts

- VISE 0.4.0 with `require`, and `vanta_core.luau` plus `vanta_core\*.luau` in
  `<LarpRoot>\bin\scripts\lib\` (persistence only).
- `vanta-inventory` for items. Without it the stats still rise, and nothing lowers them.
- Storage (`.data\vanta-survival.json`): one key, `vs:stats`, holding `vs1|h=<hunger>,t=<thirst>`
  (about 25 bytes).

**Events** (`vise.events`):

| Direction | Event | Payload |
|---|---|---|
| in | `vanta_inventory:item_consumed` (from `vanta-inventory`) | `{ inventory, item }` |
| in | `vanta_survival:query` | none |
| out | `vanta_survival:state` | `{ reason, hunger, thirst, hunger_level, thirst_level }`. `reason` is `time`, `use` or `query`. The levels are `fine` or a level name |

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-survival`. There are 21 cases:

- the model: rates, levels, clamping, NaN, records and bad records;
- the script: load, no natives, levels over play time, long gaps, items through the inventory event, ignored payloads, the bandage, reload, saving interval, corrupt and newer records, a refused save and its retry, the query event, an error in the tick or in a handler, and
`restore_all`, and the bandage heal with scripted natives (share of max, cap, no write at full
health, never on a dead player or a bad read, a refused write).

In game: the step-by-step script is in the team's internal test notes (T-502). Every line starts with
`[vanta-survival]`. The lines to expect:

- `ready v0.1.0 (hunger 0% fine, thirst 0% fine, bandage heals off)`
- `thirst fine -> thirsty (50%, time)`, then `notice: You are getting thirsty.`
- `used water_bottle: thirst 10%`, then `notice: Thirst 10%.`
- `used bandage: heal skipped (switch off)`
- `unloaded (reload)`

## Known limits and unknowns

- Nothing has run in game.
- Whether the script tick runs while the game is paused is unknown. If it does, stats rise during a pause.
- Death and respawn do not reset the stats. Detecting death would need a native.
- Being starving or dehydrated has no effect beyond notices (no damage).
- Rates are per real minute of play, not per in-game hour.
- Notices are written from the next tick, so a `notice:` line follows its `used …` line by one
  tick.
- The save in `on_unload` may be refused while VISE reloads the script (storage is frozen then).
  The 30 s interval save bounds the loss to that much play time.

## Provenance and licence

Original code for this repository (MIT). No third-party code.
