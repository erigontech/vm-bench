#!/usr/bin/env python3
"""Journal tier fields of one erigon main build, computed only from history/<stamp>/*.csv.
run/journal_tiers.py <stamp|main-sha>   print {"evm": {...}, "node": {...}, "nodebal": {...}} as JSON
run/journal_tiers.py --check            recompute the history/runs.json entries listed in CHECK and assert they match

A stamp stands for the erigon main sha in its versions.csv. Every history dir measuring that sha is read in stamp order,
and per tier and client the latest dir wins, as history.py fills a node tier's peers.
evm: blocktest.csv, instruction and scenario files, cells not grey (page.html btGrey). mgas = erigon's geometric mean Mgas/s,
  valid = erigon's cells, ratio = per-file geometric mean erigon/peer on cells both ran, peers geth, nethermind, evmone
  (trie-yes) with at least half of the files; best = the peer with the lowest ratio.
node, nodebal: node.csv, nodebal.csv. mgas = erigon's geometric mean over all its tests, valid = erigon's tests.
  ratio = the page's hero ratio: tests outside precompile and run/cached-valid.txt that every client valid on at least half
  of the tests ran, erigon's geometric mean / the peer's; best = the peer with the lowest ratio.
noise is null: no CSV holds a per-night noise; the old 0.8 / 0.9 / 0.3 were fixed figures.
A tier with no CSV for the build has every number null and a "reason".
"""
import csv, json, math, re, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
hist = root / "history"
hidden = {"besu", "nimbus", "ethrex"}
cachedValid = {l for l in (root / "run" / "cached-valid.txt").read_text().split("\n") if l and not l.startswith("#")}
NOISE = "no CSV holds a per-night noise"
gm = lambda xs: math.exp(sum(map(math.log, xs)) / len(xs))
# entries reproduced exactly; node ratios before the 11-29 cached-VALID rule for BAL-off used every test, so they are left out
CHECK = {"0ae25bfbda": {"evm": ("mgas", "ratio", "best", "valid"), "node": ("mgas", "valid"), "nodebal": ("mgas", "ratio", "best", "valid")},
         "2ae54a108a": {"evm": ("mgas", "ratio", "best", "valid"), "node": ("mgas", "valid"), "nodebal": ("mgas", "valid")}}


def versions(d):
    f = d / "versions.csv"
    return {r[0]: r[1] for r in csv.reader(open(f)) if len(r) > 1} if f.exists() else {}


def build_dirs(arg):
    if (hist / arg).is_dir():
        v = versions(hist / arg)
        sha = next((x[5:] for x in (v.get("erigon-evm", ""), v.get("erigon", "")) if x.startswith("main-")), None)
        if not sha:
            sys.exit(f"{arg}: no erigon main build in versions.csv")
        arg = sha
    sha = arg[:9]
    return sha, [d for d in sorted(hist.iterdir()) if d.is_dir() and any(versions(d).get(k, "").startswith("main-" + sha) for k in ("erigon-evm", "erigon"))]


def empty(reason):
    return {"mgas": None, "ratio": None, "best": None, "valid": None, "noise": None, "reason": reason}


def evm(dirs):
    f = next((d / "blocktest.csv" for d in reversed(dirs) if (d / "blocktest.csv").exists()), None)
    if not f:
        return empty("no blocktest.csv for this build")
    bt = {}
    for file, c, gas, ms, twin, *_ in csv.reader(open(f)):
        bt.setdefault(file, {})[c] = (int(gas), int(ms), int(twin))
    files = [x for x in bt if not x.startswith(("precompile/", "contract/"))]
    ok = lambda x, c: c in bt[x] and (lambda g, ms, tw: not ((c != "nethermind" and tw / ms > 0.3) or ms - tw < 100 or g > 1.25e9))(*bt[x][c])
    mg = lambda x, c: bt[x][c][0] / (bt[x][c][1] - bt[x][c][2]) / 1e3
    mine = [x for x in files if ok(x, "erigon")]
    if not mine:
        return empty(f"no valid erigon cell in {f.parent.name}/blocktest.csv")
    ratios = {c: gm([mg(x, "erigon") / mg(x, c) for x in mine if ok(x, c)]) for c in ("geth", "nethermind", "evmone")
              if sum(ok(x, c) for x in files) * 2 >= len(files)}
    best = min(ratios, key=ratios.get) if ratios else None
    return {"mgas": round(gm([mg(x, "erigon") for x in mine]), 1), "ratio": round(ratios[best], 3) if best else None, "best": best,
            "valid": len(mine), "noise": None, "reason": NOISE + ("" if best else "; no peer with half of the files valid")}


def node(dirs, name):
    res = {}
    for d in dirs:
        if (d / name).exists():
            run = {}
            for test, c, v in csv.reader(open(d / name)):
                if c not in hidden:
                    run.setdefault(c, {})[test] = float(v)
            res.update(run)
    e = {t: v for t, v in res.pop("erigon", {}).items() if v > 0}
    if not e:
        return empty(f"no erigon row in {name} for this build")
    tests = [t for t in e if t not in cachedValid]
    hc = [c for c in res if sum(res[c].get(t, 0) > 0 for t in tests) * 2 >= len(tests)]
    hero = [t for t in tests if (re.search(r"compute/([^/]+)/", t) or [0, ""])[1] != "precompile" and all(res[c].get(t, 0) > 0 for c in hc)]
    ratios = {c: gm([e[t] for t in hero]) / gm([res[c][t] for t in hero]) for c in hc} if hero else {}
    best = min(ratios, key=ratios.get) if ratios else None
    return {"mgas": round(gm(list(e.values())), 1), "ratio": round(ratios[best], 3) if best else None, "best": best,
            "valid": len(e), "noise": None, "reason": NOISE + ("" if best else "; no peer measured")}


def tiers(arg):
    sha, dirs = build_dirs(arg)
    if not dirs:
        sys.exit(f"no history dir measures main-{sha}")
    return {"evm": evm(dirs), "node": node(dirs, "node.csv"), "nodebal": node(dirs, "nodebal.csv")}


if sys.argv[1:] == ["--check"]:
    journal = json.load(open(hist / "runs.json"))
    for sha, want in CHECK.items():
        entry, got = next(e for e in journal if e["new"].startswith(sha) and not e.get("dbg")), tiers(sha)
        for tier, keys in want.items():
            for k in keys:
                assert got[tier][k] == entry[tier][k], (sha, tier, k, got[tier][k], entry[tier][k])
    print("journal_tiers check OK")
elif len(sys.argv) == 2:
    print(json.dumps(tiers(sys.argv[1]), indent=1))
else:
    sys.exit(__doc__)
