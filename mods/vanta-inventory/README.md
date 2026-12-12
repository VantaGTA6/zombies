# Vanta Inventory — v0.4.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0

## What it does

The first playable loop, and the one script that owns the player's inventory (decision: one VISE
script owns the inventories and saving; other mods use `vise.events`).

1. A loot container shows the game's own interaction prompt (**SEARCH**) when the player is within
   2.5 m; the prompt goes away past 4 m.
2. Pressing it rolls the container's seeded loot table once and moves everything that fits into
   the player's inventory (12 slots, weight 25). What does not fit stays in the container. An
   emptied container's prompt reads **EMPTY**.
3. The inventory page (**F10** → Mods → Vanta Inventory) lists each item with its
   count and weight, plus total weight and slots. Picking water, canned food or a bandage uses one
   and shows a notice; other items say they can't be used.
4. Everything is saved at once in `vise.storage` and read back when the script loads. A refused
   write is logged once, shown as a notice, and retried every second from the tick.

Health, thirst or hunger effects are not here: the script announces
`vanta_inventory:item_consumed` and a later mod applies the effect.

**Containers.** No fixed world positions are known yet, so `FIXED_CONTAINERS` is empty. The page
row **Place Test Container Here** places a test container (loot table `roadside`) where the player stands and logs its coordinates,
which can be copied into `FIXED_CONTAINERS`. Test containers are removed from the inventory page
("Remove Test Containers"). No prop is spawned: a container is only a prompt at a point.

## Keys and settings

| Key | Action |
|---|---|
| F10 (`ui_kit`, shared) | `CONFIG.ui = true`: Mods page → Vanta Inventory (the page, and its "Place Test Container Here" / "Remove Test Containers" rows) |
| F4 (`vise-menu`) | `CONFIG.ui = "menu"`: Extensions & Custom Menus → Vanta Inventory (same rows) |
| F6, or pad hold RB + press D-pad up | `CONFIG.ui = "menu_overlay"`: open or close the overlay menu (`CONFIG.menu_key`, `CONFIG.menu_pad`) |
| in the overlay menu: Up/Down, pad D-pad up/down | move (wraps; held, it repeats) |
| in the overlay menu: Left/Right, pad D-pad left/right | change a list row's value |
| in the overlay menu: Enter, pad A | select (enter a submenu, run an action, tick a checkbox) |
| in the overlay menu: Backspace, pad B | back; closes at the main menu |
| the game's interaction button | search the container whose prompt is shown |

With the default page the script binds **no key of its own** (`docs/MOD-CONTRACT.md` rule 6). The
overlay menu binds F6: an exception to rule 6 that the Manager approved for T-403 and records in
the key map (`docs/MODDING-NOTES.md` §5b, maintained by the Manager on `main`). What GTA VI does
with F6 is a runtime check (T-403.md); `CONFIG.menu_key = "GRAVE"` is the spare. `CONFIG.inventory_key`
adds a key that opens the page and `CONFIG.place_key` a key that places a container; both are
`nil`. Set them only to keys the Manager approves in the key map (`docs/MODDING-NOTES.md` §5b): F6
is the overlay menu's there, F7/F8 reach the game, and `vise.input` cannot swallow keys, so the
game also sees them. F10 itself is `ui_kit`'s
shared Mods page key and is not listed in that map yet.

While the page is open, `ui_kit` switches off the game's controls (its own rule: it disables
control actions every frame, so they come back when the page closes or the script unloads; its own
`on_unload` stops the pause look). **Do not open it
while driving**: the vehicle keeps going without input until the page closes.

**Page modes (`CONFIG.ui`, T-402, T-403).**

