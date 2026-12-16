# VISE 0.4.0: impact on Vanta (T-101)

Offline analysis, 2026-12-12. No game launched, nothing written to `<LarpRoot>`. Scope: what touches
our scripts, the upgrade itself, and what 0.4.0 unlocks for the next mods. Evidence levels follow
the evidence levels in the README; everything here is **static** unless a row says otherwise.

## 0. Sources

| Item | Value |
|---|---|
| Upstream | `letilav0/VISE` (MIT), research clone, `git fetch --tags` |
| `v0.3.2` | annotated tag → commit `0f79f01ef49923bf59066a6fdee36971a5caaba3` (2026-12-09) |
| `v0.4.0` | annotated tag → commit `2f4381534b6f142341bb7283e406e90b96cc3905` (2026-12-11, "Release v0.4.0") |
| Distance | 255 commits `v0.3.2..v0.4.0`; clone HEAD `b76f6f2` is `v0.4.0` + 1 commit, same native profile |
| Install = `v0.3.2`? | yes: `vise-bundle.json` says 0.3.2; the installed native profile, hook profile, all nine `scripts/lib` modules and the two active example scripts are byte-identical to the `v0.3.2` tag after CRLF→LF (bundle ships CRLF) |

References below are `path:line` at tag `v0.4.0` unless marked `@v0.3.2`. "CL" = `CHANGELOG.md` at
`v0.4.0`.

## 1. Our dependencies (grep of `mods/` and `probes/`)

**VISE Luau API** (`vise.d.luau` lines): `vise.log`, `vise.on_tick`, `vise.on_unload` (7600–7606);
`vise.native.available`, `.call`, `.handle_valid` (7174–7181); `vise.memory.read` (7224);
`vise.input.is_down`, `.just_pressed` (7250–7253); `vise.storage.get`, `.set`, `.remove`
(7295–7300); `vise.menu.sync` (7310, via `menu_bridge`); `vise.gameui.notice` (7569).

**Modules via `require`**: `menu_bridge` (`MenuBridge.new`, `bind_key`, `add_menu`, `add_action`,
`add_toggle`, `set_label`, `poll`, `sync`, `to_json`); `game_ui` (required, never called);
`vanta_console` (ours). Not used: `prompt_helpers`, `list_menu_helpers`, `vehicle_helpers`,
`vise_helpers`, `world_helpers`, `math_helpers`.

**Natives** — 34 in `mods/vehicle-access/vehicle-access.luau` (the probes use subsets of them):

| Native | Signature |
|---|---|
| `PLAYER::PLAYER_PED_ID` | `->h` |
| `ENTITY::GET_ENTITY_COORDS` | `h,b->v3` |
| `ENTITY::DOES_ENTITY_EXIST`, `IS_ENTITY_A_VEHICLE` | `h->b` |
| `ENTITY::GET_ENTITY_POPULATION_TYPE` | `h->u32` |
| `ENTITY::GET_ENTITY_MODEL` | `h->u64` |
| `ENTITY::SET_ENTITY_AS_MISSION_ENTITY` | `h,b,b->` |
| `PED::GET_VEHICLE_PED_IS_USING`, `GET_VEHICLE_PED_IS_ENTERING` | `h,b->h` |
| `PED::GET_PED_NEARBY_VEHICLES` | `h,buf->` |
| `PED::IS_PED_A_PLAYER` | `h->b` |
| `VEHICLE::GET_CLOSEST_VEHICLE` | `v3,f32,u64,i32->h` |
| `VEHICLE::GET_VEHICLE_ENGINE_HEALTH`, `GET_VEHICLE_BODY_HEALTH` | `h->f32` |
| `VEHICLE::GET_VEHICLE_NUM_OF_BROKEN_OFF_PARTS` | `h->i32` |
| `VEHICLE::_IS_VEHICLE_ANY_TYRE_BURST` | `h->b` |
| `VEHICLE::SET_VEHICLE_DOORS_LOCKED`, `SET_VEHICLE_TYRE_FIXED` | `h,i32->` |
| `VEHICLE::SET_VEHICLE_NEEDS_TO_BE_HOTWIRED` | `h,b->` |
| `VEHICLE::SET_VEHICLE_ENGINE_HEALTH`, `SET_VEHICLE_BODY_HEALTH` | `h,f32->` |
| `VEHICLE::SET_VEHICLE_TYRE_BURST` | `h,i32,b,f32->` |
| `VEHICLE::SET_VEHICLE_FIXED` | `h->` |
| `VEHICLE::SET_VEHICLE_DENSITY_MULTIPLIER_THIS_FRAME`, `SET_RANDOM_…`, `SET_PARKED_…`, `0x48E24B3273B0167D` (`_SET_VEHICLE_DENSITY_MULTIPLIER_ON_ROADS_THIS_FRAME`) | `f32->` |
| `0x577DA37A39233D5C` (`POPULATION::DISABLE_AMBIENT_ROAD_POPULATION`) | `b,b->` |
| `0x1ADD715E436F420B` (`POPULATION::ENABLE_AMBIENT_ROAD_POPULATION`) | `->` |
| `VEHICLE::IS_THIS_MODEL_A_TRAIN` | `u64->b` |
| `VEHICLE::GET_VEHICLE_CLASS` | `h->u32` |
| `VEHICLE::GET_PED_IN_VEHICLE_SEAT` | `h,i32->h` |
| `VEHICLE::GET_VEHICLE_MODEL_NUMBER_OF_SEATS` | `u64->i32` |
| `VEHICLE::DELETE_VEHICLE` | `buf->` |

