# Native probes

Some natives in the catalog have a name and a hash, but **nobody has confirmed how they behave**:
no signature from VISE, no `verified-*` tier from ScriptHook VI, no deep-RE evidence. Calling one
of those blind is how a mod takes the game down.

This folder turns that into a controlled experiment.

## What is here

| File | Purpose |
|---|---|
| `probe_list.json` | 110 candidate natives nobody validated, split into tiers |
| `probe.luau` | VISE script that calls one probe per keypress and records the outcome |

Tier A (21 natives) declares zero argument cells in ScriptHook VI, so the call needs no argument
setup: it is the safest way to start. Tier B (89) needs a hand-written argument layout and is
deliberately **not** in the script yet.

## Why one call per run

A wrong native usually raises a catchable error, but a badly typed argument can take the whole
game down. So the script writes the native it is about to call to disk **before** the call, and
removes the record afterwards:

```
call starts  -> storage["inflight"] = { name, hash, sig }
call returns -> remove("inflight"), store the result
game dies    -> "inflight" is still there on the next launch
```

On the next launch the script finds the leftover record and marks that native as `crashed`. A
hard crash becomes a data point instead of an unexplained freeze.

## Running it

> **Before the next run:** `probe.luau` still binds **F7/F8**. Those keys are not swallowed by
> `vise.input` and also reach the game (F8 moved the clock, ledger row L-101). Rebind them to free
> keys from the key map in `docs/MODDING-NOTES.md` first (task T-203). Only the runtime owner runs
> probes (`management/STATUS.md`), and `research/RUNTIME-LEDGER.md` must be checked so no native is
> probed twice.

1. Copy `probe.luau` into the VISE `scripts/` folder.
2. Load a save in story mode and wait for the world to settle.
3. Press the run key once. Watch what happens to the game.
4. Press the run key again for the next native, or the report key to dump everything collected so far.
5. Copy `vise.log` and `.data/probe.json` right away (the log is overwritten at the next launch)
   and record each result in the ledger.

Results land in `<scripts_dir>/.data/probe.json`. Progress survives hot reload.

## Reading the results

| Status | Meaning |
|---|---|
| `ok` | The call returned with the declared signature |
| `error` | VISE rejected the call: signature mismatch, unresolved native or fault containment |
| `crashed` | The game died during the call |

Both `error` and `crashed` are useful: they tell us the declared signature is wrong. The next step
is to narrow the arity by trying a neighbouring shape (`->`, `->i32`, `i32->`, `h->`) and seeing
which one stops erroring.

## Where this leads

Probes exist to unblock the systems on the roadmap (`management/ROADMAP.md`), in priority order:
pickups and item natives for loot and inventory, then ped creation for an NPC dealer. Pick the next
probe from the system that needs it, not from the list order.

A zombie mod is **not** a goal here: another team member already maintains one, with its own test
bench, and it must not be duplicated (`management/DECISIONS.md` D-004).

## Rules

- Never call a native that is already `verified-*` here. It wastes a launch and proves nothing.
- Test in story mode, offline, on a throwaway save.
- One variable per launch: if you change two natives and the game dies, you learned nothing.
- Add what you find to `probe_list.json` so the next person starts further ahead.
