# How to build mods for GTA VI on this rig

Everything a new contributor (human or AI) needs, verified against the local install on
2026-12-12. Original notes describe local files and the
live runtime; examples still require runtime validation.

Build: **1.0.2.1** (Xbox Series). Nothing in this document is valid for another build.

## 1. The stack

| Layer | Version | Where |
|---|---|---|
| Runner (larp) | `1.3.1` stable, `release/v1.3.1`, commit `01a5913403c77f5f86823079791e963f92998daf` | `<LarpRoot>` |
| Script extender | VISE `0.3.2`, ABI `1.1`, Luau `0.748` | `<LarpRoot>\bin` |

Upstream VISE `0.4.0` was released on 2026-12-11 and is **not installed** yet (see
`management/DECISIONS.md` D-002). Every statement below is about 0.3.2 unless it says otherwise.
| Game | `1.0.2.1` | `<GameRoot>` |

larp launches the game; VISE is loaded into it by `xinput1_4.dll` (the proxy). VISE is what
exposes natives to Luau. Updates to larp do **not** touch `bin/`, so VISE and the scripts survive.

## 2. Files that matter

| Path | What it is |
|---|---|
| `<LarpRoot>\bin\scripts\` | **the only watched folder.** A `.luau` here runs. |
| `<LarpRoot>\bin\scripts\lib\` | shared modules, pulled in with `require("name")` |
| `<LarpRoot>\bin\scripts\examples\` | 36 example scripts shipped with VISE 0.3.2 (counted 2026-12-12) |
| `<LarpRoot>\bin\scripts\.data\` | per-script JSON storage (`vise.storage`) |
| `<LarpRoot>\bin\scripts\.disabled\` | scripts parked out of the way (dotfolder is not watched) |
| `<LarpRoot>\bin\vise.ini` | `tick_hz = 60`, `enable_luau_watch = true` |
| `<LarpRoot>\bin\vise.log` | the log. Buffered; follow with `Get-Content -Wait` |
| `<LarpRoot>\bin\profiles\natives.1.0.2.1.json` | the build-specific native map (runtime registration count may differ) |
| `<LarpRoot>\bin\profiles\1.0.2.1.json` | hook capability list for this build |
| `%LOCALAPPDATA%\VISE\custom_menu.json` | where `vise-menu` reads custom pages (F4) |
| `<RepoRoot>\` | our repository: catalog, probes, mods, docs |

## 3. Rules that were learned the hard way

**Only call natives inside `vise.on_tick`.** Never at script top level, never in a UI callback.
Wrap every call in `pcall`; a wrong call raises a catchable error or, worse, faults the game.

**Handles are 16-byte opaque strings, not numbers.** Validate with `vise.native.handle_valid(h)`
and `ENTITY::DOES_ENTITY_EXIST`. Never compare a handle to `0` or the string of 16 NUL bytes as if
that were a reliable emptiness test — use the two checks above.

**A signature is not a promise.** The catalog cannot guarantee a call will not crash; it says nothing
about behaviour. `VEHICLE::GET_CLOSEST_VEHICLE` is signed and returned `null` with a car 2 m away.

**Never invent a signature.** A native name that is not in `profiles/natives.1.0.2.1.json` is not established by that catalog. `PED::GET_VEHICLE_PED_IS_TRYING_TO_ENTER` is not there; calling it with
guessed layouts raised `EXCEPTION_ACCESS_VIOLATION` in the VISE trampoline and froze the game.
The native that does exist is `PED::GET_VEHICLE_PED_IS_ENTERING`.

**`vise.input` cannot swallow keys.** F7/F8 still reach the game. Use top-row digits or
`MenuBridge.bind_key` chords, and expect the game to also see the key unless a menu is open.

**Vehicle health is 0..1 on this build**, getter and setter. `0.6` is fatal and catches fire;
a wounded-but-drivable car is `0.9` engine / `0.85` body. Health setters land one tick late.

**`SET_VEHICLE_NEEDS_TO_BE_HOTWIRED(h, true)` disables the throttle.** Pass `false`.

**Broken-off parts**: only `VEHICLE::SET_VEHICLE_FIXED` reattaches them. Per-part setters cannot.

**Watch out for `MISC::SET_TIME_SCALE(0.0)`** — it locks the time scale. Clamp to `[0.05, 1.0]`.

**Headings and rotations are in radians.** `ENTITY::GET_ENTITY_HEADING`,
`CAMERA::GET_GAMEPLAY_CAM_ROT` — never `math.rad()` their output.

**`buf`/`sbuf` for pointers, `str` for text, `vise.memory.read` to read behind a returned pointer.**
Empty buffers are rejected; `->buf` returns are rejected at signature parse.

**Clean up.** Register `vise.on_unload` and restore anything you changed (time scale, clock,
HUD, cameras, frozen entities, spawned entities). Also listen for `vise.mods.restore_all`.

## 4. The VISE extension natives: resolve at runtime, they are not in the profile

`vise_core.dll` embeds exactly five `VISE::` names:

```
VISE::_SHOW_HINT
VISE::_SET_INTERACTION_PROMPT_TEXT
VISE::_SET_TEXT_LABEL
VISE::_CLEAR_TEXT_LABEL
VISE::_ADD_TEXT_MESSAGE
```

None of them appears in `profiles/natives.1.0.2.1.json`. They resolve through a separate path in
`vise_core`, and their availability depends on the hooks declared in `profiles/1.0.2.1.json`:

```
hud_hint, interaction_text, text_labels, text_messages, script_tick, script_context
```

All six are present on this build, and the boot log reports all five as `ready`. **The upstream cookbook also
documents `VISE::_CREATE_PED`, `VISE::_CREATE_VEHICLE`, `VISE::_LOAD_OUTFIT_COLLECTION` and
`VISE::_SET_TIMECYCLE_VAR_OVERRIDE`, and none of those four names exists in `vise_core.dll 0.3.2`
as installed here.** They were added in VISE `0.4.0` (released 2026-12-11), so they become
available only after the upgrade, and even then must be checked with
`vise.native.resolve("VISE::_CREATE_PED")` in game before use. This is exactly how the `TRYING_TO_ENTER`
crash happened; the upstream docs can run ahead of the installed binary.

## 5. How to make an NPC dealer without a ped-creation native

`PED::CREATE_PED` has no signature in this catalog. Three `_CREATE_PED_*` variants do
(`u32,v3,f32,b,b,b,u64,b,v2,u64,i32->u64`), but which one spawns a usable NPC is unproven, and
the upstream `VISE::_CREATE_PED` is not in the installed DLL.

The dealer can be built with only natives confirmed in the profile:

```lua
local Prompt = require("prompt_helpers")

