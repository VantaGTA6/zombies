"""Validate the catalog and generate docs/data.js.

Usage: python -I tools/build.py
"""
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data" / "vise-1.0.2.1.json"
SIGS = ROOT / "data" / "vise-signatures-1.0.2.1.json"
XCHK = ROOT / "data" / "xcheck-scripthook-1794606036.json"
DISC = ROOT / "data" / "vise-discovered-1.0.2.1.json"
OUT = ROOT / "docs" / "data.js"

NAME_RE = re.compile(r"^[A-Z][A-Z0-9_]*::[A-Z0-9_]+$")
HASH_RE = re.compile(r"^0x[0-9A-F]{16}$")
RVA_RE = re.compile(r"^0x[0-9A-F]{6,8}$")


def fail(msg):
    print("ERRO: " + msg)
    sys.exit(1)


def load_json(path):
    return json.loads(path.read_bytes().decode("utf-8-sig"))


def load_catalog():
    doc = load_json(DATA)
    if doc.get("schema") != "vise.native_map.v1":
        fail("unexpected schema: " + str(doc.get("schema")))
    natives = doc.get("natives") or []
    if not natives:
        fail("empty catalog")
    names, hashes = set(), set()
    for i, n in enumerate(natives):
        if set(n) != {"hash", "name", "rva"}:
            fail("entry %d has unexpected fields" % i)
        if not NAME_RE.match(n["name"]):
            fail("invalid name: " + n["name"])
        if not HASH_RE.match(n["hash"]):
            fail("invalid hash: " + n["hash"])
        if not RVA_RE.match(n["rva"]):
            fail("invalid rva: " + n["rva"])
        if n["name"] in names or n["hash"] in hashes:
            fail("duplicate name or hash: " + n["name"])
        names.add(n["name"])
        hashes.add(n["hash"])
    return doc, natives


def load_signatures(catalog_hashes):
    raw = SIGS.read_bytes()
    doc = json.loads(raw.decode("utf-8-sig"))
    if doc.get("schema") != "vanta.native-signatures.v1":
        fail("unexpected signatures schema: " + str(doc.get("schema")))
    out = {}
    for s in doc.get("signatures") or []:
        h = s["hash"].upper()
        if h not in catalog_hashes:
            fail("signature for unknown hash: " + h)
        if not (s.get("sig") or s.get("compact")):
            fail("signature entry without sig or compact: " + h)
        out[h] = s
    return out, hashlib.sha256(raw).hexdigest().upper()[:16]


def load_xcheck(catalog_hashes):
    raw = XCHK.read_bytes()
    doc = json.loads(raw.decode("utf-8-sig"))
    if doc.get("schema") != "vanta.native-xcheck.v1":
        fail("unexpected xcheck schema: " + str(doc.get("schema")))
    out = {}
    for e in doc.get("entries") or []:
        h = e["hash"].upper()
        if h not in catalog_hashes:
            fail("xcheck for unknown hash: " + h)
        out[h] = e
    if len(out) != len(doc.get("entries") or []):
        fail("duplicate hashes in xcheck")
    return out, hashlib.sha256(raw).hexdigest().upper()[:16]


def load_discovered(catalog_hashes):
    raw = DISC.read_bytes()
    doc = json.loads(raw.decode("utf-8-sig"))
    if doc.get("schema") != "vanta.discovered-natives.v1":
        fail("unexpected discovered schema: " + str(doc.get("schema")))
    out = {}
    for d in doc.get("natives") or []:
        h = d["hash"].upper()
        if h not in catalog_hashes:
            fail("discovery outside the catalog: " + h)
        out[h] = d
    return out, hashlib.sha256(raw).hexdigest().upper()[:16]


def cells(sig):
    """Cell count a logical signature occupies, for cross-checking."""
    if not sig or "(" not in sig:
        return None
    inside = sig[sig.find("(") + 1:sig.rfind(")")]
    n = 0
    for arg in [a.strip() for a in inside.split(",") if a.strip()]:
        t = arg.replace("*", "").split()[0].lower()
        n += 3 if t in ("vector3", "v3", "float3") else 1
    return n


def main():
    doc, natives = load_catalog()
    hashes = {n["hash"].upper() for n in natives}
    sigs, sig_digest = load_signatures(hashes)
    xc, xc_digest = load_xcheck(hashes)
    disc, disc_digest = load_discovered(hashes)

    payload = []
    agree = differ = 0
    for n in sorted(natives, key=lambda x: x["name"]):
        h = n["hash"].upper()
        item = {"name": n["name"], "hash": n["hash"], "rva": n["rva"]}

        s = sigs.get(h)
        if s:
            if s.get("sig"):
                item["sig"] = s["sig"]
            if s.get("compact"):
                item["sigc"] = s["compact"]
            if s.get("source"):
                item["sigsrc"] = s["source"]
            if s.get("confidence"):
                item["sigconf"] = s["confidence"]

        d = disc.get(h)
        if d:
            ev = {"c": d.get("confidence") or "", "a": d.get("arg_cells"), "r": d.get("return_cells")}
            if d.get("sig"):
                ev["s"] = d["sig"]
            alt = (d.get("name") or "").split("::")[-1]
            if alt and alt != n["name"].split("::")[-1]:
                ev["n"] = d["name"]
            item["ev"] = ev

        x = xc.get(h)
        if x:
            xr = {"a": x.get("args"), "c": x.get("conf") or ""}
            if x.get("alias"):
                xr["n"] = x["alias"]
            item["x"] = xr
            if "sig" in item:
                c = cells(item["sig"])
                if c is not None and x.get("args") is not None:
                    if c == x["args"]:
                        agree += 1
                    else:
                        differ += 1

        payload.append(item)

    body = {
        "build": doc["build"],
        "source": doc.get("source", ""),
        "sigsha": sig_digest,
        "xsha": xc_digest,
        "dsha": disc_digest,
        "natives": payload,
    }
    txt = "window.VANTA_DATA = " + json.dumps(body, ensure_ascii=False, separators=(",", ":")) + ";\n"
    OUT.write_text(txt, encoding="utf-8")

    ns = {n["name"].split("::")[0] for n in natives}
    with_sig = sum(1 for p in payload if "sig" in p or "sigc" in p)
    print("build %s | %d natives | %d namespaces" % (doc["build"], len(natives), len(ns)))
    print("catalog sha256: " + hashlib.sha256(DATA.read_bytes()).hexdigest().upper())
    print("signatures: %d | xcheck: %d | discoveries: %d" % (len(sigs), len(xc), len(disc)))
    print("natives with signature: %d/%d (%.1f%%)" % (with_sig, len(natives), 100.0 * with_sig / len(natives)))
    if agree + differ:
        print("cross-check: %d agree / %d differ (%.1f%% cell agreement)" % (agree, differ, 100.0 * agree / (agree + differ)))
    print("generated: docs/data.js (%.1f KB)" % (OUT.stat().st_size / 1024))


if __name__ == "__main__":
    main()
