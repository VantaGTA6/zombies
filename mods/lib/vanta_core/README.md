# vanta_core — v0.1.0

**Status:** prototype (offline tests pass; not yet loaded in game) · **Target:** build 1.0.2.1,
VISE 0.4.0

The ownership layer for Vanta survival mods: item definitions, inventories, saving them, and
telling the rest of the mod what changed. Pure Luau, **no native calls** (decision D-003), so it is
tested offline (`python -I tools/run_luau_tests.py`) and the same rules can later run behind a
server. Loot containers, crafting, fuel and parts, supply drops and the NPC dealer build on it.

## Layout and deploy

```
mods/lib/vanta_core.luau              -> <LarpRoot>\bin\scripts\lib\vanta_core.luau
mods/lib/vanta_core/items.luau        -> <LarpRoot>\bin\scripts\lib\vanta_core\items.luau
mods/lib/vanta_core/inventory.luau    -> ...\lib\vanta_core\inventory.luau
mods/lib/vanta_core/events.luau       -> ...\lib\vanta_core\events.luau
mods/lib/vanta_core/persistence.luau  -> ...\lib\vanta_core\persistence.luau
```

`require("vanta_core")` gives the facade; `require("vanta_core/items")` and so on give one
module. VISE 0.4.0 resolves `require("a/b")` to `scripts\lib\a\b.luau` (subfolders supported; see
`docs/MODDING-NOTES.md` §6b). This README is not deployed. Total size ≈ 43 KB, far under the
256 KiB per-file limit.

**One VM per script.** Each VISE script gets its own copy of every module it requires. Two mods
that both require `vanta_core` do **not** share inventories. One script should own the state
(registry, inventories, saving) and announce changes to the others over `vise.events`:

```lua
bus:on_any(function(payload, name)
	vise.events.emit("vanta_core:" .. name, payload) -- payloads are plain data, < 4 KiB strings
end)
```

## API

Every operation that can fail on game data returns `true, result` or `false, code, detail`
(`code` is a stable string, `detail` a readable message) and **changes nothing when it fails**.
Codec functions that return a value (`encode_*`, `decode`, `validate`) return `nil, code, detail`
instead. Misuse by the programmer (bad constructor options, a handler that is not a function)
raises an error.

### `vanta_core/items` — registry

| Call | Result |
|---|---|
| `items.new()` | empty registry |
| `reg:define(def)` | `true, def` · `false, code, detail` |
| `reg:define_many({def, ...})` | all or nothing: `true, n` · `false, code, "entry i: ..."` |
| `reg:get(id)` / `reg:has(id)` | frozen definition or `nil` / boolean |
| `reg:has_tag(id, tag)`, `reg:ids(tag?)`, `reg:count()` | queries (ids sorted) |
| `items.validate(def)`, `items.valid_id(s)` | check without storing |

Definition: `{ id, name, weight, max_stack, tags?, props? }`. `id` and tags: 1..48 chars of
`[a-z0-9_.-]`, starting with a letter or digit. `name`: 1..64 bytes. `weight`: finite number ≥ 0,
in one unit chosen by the content for every item. `max_stack`: integer 1..9999. `props`: up to 32
string keys with string, boolean or finite number values, for data other systems read (fuel
capacity, durability, …). Unknown fields are refused so typos do not pass silently. Codes:
`invalid_definition`, `invalid_id`, `invalid_name`, `invalid_weight`, `invalid_max_stack`,
`invalid_tags`, `invalid_props`, `duplicate_id`.

### `vanta_core/inventory` — slots, stacks, weight

`inventory.new(reg, { id = "player", slots = 12, max_weight = 25, bus = bus })` — `slots`
1..256; `max_weight` `nil` means no limit; `bus` optional.

| Call | Result |
|---|---|
| `inv:add(item, n)` | fills stacks of that item first, then empty slots (lowest first): `true, slots` |
| `inv:remove(item, n)` | takes from the highest slot first: `true, slots` |
| `inv:remove_from_slot(slot, n?)` | `true, { item, count }` (whole stack if `n` is nil) |
| `inv:move(from, to, n?)` | to empty: move/split; same item: merge if it fits whole; whole stack onto another item: swap |
| `inv:transfer(target, item, n)` | both sides checked first, then applied |
| `inv:clear()` | empties everything |
| `inv:can_add(item, n)`, `inv:can_remove(item, n)` | same checks, no change |
| `inv:max_addable(item)` | units that fit now (slots, stack room, weight) |
| `inv:count(item)`, `inv:has(item, n?)`, `inv:totals()`, `inv:find(item)` | queries |
| `inv:get_slot(i)`, `inv:list()`, `inv:weight()`, `inv:free_slots()`, `inv:is_empty()`, `inv:size()`, `inv:max_weight()` | queries (copies) |
| `inv:load_entries(entries, { drop_unknown? })` | replace contents, all or nothing (used by persistence) |

Codes (`inventory.CODES` describes each): `invalid_count`, `unknown_item`, `over_weight`,
`no_space`, `not_enough`, `invalid_slot`, `empty_slot`, `same_slot`, `stack_full`,
`slot_occupied`, `same_inventory`, `invalid_target`, `invalid_entries`. Counts are integers
1..1,000,000. Weight sums allow a 1e-6 tolerance, so ten 0.1 items fit a limit of 1.

### `vanta_core/events` — bus

`events.new({ on_error = fn(message, name) })`; `bus:on(name, fn)`, `bus:once(name, fn)`,
`bus:on_any(fn(payload, name))` return a token for `bus:off(token)`; `bus:emit(name, payload)`
returns how many handlers ran without error; `bus:count(name?)`.

