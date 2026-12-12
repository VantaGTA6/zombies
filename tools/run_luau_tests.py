"""Run the offline Luau tests. Never touches the game install.

Usage: python -I tools/run_luau_tests.py [--luau PATH] [--analyze] [--verbose] [FILTER ...]

Every tests/**/*_test.luau runs in its own `luau` process, through a generated bootstrap that
gives it the same `require()` the game has (VISE 0.4.0: "a/b" loads lib/a/b.luau, see
tools/luau/require_shim.luau). Module sources:
  * mods/lib/**/*.luau              -> required by their path under lib/ ("vanta_core/items")
  * tests/support/**/*.luau         -> test helpers ("testkit", "vise_mock", stand-ins for VISE
                                       libraries such as "ui_kit"); a name may not collide with
                                       a lib module
Mod entry scripts (mods/<name>/<name>.luau) are not modules: a test runs one with the global
`load_mod_script("<name>")`, which compiles and runs it afresh on every call (a script reload).
A global `vise` mock (tests/support/vise_mock.luau: vise.log and vise.storage only) is installed
before each test file, like the global VISE provides in game.

A test file passes only when its process exits 0 and prints a line
`VANTA_TEST_RESULT passed=N failed=0` with N > 0 (tests/support/testkit.luau prints it).

Contract checks on mods/lib (docs/MOD-CONTRACT.md): UTF-8 without BOM, under the VISE 0.4.0
source limit (256 KiB), and no native calls in the vanta_core modules (decision D-003).

--analyze also runs luau-analyze on the vanta_core modules. luau-analyze does not know the VISE
require() convention, so its "require path must start with a valid prefix" diagnostics are
filtered out; everything else is reported and fails the run.

The `luau` binaries are looked up in this order:
  1. --luau PATH (the luau executable; luau-analyze is expected next to it)
  2. the VANTA_LUAU environment variable (same meaning)
  3. .runtime/bin/ in this worktree
  4. .runtime/bin/ in the main worktree of this repository (shared by every linked worktree)

Exit code: 0 all tests passed, 1 a test or check failed, 2 configuration error.
"""
import argparse
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MODS_DIR = ROOT / "mods"
LIB_DIR = MODS_DIR / "lib"
TESTS_DIR = ROOT / "tests"
SUPPORT_DIR = TESTS_DIR / "support"
SHIM = ROOT / "tools" / "luau" / "require_shim.luau"
ENV_VAR = "VANTA_LUAU"
EXE = ".exe" if os.name == "nt" else ""
MAX_SOURCE_BYTES = 256 * 1024  # VISE 0.4.0 default max_source_bytes (luau_config.hpp)
CORE_PREFIX = "vanta_core"
NATIVE_PATTERN = re.compile(r"\bvise\s*\.\s*native\b|\bnative\s*\.\s*call\b|\bWAIT\s*\(")
RESULT_PATTERN = re.compile(r"^VANTA_TEST_RESULT passed=(\d+) failed=(\d+)\s*$", re.M)
# luau-analyze cannot resolve VISE-style names ("vanta_core/items"); these lines are expected.
REQUIRE_NOISE = ("require path must start with a valid prefix", "Unknown require: unsupported path")
TIMEOUT_S = 60


class ConfigError(Exception):
    pass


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


def find_luau(cli_path):
    """Return (luau, luau_analyze_or_None, label). The label names the source, not the path."""
    candidates = []
    if cli_path is not None:
        candidates.append((Path(cli_path), "--luau"))
    elif os.environ.get(ENV_VAR):
        candidates.append((Path(os.environ[ENV_VAR]), ENV_VAR))
    else:
        candidates.append((ROOT / ".runtime" / "bin" / ("luau" + EXE), "this worktree"))
        main = main_worktree()
        if main is not None and main.resolve() != ROOT.resolve():
            candidates.append((main / ".runtime" / "bin" / ("luau" + EXE), "main worktree"))
    for path, label in candidates:
        if path.is_file():
            analyze = path.with_name("luau-analyze" + EXE)
            return path, (analyze if analyze.is_file() else None), label
    raise ConfigError(
        "luau not found (tried: %s). See docs/MODDING-NOTES.md, 'Offline Luau tests'."
        % ", ".join(label for _, label in candidates)
    )


