# Vanta Crafting — v0.1.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0 · **Task:** T-503

## What it does

Data-driven crafting at a workbench, through `vanta-inventory`.

1. **Workbench.** A point with the game's interaction prompt, made with VISE `prompt_helpers`.
   - No real workbench positions are known yet. **NUMPAD1** places a test workbench where you
     stand, and the list is saved. Copy coordinates from the log into `FIXED_BENCHES`.
2. **Choosing a recipe.** At a workbench, **NUMPAD2** selects the next recipe and shows it in a notice:
   *Recipe 2/3: 1 Repair Kit = 3 Scrap Metal, 1 Duct Tape (8s) - you have everything*.
   - The prompt shows the selected recipe: **CRAFT REPAIR KIT (3 SCRAP METAL, 1 DUCT TAPE)**.
   - When something is missing it shows **CRAFT REPAIR KIT - NEED 1 DUCT TAPE** instead, taken
     from the inventory's last `state`.
3. **Crafting.** Pressing the prompt starts the recipe's timer; the prompt counts down.
   - Walking more than 4 m away cancels it. Nothing has been taken at that point.
   - When the timer ends, the inputs are taken and the outputs are given.
4. **Atomicity.** Each `take` and `give` is all-or-nothing in `vanta_core`; across several
   requests the mod applies the same rule as `vanta-inventory`'s saves: a crash or refusal can
   lose items, never duplicate them.
   1. Inputs are taken one request each. If a take is refused or never answered, the inputs
      already taken are given back.
   2. Outputs are given one request each. If a give is refused before any output went in (no
      room), every input is given back.
   3. If an output is refused after another one went in, nothing is given back, and the loss is
      logged. Today's recipes have one output each, so this cannot happen with them.
   4. A give that is never answered is not refunded, because a late "ok" would duplicate. A take
      answered "ok" after its timeout is given back.
   5. Answers are synchronous on VISE 0.4.0 (S2, from `plugin.cpp`), so a craft normally
      completes inside one tick.
5. **Display:** notices and prompt text only.
   - No `ui_kit` page (T-402).
   - No vise-menu page (T-404: one menu file per install).

Starter recipes (`RECIPES`, at the top of the script):

| Recipe | Inputs | Outputs | Time |
|---|---|---|---|
| `bandage` | 2 `cloth` | 2 `bandage` | 3 s |
| `repair_kit` | 3 `scrap`, 1 `duct_tape` | 1 `repair_kit` | 8 s |
| `repair_kit_makeshift` | 5 `scrap` | 1 `repair_kit` | 15 s |

`bandage` feeds `vanta-survival`, and `repair_kit` feeds `vanta-fuel`. `cloth` and `duct_tape`
were requested from S2 for the registry and loot. Until they exist, those recipes show
"NEED …", while the makeshift kit works with today's items.

## Keys and settings

| Key | Action |
|---|---|
| NUMPAD1 | within 3 m of a workbench: remove it; elsewhere: place a test workbench here |
| NUMPAD2 | within 2.5 m of a workbench: next recipe; elsewhere: TEST, ask `vanta-inventory` for one set of the selected recipe's inputs |
| the game's interaction button | start the selected recipe |

Key map (`docs/MODDING-NOTES.md` §5b):
- The Manager assigned NUMPAD1 and NUMPAD2 because every top-row digit is taken.
- `super_powers` uses only NUMPAD5 and NUMPAD8.
- Both keys are configurable: `CONFIG.bench_key`, `CONFIG.recipe_key`.
- No F-key is used.
- No Shift chord is used: with NumLock on, Windows reports Shift plus a numpad key as a
  navigation key.
- `vise.input` cannot swallow keys, so the game also sees them.

Settings: the `CONFIG` table holds the ranges, scan interval, answer timeout, workbench cap and
key. Recipes are in `RECIPES` and display names in `NAMES`; `Model.validate` checks the recipes at
load.

