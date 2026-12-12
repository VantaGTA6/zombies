# Vanta Natives

GTA VI native catalog (Xbox Series build `1.0.2.1`) for mod development.

**6,829 natives** with a canonical name, a 64-bit hash and a handler RVA as published by VISE.
**2,490 (36.5%) carry a disassembly-derived signature**, and every entry is cross-checked
against an independent NativeDB for the same executable.

> On our test install (VISE 0.3.2), VISE's live handler check verified 6,814 handlers and
> skipped 15 at boot; it registered 6,819 natives. Treat the remaining entries as catalogued only.
> Behaviour observed in game is recorded in [`research/RUNTIME-LEDGER.md`](research/RUNTIME-LEDGER.md);
> contributors start at [`AGENTS.md`](AGENTS.md).

**Browsable site:** https://vantagta6.github.io/natives/

> **Signature status:** 2,490 of 6,829 natives have a signature transcribed from VISE's
> handler analysis. The other 4,339 are callable by name and hash, but their arity and
> types are still unknown. The catalog never invents a signature: an entry is either
> backed by a source file in `data/` or shown as `not documented`.

## Contents

| Path | Description |
|---|---|
| `data/vise-1.0.2.1.json` | catalog vendored from VISE (MIT), verbatim |
| `data/vise-signatures-1.0.2.1.json` | signatures transcribed from VISE disassembly docs |
| `data/vise-discovered-1.0.2.1.json` | 538 deep-RE entries: extra arity evidence and proposed names |
| `data/xcheck-scripthook-1794606036.json` | independent NativeDB (ScriptHook VI, CC BY 4.0), same build |
| `schema/catalog.schema.json` | JSON Schema for the catalog |
| `docs/` | static browsable site (search, namespace filter, signature view) |
| `probes/` | 110 unvalidated natives plus a crash-attributing probe script |
| `tools/build.py` | validates the data, joins every source by hash, generates `docs/data.js` |
| `tools/validate.py` | checks invariants, provenance and that nothing was invented |

## Usage

```
python -I tools/build.py       # validate and regenerate docs/data.js
python -I tools/validate.py    # check invariants
```

Open `docs/index.html` in a browser. No server required.

## Calling a native

With the VISE runtime loaded, in Luau:

```lua
-- name -> hash -> handler, resolved at runtime
local ped = PLAYER.PLAYER_PED_ID()
local coords = ENTITY.GET_ENTITY_COORDS(ped, true)
```

When a signature is listed, it was derived from the handler disassembly, for example:

```
PAD::ENABLE_CONTROL_ACTION   (int p0, Hash p1, BOOL p2) -> void
```

These are inferred from instruction usage, not from an official header. Treat them as a
strong starting point and confirm behaviour in game. When no signature is listed, start
from the self-explanatory names and validate before relying on a call.

## Independent checks

Every entry carries a second opinion from [ScriptHook VI](https://github.com/modpapi/scripthook-vi),
an independent NativeDB for the same executable (PE timestamp `1794606036`). Its `args` value
counts argument **VM cells**, so a `Vector3` counts as three; the site converts the signature
to cells and reports whether the two agree.

Where both sources describe the same native, **68.5% agree on the cell count** (721 of 1,053).
Disagreements are shown on the site instead of being hidden.

## Known limits

- **Partial signatures.** 4,339 natives still have no documented signature.
- **Signatures are inferred.** They come from disassembly evidence; the confidence field
  says how strong that evidence is (`verified-high`, `corroborated`, `...-medium`, `...-low`).
- **Sources disagree sometimes.** When VISE and ScriptHook VI differ, both readings are shown
  and neither is silently preferred.
- **Names are a community catalog**, not symbols shipped by Rockstar.
- **Build-specific.** Hashes and RVAs belong to build `1.0.2.1`; other builds need a resync.

## Provenance and license

The catalog, the signatures and the deep-RE entries come from
[VISE](https://github.com/letilav0/VISE) (MIT). The cross-check data comes from
[ScriptHook VI](https://github.com/modpapi/scripthook-vi) (CC BY 4.0). See `NOTICE.md`.
No leaked build, proprietary dump or protection-circumvention material was used to produce
this repository.

The code in this repository is MIT (see `LICENSE`).