Handlers run in subscription order inside `pcall`: an error goes to `on_error` and never stops the
other handlers or undoes the operation. Payloads are frozen before delivery. Subscriptions made
during an emit start with the next emit. Nested emits stop at depth 8 (reported to `on_error`).

Events from inventories (only after a successful change):

| Event | Payload |
|---|---|
| `item_added` | `{ inventory, item, count, reason, peer? }` — reason `add` or `transfer` |
| `item_removed` | `{ inventory, item, count, reason, peer? }` — reason `remove`, `transfer` or `clear` |
| `inventory_changed` | `{ inventory, reason, slots }` — reason `add`, `remove`, `move`, `transfer`, `clear`, `load` |

### `vanta_core/persistence` — save and load

| Call | Result |
|---|---|
| `persistence.vise_store(vise.storage, { prefix = "vc:" }?)` | store over the script's VISE storage |
| `persistence.memory_store()` | store for tests (`store.fail_writes = true` to test errors) |
| `persistence.save_inventory(store, key, inv)` | `true` · `false, code, detail` |
| `persistence.load_inventory(store, key, inv, { drop_unknown?, migrations? })` | `true, { loaded, dropped }` · `false, code, detail` (`not_found` for a new player) |
| `persistence.encode_inventory(inv)`, `decode(text, opts)`, `decode_into(inv, text, opts)` | the codec alone |

Record (schema version 1): one string per inventory, `vc1|<slot>=<item>*<count>,...`, for example
`vc1|1=water_bottle*5,3=bandage*3`. Only contents are saved; `slots` and `max_weight` come from the
code, so changing them needs no migration (a save that no longer fits is refused with a code).
A record is one storage value because VISE 0.4.0 caps a value at 512 nodes and 16 KiB per string,
and a script's whole store at 64 KiB (`max_storage_bytes`, raisable in `vise.ini` up to 1 MiB) and
256 keys. A full 256-slot inventory with 48-character ids fits one value (tested); plan on at most
10 bytes plus the id length per occupied slot when budgeting the 64 KiB.

Loading is all or nothing. Codes: `not_found`, `corrupt` (not a string, bad header, malformed
entry), `unsupported_version` (older without a migration, or newer than this build),
`unknown_item` (unless `drop_unknown`), `invalid_entries`, `over_weight`, `invalid_key`,
`storage_rejected` (VISE refused the write: store frozen during a reload, over the byte or key
limit), `storage_error`, `write_failed`, `too_large`. `migrations[v] = function(text) return
upgraded_text end` upgrades a version-`v` record to `v + 1`; there is no older version yet.

## Example: the first playable loop

A loot container gives the player its items and the player consumes one. The same flow, plus a
save and a simulated script reload, is tested in `tests/vanta_core/first_loop_test.luau`.

```lua
local core = require("vanta_core")

local reg = core.items.new()
assert(reg:define_many({
	{ id = "water_bottle", name = "Water bottle", weight = 0.5, max_stack = 5, tags = { "drink", "consumable" } },
	{ id = "bandage", name = "Bandage", weight = 0.1, max_stack = 10, tags = { "medical", "consumable" } },
}))

local bus = core.events.new({ on_error = function(message, name)
	vise.log("[survival] handler error on " .. name .. ": " .. message)
end })
bus:on("item_added", function(e)
	vise.log(string.format("[survival] +%d %s into %s (%s)", e.count, e.item, e.inventory, e.reason))
end)

local store = core.persistence.vise_store(vise.storage)
local player = core.inventory.new(reg, { id = "player", slots = 12, max_weight = 25, bus = bus })
local ok, code = core.persistence.load_inventory(store, "player", player)
if not ok and code ~= "not_found" then
	vise.log("[survival] player inventory not loaded: " .. tostring(code))
end

-- a loot container
local crate = core.inventory.new(reg, { id = "crate_1", slots = 6, bus = bus })
crate:add("water_bottle", 2)
crate:add("bandage", 3)

-- the player takes everything that fits
for id, count in crate:totals() do
	local n = math.min(count, player:max_addable(id))
	if n > 0 then
		crate:transfer(player, id, n)
	end
end

-- and drinks one bottle (the effect itself belongs to the survival mod, not to vanta_core)
if reg:has_tag("water_bottle", "consumable") and player:remove("water_bottle", 1) then
	bus:emit("item_consumed", { inventory = player.id, item = "water_bottle" })
end

core.persistence.save_inventory(store, "player", player)
```

Saving on every change is safe but writes the file each time (VISE replaces it atomically); a mod
can also save on a timer or on unload.

## Natives used

None. The runner fails if a `vanta_core` module calls `vise.native`, `native.call` or `WAIT`.

## Requirements and conflicts

VISE 0.4.0 or later with `require` (scripts in a watched directory). Uses only `vise.storage`,
passed in by the caller. Keys are prefixed `vc:` in the script's own storage file, so they do not
collide with the mod's other keys.

## How to test

`python -I tools/run_luau_tests.py` (add `--analyze` for `luau-analyze`). Tests:
`tests/vanta_core/*_test.luau` — items, inventory, events, persistence, and the first loop.

## Known limits and unknowns

- Not loaded in game yet: the `require` layout follows the VISE 0.4.0 source and the offline shim,
  not an observation. First in-game check: a script that requires `vanta_core` logs `VERSION`.
- State is per script (one VM each); cross-mod sharing goes through `vise.events`, not designed yet.
- No durability, ammo or per-instance data: a stack is `item × count`. Items that need per-unit
  state (a half-full jerry can) need a later extension.
- Remove order (highest slot first) and add order (lowest slot first) are fixed rules, not options.

## Provenance and licence

Original code for this repository (MIT). The VISE limits quoted here were read from the VISE
source (MIT), tag `v0.4.0`: `plugins/luau/src/luau_config.hpp`, `storage.hpp`, `plugin.cpp`.