Plus `probes/vehicle-raycast.luau.disabled` (HOLD, L-015): `CAMERA::GET_GAMEPLAY_CAM_COORD ->v3`,
`CAMERA::GET_GAMEPLAY_CAM_ROT i32->v3`, `SHAPETEST::START_EXPENSIVE_SYNCHRONOUS_SHAPE_TEST_LOS_PROBE
v3,v3,i32,h,i32->i32`, `SHAPETEST::GET_SHAPE_TEST_RESULT i32,buf,buf,buf,buf,b->u32`; and
`probes/probe.luau`: 21 tier-A zero-argument natives (`PLAYER::_…RELATIONSHIP…`,
`PLAYER::_SET_PLAYER_STATE_DEAD`, `TASK::_DISABLE/_ENABLE_AMBIENT_SCENARIO_MODE`).

## 2. What changes between v0.3.2 and v0.4.0

### Native profile (`profiles/natives.1.0.2.1.json`) — input for T-105

Same 6,829 entries; **3 entries changed, all names only** (hash ↔ RVA pairs are unchanged; the
names moved between hashes, CL:70, upstream issue #80):

| Hash (RVA) | v0.3.2 name | v0.4.0 name (line) |
|---|---|---|
| `0x53852E42645E00E9` (`0x04A89840`) | `VEHICLE::_IS_THIS_MODEL_A_BUS` | `VEHICLE::IS_THIS_MODEL_A_CAR` (29984) |
| `0x6241EB3F464A92E9` (`0x04A898A0`) | `VEHICLE::IS_THIS_MODEL_A_CAR` | `VEHICLE::IS_THIS_MODEL_A_HELI` (29989) |
| `0xB9874E62FB539C94` (`0x04A89900`) | `VEHICLE::IS_THIS_MODEL_A_HELI` | `VEHICLE::_IS_THIS_MODEL_A_JETSKI` (31939) |

- `_IS_THIS_MODEL_A_BUS` no longer exists; a call by the old name `IS_THIS_MODEL_A_CAR` or
  `IS_THIS_MODEL_A_HELI` reaches a **different function** on 0.4.0. **We call none of the three.**
- `VEHICLE::IS_THIS_MODEL_A_TRAIN` (`0x3E120E8B03F73707`, line 30004) is **unchanged**. Its
  `vise.d.luau` tag `[HIGH] sig: u64->b (u64_width_mismatch)` (6223) is the same on both versions,
  as are the tags on `GET_CLOSEST_VEHICLE` (6162) and `GET_VEHICLE_MODEL_NUMBER_OF_SEATS` (6198):
  pre-existing warnings, not a 0.4.0 change.
- All 34 natives above plus the probe natives: same hash, same RVA on both tags (script check).
- Our `data/vise-1.0.2.1.json` equals the `v0.3.2` profile (CRLF). T-105 must rename the 3 entries
  (7 lines in the upstream diff); provenance hashes change.

### Runtime behaviour that touches our calls

| Change | Ref | Effect on us |
|---|---|---|
| **`buf` arguments not 16-byte aligned are passed as an aligned copy, copied back after the call** | CL:73; `plugins/luau/src/plugin.cpp:1707-1733, 1855-1880` | Touches `GET_PED_NEARBY_VEHICLES h,buf->` and `DELETE_VEHICLE buf->`. Results written into the buffer still come back. **Risk (hypothesis):** if the native stores a pointer *into the passed buffer itself*, that pointer now names a temporary copy. The address we read back must be re-validated in T-104 (key 2 / 8). |
| Native handler check reads 64 bytes instead of 32: 14 more profile natives load | CL:18; `docs/ui/kit.md:20-24` | Registration counts change (0.3.2 log: `verified=6814, skipped=15`). Skipped natives are now named in the log (CL:72): check none of ours is listed. |
| Unresolved `vise.native.call` names the native in the error | CL:45 | Only our error text changes. |
| A failing `on_tick` logs a stack trace and stops that handler | CL:43 | Diagnostics only. |
| `print` raises a clear error | CL:44 | We never call `print`. |
| `vise.gameui.notice` frees the oldest of 32 entries | CL:65 | Binding identical (`plugin.cpp:4247` vs `@v0.3.2 plugin.cpp:3990`, same 51 lines); the mod posts many notices, so this is a fix in our favour. |
| `max_source_bytes` default 64 → 256 KiB | CL:38; `plugins/luau/src/luau_config.hpp:14` | Our install sets no `max_source_bytes`, so 256 KiB applies. `max_scripts` stays 8. |

### Libraries in `scripts/lib`

| Module | Changed? | Effect |
|---|---|---|
| `menu_bridge` | yes, +12/−1 (`scripts/lib/menu_bridge.luau:429-434, 451-454, 461, 558`) | Pages are now kept in a module-level `shared_menus` list and `to_json` serialises it, so one script's `sync` no longer drops another's pages. `bind_key`, `new`, `add_*`, `set_label`, `poll`, `sync` signatures unchanged. `vanta_console` keeps working; the "last bridge wins" warning in its header becomes obsolete. |
| `game_ui` | yes (+110) | We only `require` it under `pcall`; no call to check. |
| `list_menu_helpers` | yes (quick-tap fix, CL:66) | not used |
| `vise_helpers`, `world_helpers`, `game_ui_native` | yes | not used |

### `sdk/luau/vise.d.luau`

Additions only for what we touch: signature strings `"i32->b"`, `"u32->b"`, `"u64,v3,f32->i32"`,
`"buf,i32->u32"` (52-57); `ViseBuiltinNativeName` with ten `VISE::` names (7126-7139);
`vise.ui.canvas_*`; and a typed `vise.gameui` (`ViseGameUiApi`, 7566), which was untyped in
0.3.2. The declarations of every API we use (§1) are unchanged.

## 3. What 0.4.0 unlocks (only these four)

### `VISE::_CREATE_PED` — static

- Signature `u64,v3,f32->i32`: model hash, x, y, z, heading in radians (`core/include/vise/ped_spawn.hpp:14-19`;
  `docs/luau-cookbook.md:1083`). `|x|, |y| < 32768`.
- Returns `1` when the game queued the request, `0` when it did not (no token, no dispatcher, refused).
  **Asynchronous, no handle**: the ped appears later as a normal ambient ped. The cookbook's
  "poll `GET_CLOSEST_PED` + compare model" can pick an **existing** ped of the same model
  (`ped_spawn.hpp:5-8`), so it is not proof of our spawn. `REQUEST_MODEL` is called for us.
- Failure: a fault turns the native off until the game restarts; later calls raise (CL:31, 74).
  Registered only on build 1.0.2.1; check `vise.native.resolve("VISE::_CREATE_PED")` first.
- Upstream fixed a crash "seconds after a spawn" inside 0.4.0 (CL:74): now goes through the game
  dispatcher as `PED::_CREATE_PED_OUTFIT_VARIANT`. Note the cookbook (`docs/luau-cookbook.md:1091`)
  still names `_CREATE_PED_OUTFIT`: a doc lag, the header and changelog agree on the new path.
- For us: the dealer/NPC body of `docs/MODDING-NOTES.md` §5. Needs its own ledger rows before use.

### `VISE::_CREATE_VEHICLE` — static

- Signature `u64,v3,f32->i32`: model (loaded first: `STREAMING::REQUEST_MODEL`, wait
  `HAS_MODEL_LOADED`), position, heading in radians (`core/include/vise/vehicle_create.hpp:10-20`;
  cookbook 846-917).
- Returns `1` taken, `0` queue busy (retry next tick), `-1` refused (not a vehicle model, outside the
  world). **No handle**: find it near the point by model (`ENTITY::_GET_ENTITIES_NEAR_POINT` →
  `MISC::_GET_VEHICLE_FROM_INDEXED_ITEM` → `GET_ENTITY_MODEL`, cookbook 912). Release the model after.
- Failure: a fault disables it until restart, then calls raise. Requires `hooks.vehicle_create`
  (`profiles/1.0.2.1.json:79`). Spawns where asked, through walls: 0.5 m above ground.
- For us: supply drops, spawn-a-car for the maintenance/fuel loop, a test car for T-104 without
  hunting one. Needs ledger rows.

### `ui_kit` — static

- Files: `scripts/lib/ui_kit*.luau` (17 modules) + `ui_kit_atlas.png`; no module exceeds 48 KiB.
  Depends on the 0.4.0 core (64-byte handler check loads `GRAPHICS::_DRAW_SCRIPT_SPRITE_WITH_UV`;
  `docs/ui/kit.md:17-28`). Not usable on 0.3.2.
- Use: `local UI = require("ui_kit")`, build `UI.menu(title, rows)`, open it with
  `UI.open_with(menu, { key = …, pad = {…} })`, call `UI.tick(dt)` from our `on_tick`
  (kit.md:58-72). `UI.register(name, menu)` puts the mod on the shared **Mods** page,
  **F10 / LB+RB** (kit.md:76-91).
- Inventory and menus: rows (`UI.toggle/slider/choice/submenu/action/info`), pause pages, the map
  section's catalogue look (picture cards, filters), `UI.confirm`/`UI.choose`, `UI.keyboard` (naming),
  `UI.wheel` (quick slots). HUD without taking controls: `UI.panel` (meter), `UI.bar` (fuel),
  `UI.hold` ("hold to loot"), `UI.label` over a handle, `UI.checklist`, `UI.timer` (kit.md:316-352).
- Limits (kit.md:381-402): ≤ 400 script sprites per frame shared by all game scripts, kit stops at
  360, **one sprite per letter** (examples use 105-351: inventory pages must stay short);
  16 pictures for all scripts; needs `tick_hz` ≥ 60; open screens switch off game controls;
  a script crashing with a pause screen open leaves the world dark until the next pause screen.
- Key map: the examples bind F3-F11, Home, End; F4 (catalogue example) collides with vise-menu.
  Our mods should register on the Mods page (F10, free on our key map) rather than add keys.

### 256 KiB source limit — static

Per file, counted on disk (CRLF adds a byte per line) (CL:38). Matters for: 0.4.0's own
`vise_helpers.luau` (64,709 bytes LF, over 64 KiB with CRLF) and for `vanta_core` modules later.
**Rollback consequence**: 0.4.0 libraries must not stay under a 0.3.2 core (64 KiB default).

## 4. Upgrading this install

Starting state (`tools/runtime_check.py`, 2026-12-12): VISE 0.3.2, ABI 1.1, larp 1.3.1; profile
matches the catalog; 4 mapped files `DRIFT (repo newer)`; `.data/vehicle-access.json enabled=true`;
`.data/super_powers.json god_protection=true`; `vise.ini` has only `[vise] tick_hz=60,
log_level=info, enable_luau_watch=true`; active scripts `vehicle-access.luau`, `super_powers.luau`,
`vise_trainer.luau`; `plugins/hello.asi` active; `profiles/natives.example.json` present.

What the 0.4.0 installers do (static, from source):

| Item | `Install-VISE.cmd` | `vise-manage install` |
|---|---|---|
| `vise.ini` | kept (`Install-VISE.cmd:976-993`) | kept unless `--force-config` |
| `plugins/vise-menu-settings.json`, `plugins/vise-mnk.ini` | kept (`:100-103`) | kept |
| our scripts in `scripts/`, `scripts/.data`, `.disabled`, `scripts/lib/vanta_console.luau` | untouched (not in bundle) | untouched |
| bundled `scripts/**/*.luau`, `profiles/*.json`, `plugins/*.asi`, DLLs, `vise-bundle.json` | overwritten (`:995-1003`) | overwritten |
| `scripts/lib/ui_kit_atlas.png`, `scripts/examples/ui_kit_examples/*.png`, `plugins/.disabled/hello.asi`, `tools/vise-manage.*` | copied | **skipped** — allowlist `_is_installable_vise_file` (`scripts/vise-manage.py:1623-1643`) takes only `*.luau`, `*.asi`, profile `*.json`, DLLs; found in the T-103 dry run, corrected here |
| `plugins/hello.asi` | **removed** when `plugins/.disabled/hello.asi` lands (`:1004-1020`) | **kept** (doctor only warns) |
| `scripts/vise_trainer.luau` (active copy, unmodified example) | **removed** (same block) | **kept** |
| `profiles/natives.example.json` | **kept** — not cleaned | kept |

`natives.example.json` matters: every `profiles/natives*.json` is loaded as a native map
(`core/src/profile.cpp:1615-1619, 1685-1687`). It holds placeholder `EXAMPLE::` entries for build
`example-offline`. Remove it by hand so the install matches a clean 0.4.0 bundle (CL:71).
`super_powers.luau` stays active (identical to the 0.4.0 example) with `god_protection=true`.

**Backup list** (implemented in `tools/runtime_backup.py`, read-only on the install):
`bin/scripts/**` (incl. `lib/`, `examples/`, `.data/`, `.disabled/`), `bin/vise.ini`,
`bin/plugins/**`, `bin/profiles/**`, `bin/xinput1_4.dll`, `bin/vise_core.dll`,
`bin/vise-bundle.json`, `bin/.vise-install-manifest.json`, `bin/tools/vise-manage.*`, `bin/mods/**`,
`bin/vise.log`, and `%LOCALAPPDATA%\VISE\custom_menu*.json`. Runner and game files are not copied.

**Backup run** (2026-12-12 10:58 local): `python -I tools/runtime_backup.py` → 79 files,
9,056,444 bytes, each copy re-hashed, `result: verified`, folder
`<main worktree>/.runtime/backups/20261212-105827/` with `MANIFEST.json`.

### Upgrade steps (T-103, only after the owner's go-ahead; game and runner closed)

1. `python -I tools/runtime_check.py` and `python -I tools/runtime_backup.py`; keep both outputs.
2. Owner authorizes and downloads `VISE-Runner-Bundle-0.4.0-windows-x64.zip` from the `v0.4.0`
   GitHub release; record its sha256 and the release's published digest if shown.
3. Preview: `python <bundle>\tools\vise-manage.py install --target <LarpRoot>\bin --bundle <zip> --dry-run --json`
   (no `--force-config`). `--target` must be `bin` itself: `cmd_install` resolves the path as given,
   without the `<root>`→`<root>\bin` redirect the other subcommands do (`scripts/vise-manage.py:1669-1671`
   vs `1911`). Check that no file of ours is listed.
4. Install: the same command without `--dry-run`. Keep the JSON summary.
5. Clean-up by hand (what `vise-manage` does not do): delete `bin\plugins\hello.asi`,
   `bin\scripts\vise_trainer.luau` and `bin\profiles\natives.example.json` (all in the backup);
   copy the files its allowlist skips from the verified bundle: `scripts\lib\ui_kit_atlas.png`
   (without it `ui_kit` has no atlas), `scripts\examples\ui_kit_examples\*.png`,
   `plugins\.disabled\hello.asi`, `tools\vise-manage.*`.
6. Fix the console drift: deploy the committed `mods/lib/vanta_console.luau` and
   `mods/vehicle-access/vehicle-access.luau`; record commit and sha256.
7. `python -I tools/runtime_check.py`: expect VISE 0.4.0, `limit 262144 bytes (default…)`, the
   native profile **DIFFERS** from the catalog (expected until T-105), mapped scripts in sync.

### Rollback (exact)

Game closed. `<B>` = the backup folder.

1. Delete the folders a VISE install owns: `bin\scripts\lib`, `bin\scripts\examples`,
   `bin\plugins`, `bin\profiles`, `bin\tools\vise-manage.*` — the 0.4.0 lib set and examples must
   not survive under a 0.3.2 core (§3, 256 KiB).
2. Copy `<B>\bin\*` back over `<LarpRoot>\bin\` (`Copy-Item -LiteralPath <B>\bin\* -Destination
   <LarpRoot>\bin -Recurse -Force`), and `<B>\localappdata\VISE\*` back to `%LOCALAPPDATA%\VISE\`.
3. Verify: every file of `<B>\MANIFEST.json` hashes equal in the install;
   `runtime_check.py` shows VISE 0.3.2 and `installed profile matches`.

## 5. Regression checklist for T-104

Before launching: `runtime_check.py` clean except the expected profile difference; record
`god_protection` and `enabled` from its `.data` section (both `true` today; press **7** once in game
to switch automatic removal off and confirm `Traffic density normal again.`, or record that it was
on). Offline story mode, disposable save. Logs from `log()` appear as
`[console] [vehicle-access] …`; `diagnose()` and the sweep write `[vehicle-access] …` directly.

| Check | How | Expected log lines |
|---|---|---|
| Boot | launch | `live native handler verification: verified=<n>, skipped=<m>` with `n` ≥ 6814 (CL:18 says +14); no native of §1 in the skipped list; `[console] [vehicle-access] ready v0.14.9 …`; `SWEEP integrated v0.3; 7=auto with density; 2=preview; 8=manual` |
| 2 | on foot near traffic | `[vehicle-access] SWEEP PREVIEW BEGIN`, `SWEEP SCAN total=<n> eligible=… removed=…`, then `SWEEP NEAREST NPC VEHICLE <d>m` or `SWEEP NO ELIGIBLE VEHICLE IN RANGE`. **Not** `ARRAY ERROR` / `ARRAY unavailable` (the `buf` copy risk, §2) |
| 4 | README "Reproducing the unlock test" | `UNLOCK BEGIN entering h,b->h false` → `UNLOCK ENTER NULL; …` (retry) or `UNLOCK TARGET distance=<d>m` (d ≤ 4.0) → `UNLOCK SETTER RETURNED; door behavior not yet verified`; door opens without breaking the window (owner-observed) |
| 9 | **inside** a car (on foot uses `GET_CLOSEST_VEHICLE`, L-001) | `Damaged your car \| engine 0.90 \| body 0.85 \| parts <n> \| a tyre is burst` |
| 6 | same car | `Repaired your car \| engine 1.00 \| body 1.00 \| parts 0 \| tyres ok` |
| 7 | toggle on, wait, toggle off | `notice: Traffic suppression and automatic NPC vehicle sweep ON. 7 to restore.`, `TRAFFIC setters returned: general=0 random=0 roads=0 parked=1; …`, `SWEEP AUTO DELETE BEGIN one vehicle` / `SWEEP DELETE CONFIRMED total=<n>`; off: `notice: Traffic density normal again.` |
| 8 | on foot, NPC car 3-45 m | `SWEEP MANUAL DELETE BEGIN`, `SWEEP DELETE BEGIN one vehicle`, `SWEEP DELETE RETURNED; awaiting existence check`, `SWEEP DELETE CONFIRMED total=<n>` (not `DELETE NOT CONFIRMED; stopped`) |
| Console page | F4 → Extensions & Custom Menus → Vanta Console | `[console] first sync ok, json <n> bytes`; page shows the last lines and `-- live, <n> sync(s) --`; no `sync failed` |

Any `TRAFFIC ERROR`, `CLAIM ERROR`, `DELETE ERROR`, `vise.native.call resolve failed`, or an
`on_tick handler stopped` trace is a regression: own task, no retry without a cause.

## 6. Recommendation: **GO** (T-103 with the owner's go-ahead, then T-104)

Nothing we call changes name, hash, RVA, signature or API; the three renamed natives are unused;
`vise.ini` and our scripts are preserved; the backup exists and rollback is a file restore. 0.4.0
is required for `ui_kit`, `_CREATE_PED` and `_CREATE_VEHICLE`.

| Risk | Level | Mitigation |
|---|---|---|
| Aligned `buf` copy alters what `GET_PED_NEARBY_VEHICLES` leaves us | hypothesis | T-104 key 2 first; on failure stop automatic removal (key 7 off) and open a task |
| Our 0.3.2 evidence (L-003…L-014) not valid on 0.4.0 until re-run (D-002) | known | T-104 |
| `vise-manage` leaves `hello.asi`, `vise_trainer.luau`, `natives.example.json` | static | manual step 5 |
| Installed profile differs from the catalog until T-105 | expected | T-105 can run before or after |
| Automatic NPC removal and godmode on at boot contaminate tests | runtime state | record or toggle off at start of T-104 |
| New 0.4.0 natives fault and switch off until restart | upstream-documented | not exercised by T-104 |
| Bundle download | needs owner authorization | step 2 |

Side finding, not in scope: the aligned-copy fix (CL:73) is a documented new cause for the
`GET_SHAPE_TEST_RESULT` crash (L-015, HOLD); a re-run would need its own task and the HOLD rule.
