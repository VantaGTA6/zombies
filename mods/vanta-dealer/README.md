# Vanta Dealer — v0.1.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0

## What it does

NPC dealers (T-602). The player buys and sells items for `cash` at a dealer point.

1. **Money.** `cash` is an item in `vanta-inventory`'s registry (weight 0, stack 9999, tag
   `currency`), so a trade is two inventory moves like any other. `roadside` containers drop 2–10
   cash.
2. **A dealer** is a point in the world with its own stock book. It has no page, because T-402 and
   T-404 are undecided, so the offers sit on a circle (1.5 m) around the point. Within 3 m of the
   point, the game's interaction prompt shows the offer nearest the player:
   `BUY Water Bottle - 5 cash (6 left)`, `SELL Scrap Metal - 1 cash`, `SOLD OUT Jerry Can`,
   `NOT BUYING Scrap Metal`. Walking around the dealer changes the offer. Pressing the prompt
   trades one unit. The prompt goes away beyond 4.5 m.
3. **Catalog** (`CATALOG` at the top of the script):

   | Item | Player buys | Player sells | Stock | Max |
   |---|---|---|---|---|
   | `water_bottle` | 5 | 2 | 6 | 12 |
   | `canned_food` | 6 | 3 | 6 | 12 |
   | `bandage` | 8 | 3 | 4 | 8 |
   | `jerry_can` | 25 | 10 | 1 | 3 |
   | `repair_kit` | 30 | 12 | 1 | 3 |
   | `scrap` | — | 1 | 0 | 40 |

   The catalog is checked at load: integer prices, sell price never above the buy price (no free
   money), `cash` itself is not traded, stock within 0..max. The prices are placeholders for
   balancing, not tuned.
4. **Stock.** Buying lowers the dealer's stock, selling raises it, up to its max ("won't take
   more"). Every 120 s an offer away from its starting level moves one unit back toward it. Stock
   is saved per dealer in `vise.storage` (`vd:stock:<id>`, a `vd1|item=n,...` record).
5. **Trades are all or nothing.** A buy asks the inventory owner to take the cash, then to give
   the item. If the owner refuses the give (no room, over weight), the cash is given back. A sell
   is the same with item and cash swapped. A refund that also fails is logged as `REFUND FAILED`;
   this script never holds the player's items. The owner answers on `vanta_inventory:result`.
   VISE 0.4.0 delivers events synchronously across scripts (`plugin.cpp` `Script::events_emit`),
   so the answer arrives inside the request.
   - A give that gets **no answer** has an unknown outcome, so nothing is given back (a refund
     could duplicate). It is logged as `TRADE UNKNOWN`.
   - A `take` answered later than its request is given back. Neither case is expected with
     synchronous events.
   - Between the two moves the owner broadcasts `vanta_inventory:state`, and other mods' listeners
     run. A listener that changed the inventory there could make the refund fail. None does
     today.
6. After a trade it sends `vanta_dealer:trade { dealer, side, item, count, price }`.

### Placing dealers

No real dealer location is known yet, so `FIXED_DEALERS` is empty.

| Key | Action |
|---|---|
| 5 (top row) | place a test dealer where you stand, or remove the one within 5 m (at most 8) |
| Shift+5 | TEST: ask `vanta-inventory` for 20 cash (`give`) |
| the game's interaction button | the trade prompt |

The Manager approved 5 and Shift+5 for this script (key map, `docs/MODDING-NOTES.md` §5b).
`CONFIG.dealer_key = nil` unbinds both. The log line `dealer d1 placed at X Y Z` gives
coordinates to copy into `FIXED_DEALERS`. Placed dealers are saved (`vd:dealers`).

### Dealer ped (`CONFIG.spawn_peds`, off)

The trade works without a body. The ped is decoration, as `docs/MODDING-NOTES.md` §5 advises:
ship the interaction first, upgrade it to an NPC later.

- `VISE::_CREATE_PED` `u64,v3,f32->i32` (model, position, heading in radians) is the VISE 0.4.0
  extension. It returns 1 when the game queued the spawn and 0 when it did not. **It never returns
  a handle.** So this script can't find, freeze, move or delete the ped.