| `CONFIG.ui` | Page | Notices | Game UI calls |
|---|---|---|---|
| `true` or `"list"` (default) | `ui_kit` page from F10 → Mods | `ui_kit` notices | `ui_kit` (sprites, controls, pause look) |
| `"menu_overlay"` | list menu on the VISE overlay (`vanta_menu`), F6 / RB + D-pad up; falls back to the `ui_kit` list when no overlay frame arrived by `ui_start_delay`. To become the default once validated in game | a toast at the top of the screen, and the log | none for drawing (the overlay is ImGui on VISE's side, not the game); `PAD::DISABLE_CONTROL_ACTION` while open |
| `"menu"` | `vise-menu` page through VISE's `menu_bridge` (F4 → Extensions & Custom Menus): a first row with the last notice, a weight/slots row, one row per item kind (count 0 included; picking one uses it), then place/remove test containers | the log (`notice: …`) and the page's first row | none (`vise.menu.sync`/`poll_cmd` write and read JSON files) |
| `false` | none; `ui_kit` is never required or ticked | the log (`notice: …`) | none |

Containers, prompts, saving and the events API work the same in all modes.

**Overlay menu (`"menu_overlay"`, T-403).** A list menu in the classic script-menu style: an
original banner image (`banner.png`; a solid banner when it does not draw) with the title, a black
subtitle bar with an "n / total" counter, rows with the selected one highlighted, and the value,
checkbox or count on the right. A description box under the rows explains the selected row. It is
drawn by the library `mods/lib/vanta_menu.luau`, which any Vanta mod can use: menus and rows
(action, checkbox, list, info, submenu), navigation with hold-to-repeat, layout, input mapping and
drawing, all pure and tested offline with a recording stand-in for `vise.ui`.
- Main menu: Weight and Slots, one row per item kind ("Canned Food  x3", the weight on the right,
  the item's icon on the left), Place Test Container Here, Remove Test Containers (when some are
  placed), and Settings.
- An item's submenu: Carried, Weight, Use (consumables), Discard 1 and Discard All (when more than
  one). Discard asks first ("Discard 3 Canned Food?" with Yes/No; No is selected), destroys the
  units, logs `discarded N <item> (destroyed; N left)` and sends `vanta_inventory:item_discarded`.
  There is no world item to drop yet.
- Settings, only what the menu really does, for the session: Block Game Controls (checkbox),
  Menu Scale (0.75x–1.50x), Menu Side (Left/Right). The defaults are `CONFIG.menu_block_controls`,
  `menu_scale` and `menu_side`.
- Rows are rebuilt every tick while the menu is open, so loot taken or items used elsewhere show
  at once.
- The menu opens only after the check below has passed (overlay frames seen and the player ped
  valid for `ui_start_delay`): before that F6 logs `menu not ready yet`, so it is never invisible
  and the control block never runs at game start.
- Its tick runs in its own `pcall`: an error there is logged (once while it repeats, like a draw
  error) and does not stop prompts or saving.
- Input and actions run on the tick; `vise.ui.on_hud` (registered at load, as VISE requires) only
  draws, inside `pcall`, because VISE drops a HUD callback that errors; the error is logged from
  the tick. No native runs in the HUD callback.
- While it is open, game actions are disabled each tick (`menu_block_controls`, see Natives):
  VISE `ui_kit_game`'s list without its two move actions and sprint, so the player can still walk.
  As in `ui_kit_game`, a refused action does not stop the others; one refusal is logged once, and
  when every call is refused the block stops for the session.
- `vise.input` has no mouse position in 0.4.0: keyboard and pad only.
- Needs `enable_overlay=true` in `vise.ini` (VISE's default is false; the overlay hooks DX12
  Present), checked first with `probes/overlay-probe.luau`. The HUD callback counts frames even
  while the menu is closed; when the player ped has been valid for `ui_start_delay` seconds and no
  frame came, the log says `no overlay frames yet (enable_overlay=true in vise.ini?); starting the
  ui_kit list instead` and the list starts; otherwise `overlay menu ready: N overlay frames …`.

