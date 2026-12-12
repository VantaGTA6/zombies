"""Compare this repository with the local test install. Read-only.

Usage: python -I tools/runtime_check.py [--config PATH] [--verbose]

What is compared (versioned, no private data): tools/runtime-map.json
Where the install is (private, never committed): a local config with one key, "larp_root".
It is looked up in this order, and the first one found is used:
  1. --config PATH
  2. the VANTA_RUNTIME_CONFIG environment variable (path to the file)
  3. tools/runtime.local.json in this worktree
  4. tools/runtime.local.json in the main worktree of this repository (shared by every linked
     worktree, so new worktrees need no copy)

Reports versions, native-profile match, drift of mapped files (sha256), Luau hygiene (BOM, size
limit), the runtime owner recorded in the live STATUS.md, the whitelisted keys of persisted .data files and the boot summary of vise.log. It prints
no paths of the install and no setting it was not told to look at. It never writes anything.

Exit code: 0 clean, 1 findings, 2 configuration error.
"""
import argparse
import configparser
import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAP_FILE = ROOT / "tools" / "runtime-map.json"
LOCAL_NAME = Path("tools") / "runtime.local.json"
CATALOG = ROOT / "data" / "vise-1.0.2.1.json"
PROFILE = Path("bin") / "profiles" / "natives.1.0.2.1.json"
ENV_VAR = "VANTA_RUNTIME_CONFIG"

# Default Luau source-size limit, from the VISE changelog (0.4.0 raised it).
DEFAULT_LIMIT_PRE_040 = 64 * 1024
DEFAULT_LIMIT_040 = 256 * 1024
# vise.ini keys worth showing; everything else stays unprinted.
INI_KEYS = ("tick_hz", "enable_luau_watch", "max_source_bytes", "max_scripts")
BOOT_PATTERNS = (
    "live native handler verification",
    "live native discovery complete",
    "native registry attached",
    "plugin directory load complete",
)


class ConfigError(Exception):
    pass


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def read_text(path):
    with open(path, "rb") as f:
        return f.read().decode("utf-8-sig", errors="replace")


def load_json(path, what):
    try:
        return json.loads(read_text(path))
    except OSError as e:
        raise ConfigError("%s cannot be read (%s)" % (what, e.strerror or e.__class__.__name__))
    except ValueError as e:
        raise ConfigError("%s is not valid JSON (%s)" % (what, e))


def version_tuple(text):
    m = re.match(r"(\d+)\.(\d+)\.(\d+)", text if isinstance(text, str) else "")
    return tuple(int(x) for x in m.groups()) if m else None


def main_worktree():
    """Root of the main worktree, found through git's shared directory; None if unknown."""
    try:
        out = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, timeout=10, check=True,
        ).stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return None
    common = Path(out)
    return common.parent if common.name == ".git" else None


def runtime_owner():
    """Holder of the runtime-owner role in the live STATUS.md (main worktree), or None."""
    main = main_worktree()
    for base, where in ((main, "main worktree"), (ROOT, "this worktree")):
        if base is None:
            continue
        status = base / "management" / "STATUS.md"
        try:
            for line in read_text(status).splitlines():
                cells = [c.strip() for c in line.strip().strip("|").split("|")]
                if len(cells) >= 2 and cells[0].replace("*", "").strip().lower() == "runtime owner":
                    return cells[1].replace("*", "").strip()[:120], where
        except OSError:
            continue
    return None, None


def find_local_config(cli_path):
    """Return (path, label). The label says where it came from without printing the path."""
    if cli_path is not None:
        return cli_path, "--config"
    env = os.environ.get(ENV_VAR)
    if env:
        return Path(env), ENV_VAR
    here = ROOT / LOCAL_NAME
    if here.exists():
        return here, "this worktree"
    main = main_worktree()
    if main is not None and (main / LOCAL_NAME).exists():
        return main / LOCAL_NAME, "main worktree"
    raise ConfigError(
        "no local config found. Copy tools/runtime.local.example.json to tools/runtime.local.json "
        "in the main worktree (or set %s) and set larp_root" % ENV_VAR
    )


