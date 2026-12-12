"""Back up the VISE part of the local test install. Reads the install, never writes to it.

Usage: python -I tools/runtime_backup.py [--config PATH] [--dest DIR] [--dry-run]

The install is located exactly like tools/runtime_check.py does it (--config, the
VANTA_RUNTIME_CONFIG environment variable, tools/runtime.local.json in this worktree, then in the
main worktree). The copy goes to <main worktree>/.runtime/backups/<YYYYmmdd-HHMMSS>/ (git-ignored),
so it survives the removal of a linked worktree; --dest overrides the parent folder.

What is copied (paths relative to <LarpRoot>): everything a VISE install or upgrade writes or
reads as user state, and nothing of the runner or the game.

  bin/scripts/**                       our scripts, VISE libs and examples, .data/, .disabled/
  bin/vise.ini                         VISE config
  bin/plugins/**                       VISE plugins (*.asi) and their configs (*.ini, *.json)
  bin/profiles/**                      native map and hook profile
  bin/xinput1_4.dll, bin/vise_core.dll, bin/vise-bundle.json, bin/.vise-install-manifest.json,
  bin/xinput1_4.dll.pre-vise.bak (if present)
  bin/tools/vise-manage.*              VISE management tools shipped in the bundle
  bin/mods/**                          loose-file override folder prepared by the installer
  bin/vise.log                         last session's log (overwritten at the next launch)
  %LOCALAPPDATA%/VISE/custom_menu*.json  vise-menu custom pages written by menu_bridge

The backup folder holds the files under the same relative paths plus MANIFEST.json (relative
path, size, sha256 of each file). Every copy is re-hashed after writing. No install path is
printed or stored.

Exit code: 0 backup complete and verified, 1 a file failed to copy or verify, 2 configuration error.
"""
import argparse
import hashlib
import importlib.util
import json
import os
import shutil
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Recursive folders under <LarpRoot>.
TREES = ("bin/scripts", "bin/plugins", "bin/profiles", "bin/mods")
# Single files under <LarpRoot>; missing ones are reported, not fatal.
FILES = (
    "bin/vise.ini",
    "bin/xinput1_4.dll",
    "bin/vise_core.dll",
    "bin/vise-bundle.json",
    "bin/.vise-install-manifest.json",
    "bin/vise.log",
)
OPTIONAL_FILES = ("bin/xinput1_4.dll.pre-vise.bak",)
GLOBS = (("bin/tools", "vise-manage.*"),)
# vise-menu custom pages, outside the install, stored under this prefix in the backup.
LOCALAPPDATA_PREFIX = "localappdata/VISE"
LOCALAPPDATA_GLOB = "custom_menu*.json"


def load_runtime_check():
    """Import tools/runtime_check.py by path (python -I does not put tools/ on sys.path)."""
    spec = importlib.util.spec_from_file_location("runtime_check", ROOT / "tools" / "runtime_check.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def collect(larp):
    """Return [(relative name in backup, source path)] and a list of missing required names."""
    items, missing = [], []
    for tree in TREES:
        base = larp / tree
        if not base.is_dir():
            missing.append(tree + "/")
            continue
        for p in sorted(base.rglob("*")):
            if p.is_file():
                items.append((p.relative_to(larp).as_posix(), p))
    for name in FILES:
        p = larp / name
        if p.is_file():
            items.append((name, p))
        else:
            missing.append(name)
    for name in OPTIONAL_FILES:
        p = larp / name
        if p.is_file():
            items.append((name, p))
    for folder, pattern in GLOBS:
        for p in sorted((larp / folder).glob(pattern)):
            if p.is_file():
                items.append((p.relative_to(larp).as_posix(), p))
    local = os.environ.get("LOCALAPPDATA")
    if local:
        for p in sorted((Path(local) / "VISE").glob(LOCALAPPDATA_GLOB)):
            if p.is_file():
                items.append((LOCALAPPDATA_PREFIX + "/" + p.name, p))
    return items, missing


def is_inside(child, parent):
    try:
        child.resolve().relative_to(parent.resolve())
        return True
    except ValueError:
        return False


def main():
    ap = argparse.ArgumentParser(description="Back up the VISE part of the test install (read-only on the install).")
    ap.add_argument("--config", type=Path, default=None, help="path to the local config (overrides the lookup)")
    ap.add_argument("--dest", type=Path, default=None,
                    help="parent folder for the timestamped backup (default: <main worktree>/.runtime/backups)")
    ap.add_argument("--dry-run", action="store_true", help="list what would be copied, copy nothing")
    args = ap.parse_args()

    rc = load_runtime_check()
    try:
        larp, label = rc.load_config(args.config)
    except rc.ConfigError as e:
        print("CONFIG ERROR: %s" % e)
        return 2

    if args.dest is not None:
        parent = args.dest
    else:
        main_root = rc.main_worktree() or ROOT
        parent = main_root / ".runtime" / "backups"
    if is_inside(parent, larp):
        print("CONFIG ERROR: the backup destination is inside the install; refusing to write there")
        return 2

    items, missing = collect(larp)
    total = sum(p.stat().st_size for _, p in items)
    print("== config: local config from %s; install found" % label)
    print("== %d file(s), %d bytes to copy" % (len(items), total))
    for name in missing:
        print("MISSING: " + name)
    if args.dry_run:
        for name, p in items:
            print("  %10d %s" % (p.stat().st_size, name))
        return 0

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    dest = parent / stamp
    if dest.exists():
        print("CONFIG ERROR: backup folder %s already exists" % stamp)
        return 2
    dest.mkdir(parents=True)

    entries, failures = [], []
    for name, src in items:
        target = dest / name
        target.parent.mkdir(parents=True, exist_ok=True)
        try:
            before = sha256(src)
            shutil.copy2(src, target)  # reads src only
            after = sha256(target)
        except OSError as e:
            failures.append("%s: %s" % (name, e.strerror or e.__class__.__name__))
            continue
        if before != after:
            failures.append("%s: hash mismatch after copy" % name)
        entries.append({"path": name, "size": target.stat().st_size, "sha256": after})

    vise_version = None
    try:
        vise_version = json.loads((larp / "bin" / "vise-bundle.json").read_text(encoding="utf-8-sig")).get("version")
    except (OSError, ValueError, AttributeError):
        pass
    manifest = {
        "schema": "vanta.runtime_backup.v1",
        "created_local": stamp,
        "created_utc": datetime.now(timezone.utc).isoformat(timespec="seconds"),
        "vise_version": vise_version,
        "file_count": len(entries),
        "total_bytes": sum(e["size"] for e in entries),
        "missing": missing,
        "failures": failures,
        "files": entries,
    }
    (dest / "MANIFEST.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    where = "<main worktree>/.runtime/backups/" if args.dest is None else "<--dest>/"
    print("== backup: %s%s (VISE %s)" % (where, stamp, vise_version))
    print("== copied %d file(s), %d bytes, every copy re-hashed" % (manifest["file_count"], manifest["total_bytes"]))
    for f in failures:
        print("FAILED: " + f)
    print("== result: " + ("verified" if not failures else "INCOMPLETE"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