**Late `ui_kit` start (`CONFIG.ui_start_delay`, default 45 s).** With `ui = true` (or `"list"`), `ui_kit` is
required and ticked only after the player ped has been valid for that many seconds in a row; the
count restarts if the ped stops being valid, as on a loading screen. Until then the ready line
says `ui pending`, notices go to the log, and the page doesn't exist. When it starts, the log
shows `ui_kit started (player ped valid for 45.0 s)`. This tests the hypothesis from L-114 to
L-118: `ui_kit`'s game-UI start-up crashed when it ran at game start, before the session was
ready. Hot loads did not crash. Starting late means `ui_kit` registers its unload handler and Mods
listener from the tick, under its own `pcall`; whether VISE accepts that has not been checked in
game. Without a page, test
containers are placed only with `CONFIG.place_key`. The ready line says `ui pending`, `ui on`,
`ui overlay`, `ui menu` or `ui off`. With `"menu"`: `vise-menu` reads one `custom_menu.json`, and each script with its own
bridge rewrites the whole file (see `mods/lib/vanta_console.luau`), so this page and
`vehicle-access`'s Vanta Console page replace each other until that is shared. Whether
`vise-menu` fires an action on a click (cookbook §3) or as soon as it is selected (the note in
`vanta_console.luau`) is to be checked in game: in the second case, scrolling over an item row would use one.

Settings: the `CONFIG` table at the top of the script (page mode, slots, weight, optional keys, prompt range
and release, scan interval, container cap, world seed, save retry interval, item rows shown). Items in `ITEMS`, loot in `LOOT_TABLES`.

**Item registry.** This script owns the item definitions: water bottle, canned food, bandage,
scrap metal, and for `vanta-fuel` (T-501, ids agreed with S3) jerry can and repair kit. Both are
consumable, so using one from the page sends `item_consumed`, and `vanta-fuel` applies it or gives
it back. `cash` (weight 0, stack 9999, tag `currency`) is the money `vanta-dealer` (T-602) trades
in. `cloth` (weight 0.2, stack 10) and `duct_tape` (weight 0.2, stack 5), both tagged `material`,
are crafting inputs for `vanta-crafting` (T-503). `roadside` drops the jerry can and the repair kit
at weight 1 each, 2–10 cash at weight 2, 1–3 cloth at weight 3 and one duct tape at weight 2, out
of 21. `vanta-survival` gives water and
food their effects.

