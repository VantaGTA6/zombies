# Vanta Drops — v0.1.0

**Status:** prototype (offline tests pass; not yet run in game) · **Target:** build 1.0.2.1,
VISE 0.4.0 · **Task:** T-601

## What it does

Timed supply drops whose loot is a `vanta-inventory` container.

1. **Announcement.** Every `CONFIG.interval` seconds (the first after `CONFIG.first_delay`), a
   drop is announced at a random point 80–200 m from the player.
   - A notice says how far and in which direction: *Supply drop 140 m north-east; 15 min left.*
   - A reminder repeats every `CONFIG.remind_interval` seconds until the player reaches it.
2. **Landing.** When the player comes within `CONFIG.land_range` (6 m, horizontal) of the point,
   the drop lands there, at the player's height.
   - No ground-height native is usable: `GET_GROUND_Z_FOR_3D_COORD` is not in the 1.0.2.1 profile.
     Taking the player's height keeps the container on the ground the player stands on.
   - The mod asks `vanta-inventory` for a container with the loot table `supply`
     (`vanta_inventory:add_container`). Searching and looting are then `vanta-inventory`'s own
     prompt and page.
   - If `vanta-inventory` has no `supply` table, the mod asks again with `roadside`.
3. **End.** The drop ends in one of two ways:
   - It is looted: `vanta_inventory:container_emptied` arrives for its id.
   - Its time runs out (`CONFIG.lifetime`, 15 min from the announcement). With the player within
     15 m of a landed drop that holds loot, its time is extended 60 s at a time instead, at most
     5 times. A marker drop without loot is never extended.

   Either way the container is removed (`vanta_inventory:remove_container`), and the next drop
   comes `CONFIG.interval` seconds later.
