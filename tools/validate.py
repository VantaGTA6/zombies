"""Check catalog invariants and provenance.

Usage: python -I tools/validate.py
"""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data" / "vise-1.0.2.1.json"
SIGS = ROOT / "data" / "vise-signatures-1.0.2.1.json"
XCHK = ROOT / "data" / "xcheck-scripthook-1794606036.json"
DISC = ROOT / "data" / "vise-discovered-1.0.2.1.json"
GEN = ROOT / "docs" / "data.js"

# sha256 of each vendored file, recorded in NOTICE.md
EXPECTED = "FD1DE2D9742E298B86AFF0492CAF8DBC6498168B0C29307A128148E36FB4FCEF"
EXPECTED_SIGS = "263020B97906E733B675C6542359EBE0FB027F3B9C5BD3E1BD3EEA7D95EDA137"
EXPECTED_XCHK = "E7A5073574DFEB85B26555964C3778434341F5243EE004AD0BDA0D35EC3911DB"
EXPECTED_DISC = "21D8A8ED60749828005AD0E831FC54E1313B4008137585B55E3A2599D2762BC0"


def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def check_digest(path, expected):
    digest = hashlib.sha256(path.read_bytes()).hexdigest().upper()
    if digest != expected:
        fail("%s sha256 differs from the recorded value: %s" % (path.name, digest))
    return digest


def main():
    got = check_digest(DATA, EXPECTED)

    doc = json.loads(DATA.read_bytes().decode("utf-8-sig"))
    natives = doc["natives"]
    names = {n["name"] for n in natives}
    hashes = {n["hash"] for n in natives}
    if len(names) != len(natives):
        fail("duplicate names")
    if len(hashes) != len(natives):
        fail("duplicate hashes")
    if len({n["rva"] for n in natives}) != len(natives):
        fail("duplicate RVA (handlers must be unique)")

    # signatures: subset of the catalog, never invented
    sig_digest = check_digest(SIGS, EXPECTED_SIGS)
    sig_doc = json.loads(SIGS.read_bytes().decode("utf-8-sig"))
    sigs = {}
    for s in sig_doc["signatures"]:
        if s["hash"] not in hashes:
            fail("signature for hash outside the catalog: " + s["hash"])
        if not (s.get("sig") or s.get("compact")):
            fail("signature entry with no sig/compact: " + s["hash"])
        if s["hash"] in sigs:
            fail("duplicate signature hash: " + s["hash"])
        sigs[s["hash"]] = s

    # cross-check: same build, one entry per catalog hash
    xchk_digest = check_digest(XCHK, EXPECTED_XCHK)
    xchk_doc = json.loads(XCHK.read_bytes().decode("utf-8-sig"))
    xchk = {}
    for e in xchk_doc["entries"]:
        if e["hash"] not in hashes:
            fail("xcheck for hash outside the catalog: " + e["hash"])
        xchk[e["hash"]] = e
    if len(xchk) != len(xchk_doc["entries"]):
        fail("duplicate hashes in xcheck")

    # discoveries: catalog entries with extra evidence, not new natives
    disc_digest = check_digest(DISC, EXPECTED_DISC)
    disc_doc = json.loads(DISC.read_bytes().decode("utf-8-sig"))
    disc = {}
    for d in disc_doc["natives"]:
        if d["hash"] not in hashes:
            fail("discovery outside the catalog: " + d["hash"])
        disc[d["hash"]] = d

    # generated file must match the sources exactly
    if not GEN.exists():
        fail("docs/data.js missing, run tools/build.py")
    gen = GEN.read_text(encoding="utf-8")
    if "window.VANTA_DATA" not in gen:
        fail("docs/data.js has an unexpected format")
    emb = json.loads(gen[len("window.VANTA_DATA = "):].rstrip().rstrip(";"))
    if len(emb["natives"]) != len(natives):
        fail("docs/data.js out of sync: run tools/build.py")
    if {n["name"] for n in emb["natives"]} != names:
        fail("docs/data.js out of sync: run tools/build.py")

    name_to_hash = {n["name"]: n["hash"] for n in natives}
    with_sig = 0
    for n in emb["natives"]:
        h = name_to_hash[n["name"]]
        if "sig" in n or "sigc" in n:
            with_sig += 1
            s = sigs.get(h)
            if s is None:
                fail("invented signature in docs/data.js for " + n["name"])
            if n.get("sig", "") != s.get("sig", ""):
                fail("signature mismatch in docs/data.js for " + n["name"])
            if n.get("sigc", "") != s.get("compact", ""):
                fail("compact signature mismatch in docs/data.js for " + n["name"])
        elif h in sigs:
            fail("signature dropped in docs/data.js for " + n["name"])
        if "x" in n and h not in xchk:
            fail("invented cross-check for " + n["name"])
        if "ev" in n and h not in disc:
            fail("invented discovery evidence for " + n["name"])

    print("ok: %d natives, %d unique hashes" % (len(natives), len(hashes)))
    print("ok: %d signatures, %d cross-check entries, %d discoveries" % (len(sigs), len(xchk), len(disc)))
    print("ok: docs/data.js in sync (%d natives with signature)" % with_sig)
    print("ok: provenance matches (" + got[:12] + ".. / " + sig_digest[:12] + ".. / " + xchk_digest[:12] + ".. / " + disc_digest[:12] + "..)")


if __name__ == "__main__":
    main()