## Natives used

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID` (`0x6471F11FF69D8A77`) | `->h` | none of its own; same use as vehicle-access / vanta-inventory | static (T-501 evidence card) |
| `ENTITY::GET_ENTITY_COORDS` (`0x6C660BB25792A0F9`) | `h,b->v3` (`true`) | none of its own | static (T-501 evidence card) |
| through `prompt_helpers` (VISE 0.4.0): `PLAYER::_REGISTER_STANDALONE_INTERACTION`, `_GRANT_INTERACTION`, `_GET_HAS_INTERACTION_BEEN_COMPLETED`, `_UNREGISTER_STANDALONE_INTERACTION`, `IS_PLAYER_CONTROL_ON`, `VISE::_SET_INTERACTION_PROMPT_TEXT` | the library's | L-106, L-107 | **unvalidated** (hypothesis); never called directly |

Calls happen only inside `vise.on_tick`, each in `pcall`. Nothing is called at load or in an event
handler. The unload handler removes prompts for `reload` and `removed`, but not at `shutdown`.

## Requirements and conflicts

- VISE 0.4.0, with `prompt_helpers.luau` in `scripts\lib\`. Without it, the script loads with
  `prompts off`.
- `vanta-inventory` running. Without it, a craft fails with nothing taken, and the log says
  "inventory not running".
  - This mod uses `take`, `give` and `query`, and listens to `result` (its own `vanta-crafting:N`
    request ids) and `state`.
- No shared key with `vehicle-access` or `vanta-fuel`.
- Storage (`.data\vanta-crafting.json`): `benches` holds test workbenches as `{ id, x, y, z }`,
  16 at most.

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-crafting` runs two files.
- 15 model cases, including an exhaustive check that no sequence of answers gives out more than
  it took in.
- 19 whole-script cases, against a fake all-or-nothing inventory.

In game: the step-by-step script with the expected `vise.log` lines is in
the team's internal test notes (T-503). Every line of this mod starts with `[vanta-crafting]`:
- `ready v0.1.0`
- `BENCH t1 placed at …`
- `CRAFT START …`, `TX … take …`, `CRAFTED …`
- `CRAFT FAILED …`, `CRAFT LOST …`
- `unloaded (reload)`

## Known limits and unknowns

- Prompts: whether the game shows them, their range, and their button are L-107 (hypothesis). The
  prompt text is updated with `set_text` while it is shown; that it refreshes on screen is a
  check step.
- A craft timer does not survive a reload. It is dropped, and nothing has been taken at that
  point.
- If the game or script stops between a `take` and the last `give`, items are lost. This is
  logged at unload, when a transaction is in progress. On 0.4.0 the answers are synchronous, so
  that window lies within one tick.
- The weight and slot check is left to `vanta-inventory`. A craft that does not fit is refused
  with every input given back.
- Recipes are content: weights, times and balance are a first guess.
- **Prototype exception to MOD-CONTRACT rule 5.** The NUMPAD2 test give, which hands out a
  recipe's inputs for free, is on by default so the owner can test without loot. It must be
  removed, or put behind a setting, before the mod is called done. `vanta-fuel`'s Shift+0 is the
  same.
- `vise.mods.restore_all` removes the prompts and cancels a craft timer. The mod keeps running,
  so a workbench in range shows its prompt again on the next scan. This matches
  `vanta-inventory`'s containers.
  - A transaction in progress is left to finish. It is atomic, and on 0.4.0 it normally completes
    inside one tick.
- Request ids are `vanta-crafting:<load token>:<n>`. An answer to a request made before a reload
  never matches a new one.
- A give-back after a late "ok" is tracked to its own answer. A refused give-back is logged as
  `LOST` and shown in a notice.

## Provenance and licence

Original code for this repository (MIT). Uses VISE's `prompt_helpers` (MIT, shipped with VISE, not
copied here).