def read_source(path):
    """Return (text, problems) for a Luau file, applying the mod contract's byte rules."""
    data = path.read_bytes()
    problems = []
    if data.startswith(b"\xef\xbb\xbf"):
        problems.append("starts with a UTF-8 BOM")
    if len(data) > MAX_SOURCE_BYTES:
        problems.append("is %d bytes, over the %d-byte source limit" % (len(data), MAX_SOURCE_BYTES))
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as e:
        problems.append("is not valid UTF-8 (%s)" % e.reason)
        text = data.decode("utf-8", errors="replace")
    return text, problems


def rel(path):
    return path.relative_to(ROOT).as_posix()


def module_name(path, base):
    return path.relative_to(base).with_suffix("").as_posix()


def collect_modules():
    """Map require name -> (path, chunk name, source); list of contract problems."""
    modules, problems = {}, []
    for path in sorted(LIB_DIR.rglob("*.luau")):
        name = module_name(path, LIB_DIR)
        text, issues = read_source(path)
        problems += ["%s %s" % (rel(path), i) for i in issues]
        if name.split("/")[0].startswith(CORE_PREFIX):
            for lineno, line in enumerate(text.splitlines(), 1):
                code = line.split("--", 1)[0]
                if NATIVE_PATTERN.search(code):
                    problems.append("%s:%d calls a native or yields (D-003: vanta_core has no native calls)"
                                    % (rel(path), lineno))
        modules[name] = (path, "@lib/%s.luau" % name, text)
    if SUPPORT_DIR.is_dir():
        for path in sorted(SUPPORT_DIR.rglob("*.luau")):
            name = module_name(path, SUPPORT_DIR)
            if name in modules:
                problems.append("%s collides with lib module %r" % (rel(path), name))
                continue
            text, issues = read_source(path)
            problems += ["%s %s" % (rel(path), i) for i in issues]
            modules[name] = (path, "@" + rel(path), text)
    return modules, problems


def collect_scripts():
    """Map mod name -> (path, chunk name, source) for mods/<name>/<name>.luau; contract problems."""
    scripts, problems = {}, []
    for folder in sorted(p for p in MODS_DIR.iterdir() if p.is_dir() and p.name != "lib"):
        path = folder / (folder.name + ".luau")
        if not path.is_file():
            continue
        text, issues = read_source(path)
        problems += ["%s %s" % (rel(path), i) for i in issues]
        scripts[folder.name] = (path, "@scripts/%s.luau" % folder.name, text)
    return scripts, problems


def long_string(text):
    """Luau long-string literal holding text verbatim (the leading newline is dropped by Luau)."""
    level = 0
    while ("]" + "=" * level + "]") in text:
        level += 1
    eq = "=" * level
    return "[%s[\n%s]%s]" % (eq, text, eq)


def bootstrap(modules, scripts, test_path, test_text, shim_text):
    parts = []
    for table, entries in (("__VANTA_SOURCES", modules), ("__VANTA_SCRIPTS", scripts)):
        parts.append("local %s = {" % table)
        for name in sorted(entries):
            _, chunk, text = entries[name]
            parts.append("\t[ %s ] = { chunk = %s, src = %s }," % (
                long_string(name), long_string(chunk), long_string(text)))
        parts.append("}")
    parts.append("local __VANTA_TEST = { chunk = %s, src = %s }" % (
        long_string("@" + rel(test_path)), long_string(test_text)))
    parts.append("local __vanta_shim = (function()\n%s\nend)()" % shim_text)
    parts.append("__vanta_shim.install(__VANTA_SOURCES)")
    parts.append("load_mod_script = __vanta_shim.script_loader(__VANTA_SCRIPTS)")
    parts.append('if __VANTA_SOURCES["vise_mock"] then vise = require("vise_mock").new() end')
    parts.append("return __vanta_shim.run_test(__VANTA_TEST)")
    return "\n".join(parts) + "\n"