def load_config(cli_path):
    path, label = find_local_config(cli_path)
    if not path.exists():
        raise ConfigError("local config from %s does not exist" % label)
    cfg = load_json(path, "local config (%s)" % label)
    if not isinstance(cfg, dict):
        raise ConfigError("local config must be a JSON object")
    root = cfg.get("larp_root")
    if not isinstance(root, str) or not root.strip():
        raise ConfigError("local config needs a non-empty string \"larp_root\"")
    larp = Path(root)
    if not (larp / "bin").is_dir():
        raise ConfigError("larp_root has no bin/ folder")
    return larp, label


def load_map():
    m = load_json(MAP_FILE, "tools/runtime-map.json")
    if not isinstance(m, dict):
        raise ConfigError("tools/runtime-map.json must be a JSON object")
    deploy = m.get("deploy", [])
    if not isinstance(deploy, list):
        raise ConfigError("runtime-map: \"deploy\" must be a list")
    for i, e in enumerate(deploy):
        if not (isinstance(e, dict) and isinstance(e.get("repo"), str) and isinstance(e.get("install"), str)):
            raise ConfigError("runtime-map: deploy[%d] needs string \"repo\" and \"install\"" % i)
        for key in ("repo", "install"):
            p = Path(e[key])
            if p.is_absolute() or ".." in p.parts:
                raise ConfigError("runtime-map: deploy[%d].%s must be a relative path inside its root" % (i, key))
    watch = m.get("watch_data", {})
    if not (isinstance(watch, dict) and all(isinstance(v, list) for v in watch.values())):
        raise ConfigError("runtime-map: \"watch_data\" must map file names to key lists")
    prefixes = m.get("log_prefixes", [])
    if not (isinstance(prefixes, list) and all(isinstance(p, str) for p in prefixes)):
        raise ConfigError("runtime-map: \"log_prefixes\" must be a list of strings")
    return deploy, watch, prefixes