4. **Without `vanta-inventory`.** If it does not answer (not running, or a version without
   container events), or refuses the container, the drop still lands as a marker prompt with no
   loot: **SUPPLY DROP - NO LOOT (VANTA INVENTORY)**.
   - The mod asks again every `CONFIG.reassert_interval` seconds.
   - The same request is idempotent while the container exists (`duplicate_id` counts as
     present), and brings the container back after `vanta-inventory` reloads.
   - `busy` (the id's old record is still being deleted) also shows the marker until a later ask
     succeeds. A refused re-ask while the container exists keeps it.
5. **Visible object.** It sits behind `CONFIG.prop`, which is off. See *Prop* below.
6. **Display:** notices and prompt text only.
   - No `ui_kit` page (T-402).
   - No vise-menu page (T-404).

## Keys and settings

| Key | Action |
|---|---|
| NUMPAD3 | a drop is active: show where it is and how long it stays; none: TEST, announce a drop 25 m away now |

Key map (`docs/MODDING-NOTES.md` §5b):
- NUMPAD3 is **proposed**, pending the Manager's assignment. It is free in §5b.
- The key is configurable: `CONFIG.key`.
- No F-key and no Shift chord (NumLock turns Shift plus a numpad key into a navigation key).
- `vise.input` cannot swallow keys.

Settings are in `CONFIG`:
- timing: `first_delay`, `interval`, `lifetime`, `near_extend`;
- distances: `min_distance`, `max_distance`, `test_distance`, `land_range`, prompt ranges;
- loot tables: `loot`, `fallback_loot`;
- `auto` (timed drops on or off);
- compass words: `north_is_plus_y`;
- the prop switch.

## Container contract with vanta-inventory (v0.3.0, S2)

The mod does not edit `vanta-inventory`. S2 (Survival Core) added these events in `vanta-inventory`
v0.3.0 (`3ac4679` on S2's branch, approved by the Manager). With an older `vanta-inventory`,
drops land as marker prompts.

| Event | Payload | Answer on `vanta_inventory:result` |
|---|---|---|
| `vanta_inventory:add_container` (out) | `{ id = "drop_<n>", x, y, z, loot, request }` | `op = "add_container"`; `ok`, or `code` = `duplicate_id` (treated as present), `unknown_loot` (retried with `fallback_loot`), `busy` (marker, asked again), `too_many`, `bad_request` |
| `vanta_inventory:remove_container` (out) | `{ id, request }` | `op = "remove_container"`; `ok`, `not_found` or `bad_request` |
| `vanta_inventory:container_emptied` (in) | `{ id }` | — ends the drop; also sent right after re-adding a drop whose saved crate is empty |

- `vanta-inventory` does not save drops (option A). After a reload, this mod asks again with the
  same id, and `vanta-inventory` loads the saved crate, so the loot never rolls again.
- Request ids are `vanta-drops:<load token>:<n>`.
- Drop ids come from a saved counter. Without one (first run, or `.data\vanta-drops.json` lost),
  numbering starts from a load-derived base, so a new drop is unlikely to take the id of an old
  crate record.
- A drop whose saved record is malformed is dropped without a `remove_container`: its crate record
  stays in `vanta-inventory`'s storage. A drop that ends while `vanta-inventory` is not running
  leaves the same kind of record.

## Prop (CONFIG.prop, off)

A visible object needs evidence that does not exist yet (the team's internal test notes (T-601)):
- **A sourced object model exists:** `prop_am_laptop_01a` (ScriptHook VI NativeDB, CC BY 4.0;
  `NOTICE.md`). `mods/lib/vanta_hash.luau` reproduces its hash offline. It is not set here yet:
  `CONFIG.prop_model` stays `nil`, and the prop stays off, until the probe has created and deleted
  one in game.
- `OBJECT::CREATE_OBJECT` returns a `u64`, not a 16-byte handle. Whether that value is an entity
  handle is unknown. The mod turns the prop off if the return is not a handle.
- The delete form (`buf->` or `h->`) is unknown.

`probes/prop-probe.luau` answers these one launch at a time. Turn the prop on only with the values
that probe confirmed.
- At most one object exists. It is deleted when the drop ends, at `restore_all`, and at unload
  (`reload` and `removed`).
- If `CREATE_OBJECT` gives no handle, the mod logs `LEAK?`, because an object may be visible and
  cannot be deleted, and turns the prop off.
- If the delete raises, the prop is also off for the rest of the session, so a second object is
  never made.

## Natives used

| Native | Signature | Ledger row | Level |
|---|---|---|---|
| `PLAYER::PLAYER_PED_ID` | `->h` | none of its own; same use as vanta-crafting | static |
| `ENTITY::GET_ENTITY_COORDS` | `h,b->v3` (`true`) | none of its own | static |
| through `prompt_helpers` (marker prompt only) | the library's | L-106, L-107 | **unvalidated** (hypothesis) |
| prop only, off: `STREAMING::REQUEST_MODEL` `u64->`, `HAS_MODEL_LOADED` `u64->b`, `SET_MODEL_AS_NO_LONGER_NEEDED` `u64->` | as listed | none | static |
| prop only, off: `OBJECT::CREATE_OBJECT` | `u64,v3,b,b,i32,b,i32,u64,i32->u64`; the signature entry is contested (`list-signature-differs`), and the argument values are unverified guesses | none (`prop-probe` pending) | static, contested |
| prop only, off: `ENTITY::SET_ENTITY_AS_MISSION_ENTITY` | `h,b,b->` | L-014 (vehicles only) | runtime-confirmed on vehicles |
| prop only, off: `OBJECT::DELETE_OBJECT` | `buf->` or `h->`, unsourced | none | catalogued |

None of the prop natives is called with the default settings.

Natives run inside `vise.on_tick`, each in `pcall`, and nowhere at load or in an event handler.
The one exception is the unload handler: for `reload` and `removed` it removes the marker prompt and
the prop. VISE documents that natives work there, but this repository has no ledger row for it, so
it is a check step. At `shutdown` nothing is called.

## Requirements and conflicts

- VISE 0.4.0, with `prompt_helpers.luau` in `scripts\lib\` for the marker prompt.
- `vanta-inventory` with the container events above, for loot.
- Storage (`.data\vanta-drops.json`): `drops` holds `{ drop = { n, x, y, z?, phase, left }?,
  next_n }`.
  - The time left is saved every 15 s and at each change.
  - A drop resumes after a reload or a new launch.

## How to test

Offline: `python -I tools/run_luau_tests.py vanta-drops` runs two files.
- 7 model cases: point picking, compass, status text, clock, saved form.
- 33 whole-script cases, against a fake `vanta-inventory` that follows the v0.3.0 contract. These
  cover:
  - landing, looting, expiry, capped extension, reminders;
  - the fallback table, `busy`, refusal and no-inventory markers;
  - an empty crate on re-add;
  - the load-derived id base;
  - re-asking, timers, reload, removal and shutdown;
  - `restore_all`;
  - the prop path with scripted natives.

In game: the step-by-step script is in the team's internal test notes (T-601). Every line of this mod
starts with `[vanta-drops]`:
- `ready v0.1.0`
- `DROP drop_1 announced (TEST key) at …`
- `DROP drop_1 landed at …`
- `drop_1: container made in vanta-inventory (loot supply)`
- `DROP drop_1 ended: looted`
- `container drop_1 removed from vanta-inventory`
- `unloaded (reload)`

## Known limits and unknowns

- **Compass words** assume +y is north. This is unchecked on the 1.0.2.1 map. If the in-game map
  disagrees, set `CONFIG.north_is_plus_y = false`, and the notices give x/y offsets instead.
- **The point is not checked for water, buildings or roads.** No native for that has evidence.
  An unreachable drop simply expires; the TEST key places one 25 m away.
- **Landing height** is the player's height within 6 m of the point. On a steep slope the
  container can sit up to about 2 m off, which is still inside the prompt range, by a small
  margin.
- **No map blip.** No blip native has evidence; the notices carry the direction.
- **Loot** belongs to `vanta-inventory` (`supply` table, S2). This mod never gives items itself.
- **`restore_all`** removes the marker prompt and the prop, and neither comes back until the next
  drop. The drop's clock and its container in `vanta-inventory` stay. That container is
  `vanta-inventory`'s, and it handles `restore_all` for its own prompts.
- **Prototype exception to MOD-CONTRACT rule 5.** The NUMPAD3 TEST drop makes a real `supply`
  container with real loot. It is on by default, so the owner can test without waiting 5 minutes.
  It must be put behind a setting before the mod is called done, like `vanta-fuel`'s Shift+0 and
  `vanta-crafting`'s NUMPAD2.
- With NumLock off, NUMPAD3 is reported as PageDown. The key needs NumLock on, which is a check
  step.
- Removing the script ends the drop and removes its container. A reload keeps it.

## Provenance and licence

Original code for this repository (MIT). Uses VISE's `prompt_helpers` (MIT, shipped with VISE, not
copied here).