def run_test(luau, modules, scripts, shim_text, test_path, workdir, verbose):
    text, problems = read_source(test_path)
    if problems:
        return False, "%s %s" % (rel(test_path), "; ".join(problems))
    boot = Path(workdir) / (test_path.stem + "_bootstrap.luau")
    boot.write_text(bootstrap(modules, scripts, test_path, text, shim_text), encoding="utf-8", newline="\n")
    try:
        proc = subprocess.run([str(luau), str(boot)], capture_output=True, text=True,
                              encoding="utf-8", errors="replace", timeout=TIMEOUT_S, cwd=workdir)
    except subprocess.TimeoutExpired:
        return False, "%s timed out after %d s" % (rel(test_path), TIMEOUT_S)
    output = (proc.stdout or "") + (proc.stderr or "")
    found = RESULT_PATTERN.findall(proc.stdout or "")
    passed, failed = (int(found[-1][0]), int(found[-1][1])) if found else (0, 0)
    ok = proc.returncode == 0 and bool(found) and failed == 0 and passed > 0
    if verbose or not ok:
        sys.stdout.write(output if output.endswith("\n") or not output else output + "\n")
    summary = "%s: %s (passed=%d failed=%d exit=%d)" % (
        rel(test_path), "ok" if ok else "FAIL", passed, failed, proc.returncode)
    if not found and proc.returncode == 0:
        summary += " - no VANTA_TEST_RESULT line (did the file call testkit.finish()?)"
    return ok, summary


def analyze(analyze_exe, modules):
    files = [str(p) for name, (p, _, _) in sorted(modules.items()) if name.split("/")[0].startswith(CORE_PREFIX)]
    if not files:
        return True, []
    proc = subprocess.run([str(analyze_exe), "--formatter=plain"] + files, capture_output=True, text=True,
                          encoding="utf-8", errors="replace", timeout=TIMEOUT_S, cwd=str(ROOT))
    lines = [l for l in ((proc.stdout or "") + (proc.stderr or "")).splitlines() if l.strip()]
    root = str(ROOT).replace("\\", "/") + "/"
    kept = [l.replace("\\", "/").replace(root, "") for l in lines if not any(n in l for n in REQUIRE_NOISE)]
    return not kept, kept


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    ap.add_argument("--luau", help="path to the luau executable")
    ap.add_argument("--analyze", action="store_true", help="also run luau-analyze on vanta_core")
    ap.add_argument("--verbose", action="store_true", help="print the output of passing tests too")
    ap.add_argument("filters", nargs="*", help="only run test files whose path contains one of these")
    args = ap.parse_args(argv)

    try:
        luau, analyze_exe, label = find_luau(args.luau)
    except ConfigError as e:
        print("config error: %s" % e)
        return 2
    print("luau: found in %s" % label)

    modules, problems = collect_modules()
    scripts, script_problems = collect_scripts()
    problems += script_problems
    for p in problems:
        print("contract: %s" % p)
    shim_text, shim_problems = read_source(SHIM)
    if shim_problems:
        print("config error: %s %s" % (rel(SHIM), "; ".join(shim_problems)))
        return 2

    tests = sorted(TESTS_DIR.rglob("*_test.luau")) if TESTS_DIR.is_dir() else []
    if args.filters:
        tests = [t for t in tests if any(f in rel(t) for f in args.filters)]
    if not tests:
        print("no test files found under tests/ (pattern *_test.luau)")
        return 1

    failures = len(problems)
    with tempfile.TemporaryDirectory(prefix="vanta-luau-") as workdir:
        for test in tests:
            ok, summary = run_test(luau, modules, scripts, shim_text, test, workdir, args.verbose)
            print(summary)
            failures += 0 if ok else 1

    if args.analyze:
        if analyze_exe is None:
            print("analyze: luau-analyze not found next to luau")
            failures += 1
        else:
            ok, lines = analyze(analyze_exe, modules)
            for line in lines:
                print("analyze: %s" % line)
            print("analyze: %s" % ("ok" if ok else "%d diagnostic(s)" % len(lines)))
            failures += 0 if ok else 1

    print("RESULT: %s (%d test file(s), %d failure(s))" % ("ok" if failures == 0 else "FAIL", len(tests), failures))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