def check(larp, label, deploy, watch, prefixes, verbose):
    findings = []
    bin_dir = larp / "bin"
    print("== config: local config from %s; install found" % label)
    holder, where = runtime_owner()
    print("== runtime owner (live STATUS.md, %s): %s" % (where or "not found", holder or "unknown"))
    if holder is None:
        findings.append("runtime owner not found in management/STATUS.md")

    print("== versions")
    try:
        lines = read_text(larp / "BUILD.txt").splitlines()
        print("runner   : " + (lines[0].strip()[:80] if lines else "?"))
        for line in lines:
            if line.startswith("Commit:"):
                print("commit   : " + line.split(":", 1)[1].strip()[:40])
    except OSError:
        findings.append("BUILD.txt missing or unreadable")
    vise_version = None
    try:
        b = json.loads(read_text(bin_dir / "vise-bundle.json"))
        vise_version = b.get("version") if isinstance(b, dict) else None
        if isinstance(b, dict):
            print("VISE     : %s  abi %s  target build %s" % (vise_version, b.get("abi"), b.get("target_build")))
        else:
            findings.append("vise-bundle.json has an unexpected format")
    except OSError:
        findings.append("vise-bundle.json missing or unreadable")
    except ValueError:
        findings.append("vise-bundle.json is not valid JSON")

    limit = None
    ini_path = bin_dir / "vise.ini"
    if ini_path.exists():
        ini = configparser.ConfigParser(strict=False)
        try:
            ini.read_string(read_text(ini_path))
            shown = []
            for section in ini.sections():
                for key in INI_KEYS:
                    if ini.has_option(section, key):
                        shown.append("%s.%s=%s" % (section, key, ini.get(section, key)))
                if ini.has_option(section, "max_source_bytes") and section in ("luau", "vise"):
                    limit = int(ini.get(section, "max_source_bytes"))
            print("vise.ini : " + (", ".join(shown) or "(no watched keys)"))
        except (configparser.Error, ValueError):
            findings.append("vise.ini could not be parsed")
    if limit is None:
        vt = version_tuple(vise_version)
        limit = DEFAULT_LIMIT_040 if vt and vt >= (0, 4, 0) else DEFAULT_LIMIT_PRE_040
        print("limit    : %d bytes (default for VISE %s)" % (limit, vise_version))
    else:
        print("limit    : %d bytes (vise.ini)" % limit)

    print("== native profile")
    try:
        same = sha256(larp / PROFILE) == sha256(CATALOG)
        print("installed profile %s data/vise-1.0.2.1.json" % ("matches" if same else "DIFFERS FROM"))
        if not same:
            findings.append("native profile differs from the catalog (resync needed)")
    except OSError:
        findings.append("installed native profile missing or unreadable")

    print("== mapped files")
    mapped = set()
    for entry in deploy:
        repo_file = ROOT / entry["repo"]
        inst_file = larp / entry["install"]
        mapped.add(os.path.normcase(str(inst_file.resolve())))
        try:
            if not repo_file.exists():
                state = "REPO MISSING"
            elif not inst_file.exists():
                state = "NOT INSTALLED"
            elif sha256(repo_file) == sha256(inst_file):
                state = "in sync"
            else:
                newer = "install newer" if inst_file.stat().st_mtime > repo_file.stat().st_mtime else "repo newer"
                state = "DRIFT (%s)" % newer
        except OSError:
            state = "UNREADABLE"
        print("%-20s %s" % (state, entry["repo"]))
        if state != "in sync":
            findings.append("%s: %s" % (entry["repo"], state))
        if repo_file.suffix == ".luau" and repo_file.exists():
            raw = repo_file.read_bytes()
            if raw.startswith(b"\xef\xbb\xbf"):
                findings.append("%s starts with a UTF-8 BOM" % entry["repo"])
            if len(raw) > limit:
                findings.append("%s is %d bytes, over the %d-byte limit" % (entry["repo"], len(raw), limit))
            elif len(raw) > limit * 0.8:
                print("%-20s warning: %d bytes, over 80%% of the limit" % ("", len(raw)))

    scripts = bin_dir / "scripts"
    others = [f for f in sorted(list(scripts.glob("*.luau")) + list((scripts / "lib").glob("*.luau")))
              if os.path.normcase(str(f.resolve())) not in mapped]
    print("== active scripts not mapped by the repository: %d%s" % (len(others), "" if verbose else " (--verbose lists names)"))
    if verbose:
        for f in others:
            print("  " + f.relative_to(bin_dir).as_posix())

    print("== persisted .data (watched keys only)")
    for name, keys in watch.items():
        p = scripts / ".data" / name
        if not p.exists():
            print("  %s: (absent)" % name)
            continue
        try:
            data = json.loads(read_text(p))
        except (OSError, ValueError):
            print("  %s: (unreadable or not JSON)" % name)
            continue
        if not isinstance(data, dict):
            print("  %s: (unexpected format)" % name)
            continue
        print("  %s: %s" % (name, ", ".join("%s=%s" % (k, json.dumps(data.get(k))) for k in keys)))

    print("== vise.log (current session only; overwritten at each launch)")
    log = bin_dir / "vise.log"
    try:
        print("  last write: " + datetime.fromtimestamp(log.stat().st_mtime).isoformat(sep=" ", timespec="seconds"))
        for line in read_text(log).splitlines():
            if any(p in line for p in BOOT_PATTERNS) or (" ready v" in line and any(p in line for p in prefixes)):
                print("  " + line.strip()[:160])
    except OSError:
        print("  (absent or unreadable)")

    print("== result")
    for f in findings:
        print("FINDING: " + f)
    if not findings:
        print("clean")
    return 1 if findings else 0


def main():
    ap = argparse.ArgumentParser(description="Compare this repository with the local test install (read-only).")
    ap.add_argument("--config", type=Path, default=None, help="path to the local config (overrides the lookup)")
    ap.add_argument("--verbose", action="store_true", help="also list unmapped script names")
    args = ap.parse_args()
    try:
        deploy, watch, prefixes = load_map()
        larp, label = load_config(args.config)
    except ConfigError as e:
        print("CONFIG ERROR: %s" % e)
        return 2
    return check(larp, label, deploy, watch, prefixes, args.verbose)


if __name__ == "__main__":
    sys.exit(main())
