#!/usr/bin/env python3
# history-selftest.py: run/history.py on throwaway histories. A node-tier peer filled in from another run is stale past
# VMB_PEER_DAYS (default 2) or on other fixtures, and a same-run peer never is. A BAL-on test of run/cached-valid.txt leaves
# nodebal, so no mean uses it, and keeps every client's number in nodebalCached.
import json, subprocess, sys, tempfile
from pathlib import Path

T = "benchmark/compute/instruction/test_x.py::test_x[fork_Osaka-benchmark-gas-value_150M]"


def page(runs, key="runs"):
    with tempfile.TemporaryDirectory() as d:
        for date, files in runs:
            (Path(d) / date).mkdir()
            for name, text in files.items():
                (Path(d) / date / name).write_text(text)
        subprocess.run([sys.executable, Path(__file__).with_name("history.py"), d, f"{d}/page.html", "selftest"], check=True)
        html = Path(d, "page.html").read_text()
        return json.loads(html[html.index("const data = ") + 13:].split(";\n", 1)[0])[key]


def stale(runs):
    runs = page([(date, {"versions.csv": f"fixtures,{fixtures}\n", "node.csv": "".join(f"{T},{c},100\n" for c in clients)}) for date, fixtures, clients in runs])
    return next(r for r in reversed(runs) if r["node"])["nodeStale"]


fx, peers = "tests-benchmark@v0.0.9", ["reth", "nethermind", "geth"]
got = sorted(stale([("2026-11-21T0122", fx, peers), ("2026-11-26T2305", fx, ["erigon"])]))
assert got == ["geth 2026-11-21", "nethermind 2026-11-21", "reth 2026-11-21"], got
assert stale([("2026-11-24T2306", fx, peers), ("2026-11-26T2305", fx, ["erigon"])]) == []
assert stale([("2026-11-26T2300", "tests-benchmark@v0.1.0", peers), ("2026-11-26T2305", fx, ["erigon"])]) != []
assert stale([("2026-11-26T2305", fx, ["erigon"] + peers)]) == []

cv = next(l for l in Path(__file__).with_name("cached-valid.txt").read_text().split("\n") if l and not l.startswith("#"))
bal = "".join(f"{t},{c},100\n" for t in (T, cv) for c in ("erigon", "reth"))
r = next(r for r in page([("2026-11-27T0100", {"versions.csv": f"fixtures,{fx}\n", "nodebal.csv": bal})]) if r["nodebal"])
assert list(r["nodebal"]) == [T] and r["nodebalCached"] == {cv: {"erigon": 100.0, "reth": 100.0}}, r
# A weekly sub-test run (other clients only) newer than the nightly keeps the nightly's erigon builds, with the peers filled in.
S = "scenario/test_x.py::test_x"
st = lambda arms: {"subtest-arms.csv": "".join(f"{a},{a} 1\n" for a in arms), "subtests.csv": "".join(f"{S},a,{a},100,50,10\n" for a in arms)}
r = next(r for r in page([("2026-11-27T2324", st(["main", "dbg"])), ("2026-11-28T0948", st(["geth", "nethermind"]))]) if r["st"])
assert [a for a, _ in r["stArms"]] == ["main", "dbg", "geth", "nethermind"] and sorted(r["st"][S]["a"]) == ["dbg", "geth", "main", "nethermind"], r
# A versions.csv value with a comma (an older build name) keeps the whole value.
r = page([("2026-12-06T2356", {"versions.csv": "revm2-build,nightly build, target-cpu=znver4\n", "node.csv": f"{T},erigon,100\n"})])[0]
assert r["versions"]["revm2-build"] == "nightly build, target-cpu=znver4", r["versions"]
# The state-actor trend keeps every weekly main run, uses only tests every client passed, and leaves out a non-main build.
sa = lambda build, e: {"versions.csv": f"sa-gl-compute-erigon,{build}\nsa-gl-compute-tests,x; fixtures a-1730ac30-20261221-184511\n", "sa-gl-compute.csv": f"a,erigon,{e}\na,reth,100\nb,erigon,9\n"}
got = page([("2026-12-27T0459", sa("main-aaa", 100)), ("2027-01-03T0459", sa("main-bbb", 200)), ("2027-01-10T0459", sa("dbg-ccc", 300))], "saTrend")["gl-compute"]
assert [(p["date"], p["new"], p["sa-gl-compute"]["mgas"], p["sa-gl-compute"]["ratio"], p["sa-gl-compute"]["valid"]) for p in got] == [("2026-12-27", "aaa", 100, 1, 1), ("2027-01-03", "bbb", 200, 2, 1)], got
assert got[0]["sa-gl-compute"]["fixtures"] == "state-actor/v4@1730ac30-20261221", got
print("history-selftest OK")