## Natives used

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID` (`0x6471F11FF69D8A77`) | `->h` | none of its own; used the same way by `vehicle-access` in L-003/L-005/L-006 (VISE 0.3.2) | static + implicit runtime use on 0.3.2; **unvalidated on 0.4.0** |
| `ENTITY::GET_ENTITY_COORDS` (`0x6C660BB25792A0F9`) | `h,b->v3` (player ped, `true`) | same as above | static + implicit runtime use on 0.3.2; **unvalidated on 0.4.0** |
| through `prompt_helpers` (VISE 0.4.0): `PLAYER::_REGISTER_STANDALONE_INTERACTION`, `_GRANT_INTERACTION`, `_GET_HAS_INTERACTION_BEEN_COMPLETED`, `_UNREGISTER_STANDALONE_INTERACTION`, `IS_PLAYER_CONTROL_ON`, `VISE::_SET_INTERACTION_PROMPT_TEXT` | the library's | L-106 (extension ready at boot, 0.3.2), L-107 (prompt: hypothesis) | **unvalidated**; never called directly |
| through `ui_kit` (VISE 0.4.0): `GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV` and VISE's game UI bridge | the library's | none | **unvalidated**; never called directly |
| `PAD::DISABLE_CONTROL_ACTION` (`0xF863094301664992`), overlay menu only | `i32,u32,b->` (`0`, action hash, `false`), 37 actions per tick while the menu is open. The signature is the one VISE's `ui_kit_game.luau` uses; our `data/vise-signatures-1.0.2.1.json` entry has no signature | none; `ui_kit_game` runs the same call while a `ui_kit` page is open | static; **unvalidated** as our own call. Which game action each menu key triggers in GTA VI is not recorded. Refusals are logged once; all refused stops it; `menu_block_controls = false` or the Settings checkbox turns it off |

Evidence cards (from the `native-evidence` subagent, T-401): both direct natives are in the 0.4.0
profile with those hashes; the planned signatures match the ScriptHook VI cross-check (args and
return) and our existing use. Both are called only inside `vise.on_tick`, each in `pcall`; the
handle is checked with `vise.native.handle_valid` and the coordinates must be finite numbers.
Nothing is called at load or in an event handler. `on_unload` removes prompts for `"reload"`
and `"removed"` (VISE runs those on the script's tick, where natives work) and skips it at
`"shutdown"`, when natives are unavailable.

## Requirements and conflicts

- VISE 0.4.0 with `require`, and in `<LarpRoot>\bin\scripts\lib\`: `vanta_core.luau`,
  `vanta_core\*.luau` (this repository), VISE's `prompt_helpers.luau`, and for the page
  `ui_kit*.luau` + `ui_kit_atlas.png` (`CONFIG.ui = true`), or `menu_bridge.luau` (`"menu"`); for
  `"menu_overlay"` `vanta_menu.luau` in `lib\`, the images in `<LarpRoot>\bin\scripts\vanta_icons\`
  (they are optional: rows without an icon and a solid banner otherwise), and `enable_overlay=true`.
  Without one of them the script still loads and logs what is missing (no page, or no prompts).
- `tick_hz` ≥ 60 for `ui_kit` (`CONFIG.ui = true`) and for the overlay menu's input.
- Only one script may own the inventory: do not run a second copy. Other mods use the events below.
- Storage (`.data\vanta-inventory.json`): `vc:player`, `vc:crate:<id>` (vanta_core records),
  `vi:containers` (the list of placed containers: `id`, position, loot table). About 70 bytes per
  container. A container counts as searched when its `vc:crate:<id>` record exists. Removing test
  containers saves the list first and deletes their crate records after.
- Save order: crate records, then the container list, then the player, stopping at the first
  refused write. A crash or refusal between two writes can lose loot but never duplicate it.
- `vise.mods.restore_all` (a `vise.events` name, as in VISE 0.4.0 `docs/luau-cookbook.md`; who
  emits it on the install is not checked) is handled on the next tick: our prompts are removed and the page is
  closed. A container still in range gets a fresh prompt from the next scan.

**Events for other mods** (`vise.events`; payloads are plain data):

| Direction | Event | Payload |
|---|---|---|
| in | `vanta_inventory:give` / `vanta_inventory:take` | `{ item, count, request? }` |
| in | `vanta_inventory:use` | `{ item, request? }` |
| in | `vanta_inventory:query` | none |
| in | `vanta_inventory:add_container` | `{ id, x, y, z, loot, request? }` (a drop; see below) |
| in | `vanta_inventory:remove_container` | `{ id, request? }` |
| out | `vanta_inventory:result` | `{ op, ok, code?, item?, count?, request? }` (codes from `vanta_core`, or `bad_request`, `not_consumable`); for the two container ops `{ op, ok, code?, id?, request? }` |
| out | `vanta_inventory:container_emptied` | `{ id }`, once, when a drop has nothing left |
| out | `vanta_inventory:state` | `{ inventory, reason, items = { [id] = count }, weight, max_weight, slots, free_slots }` |
| out | `vanta_inventory:item_consumed` | `{ inventory, item }` |
| out | `vanta_inventory:item_discarded` | `{ inventory, item, count }` (overlay menu; the units are destroyed) |
| out | `vanta_core:item_added`, `vanta_core:item_removed`, `vanta_core:inventory_changed` | as in `mods/lib/vanta_core/README.md` (player and containers) |

**Drops** (T-601, for `vanta-drops`): a container another mod adds, with the same SEARCH prompt
and looting as any other.
- `add_container`: the id must match `^drop_[a-z0-9_]+$`, at most 32 characters. Codes:
  - `bad_request`: a bad id or a position that is not three numbers;
  - `unknown_loot`: no loot table by that name (`roadside`, `supply`);
  - `duplicate_id`: a container with that id exists;
  - `too_many`: drops and test containers together reach `max_containers` (32);
  - `busy`: a removed drop with that id still has a crate record whose delete failed (it is
    retried from the tick).
- **Persistence (option A):** the drop list is not saved. After a reload the owning mod adds its
  live drops again with the same ids. The contents are saved as `crate:<id>` like any container,
  so a re-added drop keeps what is left and never rolls again.
- `remove_container`: drops only (`not_found` for test or fixed containers, or an unknown id).
  It deletes `crate:<id>` and removes the prompt on the next tick (prompt calls are natives).
- Crate records of drops the owner never adds again after a reload stay in storage.
- "Remove Test Containers" leaves drops alone.
- `container_emptied { id }` is sent once per load, when a search leaves a drop empty, or when a
  drop is added whose saved crate is already empty.
- The `supply` loot table: 3 rolls of repair kit (2), jerry can (2), bandage ×2–3 (3), canned food
  ×2 (3), water ×2 (3), duct tape ×1–2 (2) and cash ×10–40 (3); weights in brackets.

Any script on the install can send these events: `give`, `take` and `use` are trusted as they come
(there is no sender identity in `vise.events`). That is fine for a single-player prototype; a
server-authoritative version must check them.

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-inventory vanta_menu` (48 + 12 cases: load, seeded loot,
placing, prompt range and release, looting, full inventory, page rows and sprite estimate, using
an item, reload, corrupt data, refused saves and their retry, save order (looting and removing), `restore_all`, unload at
shutdown, the optional place key, the events API, the native allowlist, the three `CONFIG.ui`
modes, and drops: request checks and codes, supply loot and the emptied event, a re-added drop
after a reload, removal, and a failed record delete; the overlay menu: open/close and drawing, an
item's Use and Discard with its confirm, saving, the control block, its failure and the Settings
checkbox, the pad, scale and side, rows updated while open, toasts, a contained draw error, the
fallback to the list, and `restore_all`; and `vanta_menu`'s rows, navigation, submenus, scrolling,
hold-to-repeat, layout, control-block calls and drawing).

