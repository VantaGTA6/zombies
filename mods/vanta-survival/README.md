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
   | `bandage` | health: **not applied yet** (see Health) |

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

The bandage's health effect is **not implemented**. The evidence (T-502 `native-evidence` card)
is:

- **No single native can heal by an amount.** `ENTITY::SET_ENTITY_HEALTH`
  (`0x742054EA53D89812`, `h,i32,h,b,b->`, static) sets an absolute value. "+N" also needs
  `ENTITY::GET_ENTITY_HEALTH` (`0x158C3F087DC97878`, `h->i32`, static).
- **That is two health natives**, over the task's limit of one.
- **No ped health native has a ledger row or has run in game.** Ped health is an integer whose
  scale and death threshold are unknown. Vehicle health is 0..1 (L-007), but that does not carry
  over to peds.
- **A set-only bandage could lower the player's health**, because it can't know the current value.

The handoff (`management/handoffs/T-502.md`) has a read-only probe for the runtime owner to run
first, and the decision for the Manager.

## Keys and settings

No keys. Settings are in the `CONFIG` table at the top of the script: the two rates per minute,
`max_step`, and `save_interval`. Effects are in `EFFECTS`, and levels and their notices are in
`LEVELS`.

## Natives used

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| none | — | — | the script never calls `vise.native`, so it cannot crash the game through a native |

`vise.mods.restore_all` is answered with a log line only (`restore_all: nothing to restore`),
because the script changes nothing in the game.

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

Offline: `python -I tools/run_luau_tests.py vanta-survival`. There are 17 cases:

- the model: rates, levels, clamping, NaN, records and bad records;
- the script: load, no natives, levels over play time, long gaps, items through the inventory event, ignored payloads, the bandage, reload, saving interval, corrupt and newer records, a refused save and its retry, the query event, an error in the tick or in a handler, and
`restore_all`.

In game: the step-by-step script is in `management/handoffs/T-502.md`. Every line starts with
`[vanta-survival]`. The lines to expect:

- `ready v0.1.0 (hunger 0% fine, thirst 0% fine)`
- `thirst fine -> thirsty (50%, time)`, then `notice: You are getting thirsty.`
- `used water_bottle: thirst 10%`, then `notice: Thirst 10%.`
- `used bandage: health not applied (no health native yet)`
- `unloaded (reload)`

## Known limits and unknowns

- Nothing has run in game.
- Whether the script tick runs while the game is paused is unknown. If it does, stats rise during a pause.
- Death and respawn do not reset the stats. Detecting death would need a native.
- Being starving or dehydrated has no effect beyond notices. A health effect waits for the decision above.
- Rates are per real minute of play, not per in-game hour.
- Notices are written from the next tick, so a `notice:` line follows its `used …` line by one
  tick.
- The save in `on_unload` may be refused while VISE reloads the script (storage is frozen then).
  The 30 s interval save bounds the loss to that much play time.

## Provenance and licence

Original code for this repository (MIT). No third-party code.
