# Zombies (VISE)

An open-world zombie survival mod written as a VISE Luau script. It aims for a DayZ-like sandbox: no traffic, no police and no story, just the city and the dead.

**Community:** join the Vanta Discord at https://discord.gg/kn4qXazS9N

## What it does

- **Population:** every ambient person near the player becomes a zombie. Traffic, police, the wanted level and pedestrian scenarios (benches, phones, dog walks) are switched off.
- **States:** each zombie is in one of seven states: idle, wander, roam, investigate, search, alert or chase.
  - Calm zombies wander, or roam toward points 50 to 120 m away.
  - Zombies that hear something go to it and search the area.
  - Zombies that see the player get alert, then chase.
  - A chaser that loses sight of the player for 10 s goes to the last place it saw them.
- **Noise:** gunshots, explosions, sprinting, running, melee and cars draw zombies from different distances. They hear farther at night.
- **Sight:** a 120° view cone, shorter at night.
- **Spawn director:** keeps about 35 zombies within 100 m of the player (30% more at night). Zombies left more than 110 m behind are moved to spots 55 to 105 m away that the player can't see, preferring spots ahead of the player.
- **Fighting:** hunters use the game's own melee (they need to be mission entities with the right combat flags). The screen shakes when the player is hit, and horde music plays during fights.
- **Menu:** all controls are on a "Zombies" page in VISE's trainer menu: F4 > Extensions & Custom Menus > Zombies. The mod has no hotkeys of its own.

`zombie-lab.luau` is a separate test bench. It grabs one person and puts it in front of the player so you can try walks and orders on it. Run only one of the two scripts at a time.

## Requirements

- A VIctory build with [VISE](https://github.com/letilav0/VISE) (the script extender) installed.
- VISE's menu bridge, `scripts\lib\menu_bridge.luau`, which ships with VISE.
- `zombies.luau` is larger than VISE's default 64 KiB script limit. Put the `vise.ini` from this repository next to the game executable (or add its `[luau]` key to your own) and restart the game.
- Optional: a character data mod that swaps the street population for the game's zombie characters. Without it, the zombies look like ordinary people. Game files are not included here.

## Install

1. Copy `zombies.luau` into the game's `scripts\` folder (next to VISE). VISE reloads it whenever the file changes.
2. In game, open F4 > Extensions & Custom Menus > Zombies and turn it on.

`vise.log` lines starting with `[zombies]` show what the mod is doing. Every 10 s it logs how many zombies are in each state and what the director did.

## Known issues

- Calm zombies still walk like pedestrians, at normal speed and along sidewalk routes. The game doesn't keep the move-speed override.
- Horde music starts, but no working stop event has been found yet. Switch music off in the menu if it bothers you.
- Parked empty cars stay in the world.
- Some natives in VISE's index have guessed signatures, and calling them can hang or crash the game even inside `pcall`. The mod only uses natives that have been tried in game.

## Survival systems (Vanta)

The rest of this repository is the survival layer built around the zombie mode, as separate VISE
Luau scripts that share one item and inventory core:

| Path | What |
|---|---|
| `mods/lib/vanta_core*` | pure-Luau items, inventory, events and persistence (no natives) |
| `mods/vanta-inventory/` | inventory owner, loot containers, inventory page |
| `mods/vanta-survival/` | hunger, thirst and consumable effects |
| `mods/vanta-fuel/` | fuel, refuel and engine wear |
| `mods/vanta-crafting/` | recipes at a workbench |
| `mods/vanta-dealer/` | NPC dealers trading for cash |
| `mods/vanta-drops/` | timed supply drops |
| `mods/vehicle-access/` | unlock, condition and traffic tools |
| `probes/` | runtime-owner probes for unproven natives |
| `tests/` | offline Luau tests: `python -I tools/run_luau_tests.py` |
| `data/` | snapshot of the native catalog from the team's natives repository, for evidence lookups |

In-game evidence for every native and behaviour the mods rely on is in
[`research/RUNTIME-LEDGER.md`](research/RUNTIME-LEDGER.md); how the stack works is in
[`docs/MODDING-NOTES.md`](docs/MODDING-NOTES.md), and the minimum rules for a mod are in
[`docs/MOD-CONTRACT.md`](docs/MOD-CONTRACT.md).

## Evidence levels

Every claim about a native or a behaviour carries one of these levels:

| Level | Meaning |
|---|---|
| `catalogued` | a name/hash in the catalog, nothing more |
| `static` | signature or behaviour inferred from disassembly or docs |
| `hypothesis` | an experiment is designed but has not run |
| `runtime-confirmed` | observed in game, with a log excerpt; scope = the tested scenario only |
| `failure-reproduced` | a failure or crash observed and recorded |
| `done` | meets the acceptance criteria of its task, including regression checks |

A native that returned without error has not been shown to work.

## License

[MIT](LICENSE). Third-party catalog data keeps its own terms: see [`NOTICE.md`](NOTICE.md).