In game (offline story mode, a disposable save; godmode state recorded): the step-by-step script
with the expected `vise.log` lines is in `management/handoffs/T-401.md`; for the overlay menu and
the overlay probe in `management/handoffs/T-403.md`. Every line of this mod
starts with `[vanta-inventory]`: `ready v0.4.0`, `container p1 placed at …`, `container p1 rolled
roadside: …`, `container p1 looted: took …`, `used 1 water_bottle (… left)`, `unloaded (reload)`.

## Known limits and unknowns

- Nothing has run in game. Whether the prompt shows, at what distance the game itself draws it,
  and which button completes it are unknown until the first run (L-107 is a hypothesis).
- A prompt belongs to the game script VISE was ticking in; after a save load the game drops it and
  the next scan makes it again. Prompts are removed on unload.
- The weight unit is the content's choice; the page shows plain numbers.
- `ui_kit`'s sprite budget: the page is about 100–150 sprites with four item kinds; item rows are
  capped at 10.
- Using an item has no effect yet besides removing it.
- Overlay menu: nothing has run in game. Whether the overlay draws on this install (L-103:
  `draw_text` drew nothing with the overlay off), whether `draw_image` loads the PNGs, how large
  ImGui's default font looks at 1080p (`draw_text` has no size argument; a font can be loaded with
  `vise.ui.load_font`, not done yet), what the game does with F6 and RB + D-pad up, and whether the
  control block holds are all to be checked (T-403.md). Settings last for the session only.
- The overlay menu opens in a vehicle too; while it is open the vehicle actions in the block list
  (horn, handbrake, exit, radio, vehicle weapon) are disabled, and the arrows, Enter and Backspace
  still reach the game. **Do not open it while driving** until T-403 step 12 says what happens.

## Images

`icons/*.png`: original flat art drawn from basic shapes by `icons/make_icons.py` (Pillow;
`python -I mods/vanta-inventory/icons/make_icons.py` writes them again): a 64×64 icon per item id,
`unknown.png`, and the menu banner `banner.png` (864×192, no text). No game asset and no image
from another project.

## Provenance and licence

Original code for this repository (MIT). Uses VISE's `ui_kit` and `prompt_helpers` (MIT, shipped
with VISE, not copied here). The control-action hashes the overlay menu disables are from VISE's
`scripts/lib/ui_kit_game.luau` (v0.4.0, MIT, Copyright (c) 2026 letilav0), credited in
`mods/lib/vanta_menu.luau`. The menu's look follows the classic script-menu layout; no code from
any menu project is used. API facts read from the VISE source, tag `v0.4.0`.
