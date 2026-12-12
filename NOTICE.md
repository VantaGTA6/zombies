# Attribution

## VISE

`data/vise-1.0.2.1.json` is a verbatim copy of the catalog published by the
[VISE](https://github.com/letilav0/VISE) project, distributed under the MIT license:

```
MIT License

Copyright (c) 2026 letilav0
```

The full license text is in `LICENSE-VISE.txt`.

Provenance as declared by VISE itself:

> ragetools/vi-natives (rage.tools/#/gta6/natives) + reditec/SparkIV & reditec/openrage
> + VISE 1.0.2.1 handlers.tsv RVA verification

SHA-256 of the file: `FD1DE2D9742E298B86AFF0492CAF8DBC6498168B0C29307A128148E36FB4FCEF`

## VISE signatures

`data/vise-signatures-1.0.2.1.json` transcribes the per-native signatures published in the
same VISE repository (MIT), at commit `ba663c0`:

- `docs/natives-verified-1.0.2.1.md` (inline verified catalog)
- `docs/re-shards/*-1.0.2.1.md` (per-subsystem disassembly reports)
- `site/data/natives-index.json` (`us` signature, `uc` confidence, `nt` notes)

The transcription keeps only natives that already exist in `data/vise-1.0.2.1.json`, joined
by 64-bit hash. No name, hash, RVA or signature was added, guessed or renamed by this
repository; `tools/validate.py` fails the build if a signature has no backing entry.

SHA-256 of the file: `263020B97906E733B675C6542359EBE0FB027F3B9C5BD3E1BD3EEA7D95EDA137`

## VISE deep-RE entries

`data/vise-discovered-1.0.2.1.json` condenses `docs/re-deep/discovered-unnamed-natives{,-pass2,-pass3}.json`
from the same VISE repository (MIT). All 538 hashes already exist in the catalog; the file adds
arity evidence (`arg_cells`, `abi_sig`, `confidence`) and a few proposed names. Proposed names
are **not** applied to the catalog and are shown as proposals only.

SHA-256 of the file: `21D8A8ED60749828005AD0E831FC54E1313B4008137585B55E3A2599D2762BC0`

## ScriptHook VI NativeDB

`data/xcheck-scripthook-1794606036.json` is adapted from the NativeDB published by
[ScriptHook VI](https://github.com/modpapi/scripthook-vi), specifically
`nativedb/db/1794606036/native_table_full.json`, licensed under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/):

> GTA VI NativeDB from ScriptHook VI, licensed under CC BY 4.0.

**Changes made:** the table was reduced to the hashes present in our catalog, entries were
re-keyed by hash instead of by name, and the per-native `rva`, `params` and `received` fields
were dropped. Fields kept: `args` (argument cells), `ret`, `confidence`, and the native name
for the higher-confidence tiers. The full license text is in `LICENSE-SCRIPTHOOK-VI.txt`.

SHA-256 of the file: `E7A5073574DFEB85B26555964C3778434341F5243EE004AD0BDA0D35EC3911DB`

## Scope

This repository only **organizes and publishes** a catalog of names, hashes, RVAs and
disassembly-derived signatures. It contains no game code, assets, or
protection-circumvention tooling.