- With the switch on, each dealer within 40 m of the player gets one spawn per script load, at the
  dealer point, heading 0, after 45 s of valid player position (early-session crash window,
  L-114). The point's z is the player's `GET_ENTITY_COORDS` z when it was placed; VISE asks the
  game to apply its ground offset, but where the ped lands is unchecked.
- Whether VISE's `u64` argument accepts the model as a hex string is documented upstream (the
  header allows a hex string or a number) but not checked in game. A 0 is retried up to 3
  times, 5 s apart. A 1 is never retried. An error stops all spawns for the load, because the
  native disables itself after a fault until the game restarts.
- `CONFIG.ped_model` must be a 64-bit model hash as a hex string (`"0x..."`). **No civilian ped
  model is known** for 1.0.2.1; the owner reads one in game (handoff, probe step 4). Without a
  valid value, spawning is skipped with one log line.
- **No cleanup.** A reload or `restore_all` can't remove a spawned ped, so every reload with the
  switch on may add another one. Whether the game removes, keeps or moves it is unknown.

## Natives used

| Native | Signature | Ledger | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID` | `->h` | as `vanta-inventory` | static (in use) |
| `ENTITY::GET_ENTITY_COORDS` | `h,b->v3` (`true`) | as `vanta-inventory` | static (in use) |
| prompts: `prompt_helpers` (VISE 0.4.0 library) | — | L-106 (text natives ready); no Vanta prompt row (L-107 hypothesis) | hypothesis |
| `VISE::_CREATE_PED` (only with `spawn_peds`) | `u64,v3,f32->i32` | L-017: `ready` at boot, never exercised | static; upstream tests use fakes only |

All of them run on the tick, in `pcall`. No native runs at load. `vise.native.handle_valid`
checks the player handle.

## Settings

`CONFIG` at the top of the script: ranges (`dealer_range` 3, `dealer_release` 4.5,
`counter_radius` 1.5), `restock_seconds` 120, `max_dealers` 8, `dealer_key` (`0x35`, top-row 5),
`test_cash` 20, and the ped settings above (`spawn_peds`, `ped_model`, `ped_start_delay`,
`ped_spawn_range`, retries).

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-dealer`. There are 21 cases. They cover:
- catalog checks;
- quotes and stock limits, restocking both ways;
- records: round trip, bad versions, clamping;
- no native or key at load;
- placing and removing a dealer;
- the nearest offer changing as the player walks round;
- a buy, a buy without cash, a buy with no room (cash refunded, and a failed refund logged), a give
  with no answer (no refund, `TRADE UNKNOWN`);
- selling up to the dealer's max, selling an item the player doesn't have;
- sold out and restock (saved);
- no inventory owner;
- bad saved records;
- position lost and `restore_all`;
- the keys (5 places, Shift+5 gives cash, `dealer_key = nil` binds nothing);
- a late `take` answer;
- the ped: no model, the start delay, one call only, retries after 0, stop after an error, only
  within 40 m.

The inventory owner is a stand-in peer script that answers exactly like `vanta-inventory`.

In game: the script in the team's internal test notes (T-602).

Expected log lines:
- `[vanta-dealer] ready v0.1.0 (0 dealers, 11 offers, prompts on, peds off)`
- `dealer d1 placed at X Y Z`, `dealer d1 removed`
- `dealer d1: sold 1 water_bottle for 5 cash (stock 5)` / `bought 1 scrap for 1 cash`
- `dealer d1: buy water_bottle refused: take cash: not_enough`
- `notice: Bought Water Bottle for 5 cash.`

## Limits

- One unit per press. There is no quantity choice and no page.
- Prices don't change with stock.
- A dealer's offers only show near the dealer point. The prompt's own range in game is unknown.
- `vanta-inventory` must be loaded: without it every trade says "Trading is unavailable".
- Saved dealers beyond `max_dealers` are ignored at load, and the next save drops them.
- `restore_all` removes the prompts, but the next scan (0.25 s) shows them again near a dealer.
  There is nothing else to restore, apart from spawned peds, which can't be removed.
- Two dealers within 3 m of each other each show a prompt.
- `Prompt.remove_all` at unload removes only this script's prompts (`prompt_helpers` tracks the
  ids it made, per script VM).
