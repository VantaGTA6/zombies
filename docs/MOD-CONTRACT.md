# Mod contract

Minimum a Vanta mod must meet before it is called done. A prototype may skip items, but its README
says which ones.

## Layout

```
mods/<mod-name>/
  <mod-name>.luau     entry script (deployed to <LarpRoot>\bin\scripts\)
  README.md           see the template below
mods/lib/<module>.luau  shared modules (deployed to scripts\lib\)
```

## Code rules

1. Natives only inside `vise.on_tick`, each call in `pcall` (or a wrapper that does it).
2. Every native used exists in the installed profile, or is a documented `VISE::` extension that
   the installed VISE version reports as ready. Each one has a row in
   `research/RUNTIME-LEDGER.md` or is listed as unvalidated in the README.
3. Handles are opaque: validate with `vise.native.handle_valid` and `ENTITY::DOES_ENTITY_EXIST`.
4. A setter is reported as effective only after a deferred read-back or a visible check.
5. Configuration in one table at the top or in `vise.storage`; defaults are safe (risky features OFF).
6. Input: keys listed in the README and checked against the key map in `docs/MODDING-NOTES.md`; no
   F-keys (they reach the game); no UI that captures input while the player must keep control.
7. Lifecycle: `vise.on_unload` and `vise.mods.restore_all` restore everything changed (time scale,
   density, spawned or frozen entities, HUD, cameras, overrides).
8. Logs: one prefix per mod (`[mod-name]`), a `ready vX.Y.Z` line on load, and one line per state
   change, so a test can be proven from `vise.log`.
9. Ownership logic (inventory, money, parts) lives in `vanta_core` without native calls (D-003).
10. Files are UTF-8 without BOM and under the installed VISE source-size limit.
11. Original code. Third-party code only with a compatible licence and attribution in `NOTICE.md`.

## README template

```markdown
# <Mod name>  — v<version>

**Status:** prototype | in validation | done   ·   **Target:** build 1.0.2.1, VISE <version>

## What it does
## Keys and settings
## Natives used
| Native | Signature | Ledger row | Level |
## Requirements and conflicts
(other mods, shared keys, controllers that must not run together)
## How to test
(save type, steps, expected log lines)
## Known limits and unknowns
## Provenance and licence
```

## Definition of done

- Acceptance criteria of the task met, with evidence in the ledger.
- Regression: the previous behaviours of the mod still pass.
- README, ledger and task entry updated; handoff written.
- Reviewed by the Manager (`luau-reviewer` subagent plus a human-readable diff).