-- in vise.on_tick
local id = Prompt.at(x, y, z, "E PARA NEGOCIAR")   -- PLAYER::_REGISTER_STANDALONE_INTERACTION
                                                   -- + PLAYER::_GRANT_INTERACTION
                                                   -- + VISE::_SET_INTERACTION_PROMPT_TEXT
if Prompt.pressed(id) then                          -- PLAYER::_GET_HAS_INTERACTION_BEEN_COMPLETED
    -- give the item, take the money
end
Prompt.remove(id)                                   -- PLAYER::_UNREGISTER_STANDALONE_INTERACTION
```

Add the body later, once `VISE::_CREATE_PED` (or a `_CREATE_PED_*` variant) is confirmed. Ship
an interaction that works first; upgrade it to an NPC, never the reverse.

For a real menu, `list_menu_helpers.luau` gives the game's own vertical list (A to pick, B to
close, greyed rows), and `game_ui.luau` wraps notices, hint boxes, prompts, alerts and map POIs.
**Avoid `GameUI.hint` while the player must keep control**: its W/S/E/D footer captured the
keyboard and broke steering on this rig. Use `vise.gameui.notice` or a prompt instead.

## 5b. Key map on the test install

`vise.input` cannot swallow keys, so two scripts sharing a key both fire, and the game may see it too.
Check this table before binding anything, and update it when a binding changes.

| Key | Owner | Action |
|---|---|---|
| F2 | `super_powers.luau` (VISE example) | master toggle |
| SPACE | `super_powers.luau` | super jump / glide |
| NUMPAD5, NUMPAD8 | `super_powers.luau` | dash, blast punch |
| F4 / Insert | `vise-menu` | open the VISE menu |
| F10 | `ui_kit` (VISE 0.4.0) | open the shared Mods page of every `ui_kit` mod |
| 1, 2, 4, 6, 7, 8, 9 (top row) | `vehicle-access.luau` v0.15 | see `mods/vehicle-access/README.md` |
| 3, 0, Shift+3, Shift+0 (top row) | `vanta-fuel.luau` | see `mods/vanta-fuel/README.md` |
| 5, Shift+5 (top row) | `vanta-dealer.luau` (T-602) | place/remove test dealer; TEST cash |
| NUMPAD1, NUMPAD2 | `vanta-crafting.luau` (T-503) | place/remove test workbench; second action |
| NUMPAD3 | `vanta-drops.luau` (T-601) | TEST: start a drop (NumLock on) |
| F6; pad: hold RB + D-pad up | `vanta-inventory` overlay menu (T-403) | open/close the inventory menu |
| F7, F8 | nobody — **do not use** | they reach the game (F8 moves the clock) |

## 6. Debugging

```powershell
# live view of just our mods
Get-Content '<LarpRoot>\bin\vise.log' -Wait -Tail 40 | Select-String 'vehicle-access|dealer'
```

- `vise.log` is buffered; it looks frozen until enough lines accumulate.
- The watcher reloads on **content** change in `scripts/` root. Edits under `scripts/lib/` do not
  trigger a reload of the script that includes them; touch the entry script (bump a version
  string) to force it.
- Script size is capped by `max_source_bytes` (`[luau]` in `vise.ini`). The default is **64 KiB in
  0.3.2** and 256 KiB from 0.4.0 (upstream changelog); it counts bytes on disk, so CR LF line ends
  add a byte per line. Keep entry scripts and modules well under the installed limit.
- The in-game `Vanta Console` page (F4 → Extensions & Custom Menus) works but is a menu with
  scroll, not a terminal. A PowerShell tail is clearer.
- Write files from PowerShell with `New-Object System.Text.UTF8Encoding($false)`. `Set-Content
  -Encoding utf8` writes a BOM, and Luau rejects it at line 1: `Expected identifier ... U+feff`.

## 6b. Offline Luau tests

Pure-Luau code (`mods/lib/vanta_core*`) is tested without the game. Nothing here touches
`<LarpRoot>`.

```powershell
python -I tools/run_luau_tests.py             # every tests/**/*_test.luau; exit 0 = all green
python -I tools/run_luau_tests.py inventory   # only files whose path contains "inventory"
python -I tools/run_luau_tests.py --analyze   # also luau-analyze on vanta_core
```

**Toolchain.** The official `luau-lang/luau` Windows release (MIT), not installed system-wide:
`luau.exe` and `luau-analyze.exe` go in the git-ignored `.runtime/bin/` of the **main worktree**,
which every linked worktree finds by itself (override: `--luau PATH` or the `VANTA_LUAU`
environment variable). Current: release `0.750` (2026-12-11), `luau-windows.zip` 3,267,248 bytes,
sha256 `9b89613725cf6c665020f0bdb3feee5c9dbc7884aec78db92a38b7bc3419dba4` (matches the digest
GitHub publishes for the asset). On a clean machine:

```powershell
gh release download 0.750 --repo luau-lang/luau --pattern luau-windows.zip --dir $env:TEMP\luau-dl
Get-FileHash $env:TEMP\luau-dl\luau-windows.zip -Algorithm SHA256   # compare with the hash above
Expand-Archive $env:TEMP\luau-dl\luau-windows.zip -DestinationPath .runtime\bin   # in the main worktree
```

**How `require` works in game (VISE 0.4.0, `plugins/luau/src/luau_config.cpp`).**
`require("a/b")` loads `<scripts>\lib\a\b.luau`, so subfolders work: at most 4 segments of 1..64
bytes (`[A-Za-z0-9_.-]`, no leading/trailing `.`, no `..`, no Windows device names), 128 bytes in
total, no `\` or `:`. Names are always relative to `lib/`, never to the requiring file, and there is
no `init.luau` lookup. Results are cached per script; circular requires and nesting deeper than 16
are errors. Only the top level of `scripts/` is scanned for entry scripts, so `lib/` files never
run on their own. Each entry script has **its own VM**: two mods that require the same module get
two independent copies, and share state only through `vise.events` (cross-script) or storage.

**How the tests get the same `require`.** The `luau` CLI only accepts `./`, `../` and `@` paths, so
the runner builds a bootstrap per test file that replaces `require` with
`tools/luau/require_shim.luau`, a copy of the VISE rules above serving `mods/lib/**` (as `lib/`)
and `tests/support/**` (helpers such as `testkit`, `vise_mock`, and fixtures). A fresh global
`vise` mock is installed for each file; it has `vise.log` and `vise.storage` only, with the VISE
0.4.0 storage rules (keys 1..128 bytes, 512 nodes, depth 8, 16 KiB strings, 256 keys, 64 KiB per
script). `tests/tooling/require_test.luau` checks the shim itself.

**Writing a test.** `tests/<area>/<name>_test.luau`, UTF-8 without BOM:

```lua
local t = require("testkit")
local items = require("vanta_core/items")
t.test("defines an item", function()
	local reg = items.new()
	t.eq(reg:define({ id = "water", name = "Water", weight = 0.5, max_stack = 5 }), true)
end)
return t.finish()   -- prints VANTA_TEST_RESULT passed=N failed=M; the runner requires it
```

The runner also enforces the contract bytes on `mods/lib` (no BOM, under 256 KiB) and fails if a
`vanta_core` module calls a native (`vise.native`, `native.call`) or `WAIT` (D-003).
`luau-analyze` does not know the VISE require convention, so `--analyze` drops its "require path
must start with a valid prefix" diagnostics and reports the rest.

## 7. Reference links

**Interfaces and APIs**

- VISE — https://github.com/letilav0/VISE
- VISE Luau cookbook — https://github.com/letilav0/VISE/blob/main/docs/luau-cookbook.md
- VISE modding guide (C++20 / full API) — https://github.com/letilav0/VISE/blob/main/docs/modding-guide.md
- VISE modder quickstart — https://github.com/letilav0/VISE/blob/main/docs/modder-quickstart.md
- VISE VS Code types — https://github.com/letilav0/VISE/blob/main/sdk/luau/vise.d.luau
- VISE GameUI framework — https://github.com/letilav0/VISE/blob/main/docs/game-ui-framework.md
- VISE Luau language server — https://marketplace.visualstudio.com/items?itemName=JohnnyMorganz.luau-lsp

**Natives**

- Our catalog (6,829 natives, 2,490 signed) — https://vantagta6.github.io/natives/
- ScriptHook VI — https://github.com/modpapi/scripthook-vi
- gta6.gg native lookup — https://gta6.gg/natives/
- hexm NativeDB — https://hexm.net/gta6-nativedb/
- Lua/Luau reference — https://luau.org/

**Runner**

- larp releases — https://github.com/larpcity/larp/releases

**Neighbouring projects**

- Kali's zombie mod (private team repository; not ours, do not duplicate — D-004)
- VODKA larp fork — https://github.com/skuza-oss/vodka (evaluated and rejected: no
  `vise_core`/Luau support, would drop VISE and all our tooling)
- Veyra-NRVideo — https://github.com/Likely7/Veyra-NRVideo (evaluated and rejected: external
  capture/upscaling pipeline, unrelated to modding)

**Reading for the RPG/survival design** (GTA V era, but the systems map): the well-known
FiveM/QBCore roleplay resource structure, and GTA V's Zombie Apocalypse / Simple Zombies mods as
templates for ped behaviour. Treat older-build APIs as design reference only — nothing from a
GTA V header applies without checking this build's signatures.

## 8. Where our own knowledge lives

| File | Contents |
|---|---|
| `research/RUNTIME-LEDGER.md` | one row per native or behaviour tested in game, with its evidence level |
| `docs/MOD-CONTRACT.md` | what every mod must meet before it is called done |
| `management/` | status, tasks, roadmap, decisions and handoffs (start with `AGENTS.md`) |
| `probes/vehicle-targeting-1.0.2.1.md` | **the experiment log.** Every vehicle-targeting test, its evidence and its limits. Owned by the vehicle workstream; read it before touching targeting |
| `research/survival-systems.md` | what the catalog supports for survival, the build order, and what is blocked |
| `mods/vehicle-access/README.md` | the vehicle mod: keys, what is signed vs measured, known unknowns |
| `probes/README.md` | the probe protocol: one call per run, in-flight record, crash attribution |
| `README.md` | the catalog itself and how to rebuild the site |
| `NOTICE.md` | provenance and licences |
