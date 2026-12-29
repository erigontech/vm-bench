#!/usr/bin/env python3
"""Build docs/index.html from history/*/.
run/history.py <dir> <page> <branch>: the same page for a branch build, e.g. branches/dbg docs/dbg.html dbg."""
import datetime
import csv, json, math, os, re, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
hidden = {"besu", "nimbus"}
# node-tier tests whose block repeats an earlier test's block: every client answers them with a quick VALID, so no mean may use them (BAL-off and BAL-on).
cachedValid = {l for l in (root / "run" / "cached-valid.txt").read_text().split("\n") if l and not l.startswith("#")}
runs = []
# A node-tier peer filled in from another run is comparable with erigon only within PEER_DAYS and on the same fixtures.
PEER_DAYS = float(os.environ.get("VMB_PEER_DAYS", 2))
when = lambda d: datetime.datetime.strptime(d[:15], "%Y-%m-%dT%H%M")
def stale(run, old):
    return when(run["date"]) - when(old["date"]) > datetime.timedelta(days=PEER_DAYS) or run["versions"].get("fixtures") != old["versions"].get("fixtures")
src, page, branch = (root / sys.argv[1], root / sys.argv[2], sys.argv[3]) if len(sys.argv) > 3 else (root / "history", root / "docs" / "index.html", None)
for d in sorted(p for p in src.iterdir() if p.is_dir()):
    run = {"date": d.name, "versions": {}, "calls": {}, "bt": {}, "node": {}, "nodePass": {}, "nodebal": {}, "nodebalPass": {}, "nodeStale": [], "nodebalStale": [], "callsneth": {}, "st": {}, "stArms": [], "callsprof": {}, "sa": {}}
    if (d / "errors.txt").exists():
        run["errors"] = (d / "errors.txt").read_text().split("\n")[:-1]
    for f in d.glob("*.csv"):
        if f.name == "versions.csv":
            run["versions"] = {r[0]: ",".join(r[1:]) for r in csv.reader(open(f)) if r and r[0] not in hidden}  # a build name may contain commas
            if "modes" in run["versions"]:
                run["versions"]["modes"] = "; ".join(m for m in run["versions"]["modes"].split("; ") if m.split(" ")[0] not in hidden)
            continue
        if f.name == "subtests.csv":
            for r in csv.reader(open(f)):  # a sub-test name may contain commas
                file, sub, (arm, gas, ms, twin) = r[0], ",".join(r[1:-4]), r[-4:]
                if not re.fullmatch(r"pr\d+", arm):
                    run["st"].setdefault(file, {}).setdefault(sub, {})[arm] = {"gas": int(gas), "ms": int(ms), "twin": int(twin)}
            continue
        if f.name == "subtest-arms.csv":
            run["stArms"] = [[r[0], ",".join(r[1:])] for r in csv.reader(open(f)) if not re.fullmatch(r"pr\d+", r[0])]  # a label may contain commas
            continue
        if f.name == "blocktest.csv":
            for file, client, gas, ms, twin, *x in csv.reader(open(f)):  # since 2026-12-06: first run, its twin, peak RSS kB
                run["bt"].setdefault(file, {})[client] = {"gas": int(gas), "ms": int(ms), "twin": int(twin)} | (dict(zip(("first", "firstTwin", "rss"), map(int, x))) if x else {})
            continue
        if f.name in ("node.csv", "nodebal.csv"):
            for test, client, mgas in csv.reader(open(f)):
                if client not in hidden:
                    run[f.stem].setdefault(test, {})[client] = float(mgas)
            continue
        if f.name.startswith("sa-"):  # run/stateactor-weekly.sh: sa-<suite>.csv, test,client,Mgas/s
            for test, client, mgas in csv.reader(open(f)):
                run["sa"].setdefault(f.stem[3:], {}).setdefault(test, {})[client] = float(mgas)
            continue
        if f.name in ("pass.csv", "passbal.csv"):
            run["nodePass" if f.name == "pass.csv" else "nodebalPass"] = {client: float(r) for client, r in csv.reader(open(f)) if client not in hidden}
            continue
            continue
        if f.name in ("winrate.csv", "winrate-sepolia.csv", "wins.csv"):
            run[f.stem] = list(csv.reader(open(f)))
            continue
        if f.name == "callsneth.csv":
            for r in csv.reader(open(f)):
                run[f.stem].setdefault(r[0], {})[r[1]] = dict(zip(("rps", "p50", "p99", "err", "gas"), map(float, r[2:])))
            continue
        if f.name == "callsprof.csv":
            run["callsprof"] = {r[0]: {"bucket": r[1], "share": float(r[2]), "frames": r[3]} for r in csv.reader(open(f))}
            continue
        if f.name == "calls.csv":
            for r in csv.reader(open(f)):
                run["calls"].setdefault(r[0], {})[r[1]] = {**dict(zip(("rps", "p50", "p99", "err"), map(float, r[2:6]))), "at": r[6] if len(r) > 6 else "block", **({"gas": int(r[7])} if len(r) > 7 and r[7] else {}), **({"exec": float(r[8]), "over": float(r[9])} if len(r) > 9 and r[8] and r[9] else {})}
            continue
            continue
    # display rule: where a table has both X and X-exec, X-exec (erigon timed without its final flush+commit) is shown as X
    for row in [*run["bt"].values(), *(r for f in run["st"].values() for r in f.values())]:
        for c in [c for c in row if c + "-exec" in row]:
            row[c] = row.pop(c + "-exec")
    label = dict(run["stArms"])
    run["stArms"] = [[a[:-5], label[a[:-5]]] if a.endswith("-exec") and a[:-5] in label else [a, l] for a, l in run["stArms"] if a + "-exec" not in label]
    runs.append(run)
# Scenario blocks per run, before the per-tier pruning below drops older bt data: erigon's geometric mean Mgas/s and erigon / best client,
# both over cells that are not grey (twin under 30% of the run, net at least 100 ms, no setup block: gas at most 1.25e9, as the page's btGrey).
# revme, gevm and erigon-notrie compute no state root, so they are no peers. revm2 joined on 2026-12-04: without it the trend keeps its peers.
def scenario_point(run):
    def mgas(f, c):
        x = run["bt"][f].get(c)
        return x["gas"] / (x["ms"] - x["twin"]) / 1e3 if x and x["ms"] - x["twin"] >= 100 and x["gas"] <= 1.25e9 and (c == "nethermind" or x["twin"] / x["ms"] <= 0.3) else None
    gm = lambda xs: math.exp(sum(map(math.log, xs)) / len(xs))
    files = [f for f in run["bt"] if f.startswith("scenario/")]
    e = {f: mgas(f, "erigon") for f in files}
    if not files or sum(v is not None for v in e.values()) * 2 < len(files):
        return None
    peers = {}
    for c in {c for f in files for c in run["bt"][f]} - {"erigon", "erigon-exec", "erigon-notrie", "erigon-notrie-exec", "gevm", "revme", "revm2"}:
        both = [f for f in files if e[f] and mgas(f, c)]
        if len(both) * 2 >= len(files):
            peers[c] = gm([e[f] for f in both]) / gm([mgas(f, c) for f in both])
    if not peers:
        return None
    best = min(peers, key=peers.get)
    build = run["versions"].get("erigon-evm") or run["versions"].get("erigon", "")
    return {"date": run["date"], "build": build, "blocks": len(files), "mgas": round(gm([v for v in e.values() if v]), 1),
            "ratio": round(peers[best], 3), "best": best}
# a new fixture set starts a new series: only runs on the newest run's fixtures
btSet = lambda r: r["versions"].get("bt-fixtures", "tests-benchmark@v0.0.9")
btRuns = [r for r in runs if r["bt"]]
scenario = list(map(scenario_point, (r for r in btRuns if btSet(r) == btSet(btRuns[-1])))) if btRuns else []
# a trend whose newest run gives no point would show an old number as current
scenario = [p for p in scenario if p] if scenario and scenario[-1] else []
# The page shows one table per tier: the latest dbg build (main + open PRs) unless a later main run exists, else the latest run.
isdbg = lambda r: r["versions"].get("erigon", "").startswith("dbg")
PEERS = {"nethermind", "geth", "revme", "evmone"}
for ks in (("node", "nodePass"), ("nodebal", "nodebalPass"), ("bt",), ("st", "stArms")):
    has = [r for r in runs if r[ks[0]]]
    # a weekly sub-test run has other clients only, so the sub-test table keeps the latest run with an erigon build
    own = [r for r in has if any(a not in PEERS for a, _ in r["stArms"])] if ks[0] == "st" else has
    d = [r for r in own if isdbg(r)]
    keep = d[-1] if d and d[-1] is own[-1] else own[-1] if own else None
    # A nightly run measures erigon only; other clients come from their latest (weekly) run, labelled with its date.
    # A nightly sub-test run measures erigon builds only: keep each other client's column from its latest earlier run.
    if keep and ks[0] == "st":
        for old in reversed(has):
            if old is keep:
                continue
            for arm, label in old["stArms"]:
                if arm in PEERS and arm not in {a for a, _ in keep["stArms"]}:
                    keep["stArms"].append([arm, f"{label} (measured {old['date'][:10]})"])
                    for file, subs in old["st"].items():
                        for sub, row in subs.items():
                            if arm in row and sub in keep["st"].get(file, {}):
                                keep["st"][file][sub][arm] = row[arm]
    # A nightly node-tier run measures erigon only: fill each other client from its latest earlier run.
    if keep and ks[0] in ("node", "nodebal"):
        for old in reversed(has):
            if old is keep:
                continue
            for c in {c for row in old[ks[0]].values() for c in row} - {c for row in keep[ks[0]].values() for c in row}:
                for test, row in old[ks[0]].items():
                    if c in row and test in keep[ks[0]]:
                        keep[ks[0]][test][c] = row[c]
                if c in old[ks[1]]:
                    keep[ks[1]][c] = old[ks[1]][c]
                if stale(keep, old):
                    keep[ks[0] + "Stale"].append(f"{c} {old['date'][:10]}")
                if c in old["versions"] and c not in keep["versions"]:
                    keep["versions"][c] = f"{old['versions'][c]} (measured {old['date'][:10]})"
    for run in has:
        if run is not keep:
            for k in ks:
                run[k] = {}
# Progress trend of the glamsterdam state-actor suites, which run erigon main (the hegota ones run an upstream image): per run, erigon's
# geometric mean Mgas/s and erigon / best client over the tests every client passed.
def sa_point(run, suite):
    v, res = run["versions"], run["sa"][suite]
    build, cs = v.get(f"sa-{suite}-erigon", ""), {c for r in res.values() for c in r}
    both = [r for r in res.values() if len(r) == len(cs)]
    if not build.startswith("main-") or "erigon" not in cs or len(cs) < 2 or not both:
        return None
    gm = {c: math.exp(sum(math.log(r[c]) for r in both) / len(both)) for c in cs}
    best = max(cs - {"erigon"}, key=gm.get)
    tag = re.search(r"-([0-9a-f]{8}-\d{8})-\d+$", v.get(f"sa-{suite}-tests", ""))
    return {"date": run["date"][:10], "new": build[5:], "sa-" + suite: {"mgas": round(gm["erigon"], 1), "ratio": round(gm["erigon"] / gm[best], 3),
            "best": best, "valid": len(both), "noise": None, "fixtures": "state-actor/v4@" + (tag[1] if tag else "unknown")}}
saTrend = {s: [p for r in runs if s in r["sa"] and (p := sa_point(r, s))] for s in ("gl-compute", "gl-stateful")}
# State-actor suites: each suite's latest run only.
for suite in {x for r in runs for x in r["sa"]}:
    for run in [r for r in runs if suite in r["sa"]][:-1]:
        del run["sa"][suite]
for run in runs:
    for k in ("node", "nodebal"):
        run[k + "Cached"] = {t: run[k].pop(t) for t in cachedValid & run[k].keys()}
progress = src / "runs.json"
progress = json.load(open(progress)) if progress.exists() else []
# eth_call fixture -> block, so the page can list the fixtures a node could not run.
callSkip = [l for l in (root / "run" / "calls-skip.txt").read_text().split("\n") if l and not l.startswith("#")]
callFx = {f"{p.parent.name}/{p.stem}": next(iter(json.load(open(p)).values())) for p in root.glob("fixtures/mainnet*/*.json") if f"{p.parent.name}/{p.stem}" not in callSkip}
callFixtures = {f: int(fx["env"]["currentNumber"], 16) for f, fx in callFx.items()}
# The mainnet receipt's gas, for rows measured before calls.csv carried the call's own gas.
callGas = {f: int(fx["_info"]["gasUsed"], 16) for f, fx in callFx.items() if "gasUsed" in fx.get("_info", {})}
html = (root / "run" / "page.html").read_text().replace("/*DATA*/", json.dumps({"runs": runs, "progress": progress, "branch": branch, "callFixtures": callFixtures, "callSkip": len(callSkip), "callGas": callGas, "paused": [l for l in (root / "run" / "paused-sections.txt").read_text().split("\n") if l and not l.startswith("#")] if (root / "run" / "paused-sections.txt").exists() else [], "layoutSensitive": [l for l in (root / "run" / "layout-sensitive.txt").read_text().split("\n") if l and not l.startswith("#")], "gcNoisy": [l for l in (root / "run" / "gc-noisy.txt").read_text().split("\n") if l and not l.startswith("#")], "scenario": scenario, "saTrend": saTrend, "fairness": json.load(open(root / "run" / "fairness.json")), "peerDays": PEER_DAYS, "updated": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M UTC"), "mainSha": next((r["versions"].get("erigon-evm", "")[5:] for r in reversed(runs) if r["versions"].get("erigon-evm", "").startswith("main-")), "")}))
(root / "docs").mkdir(exist_ok=True)
(root / "docs" / ".nojekyll").touch()
page.write_text(html)
(page.parent / "history").mkdir(exist_ok=True)
(page.parent / "history" / "runs.json").write_text(json.dumps(progress))
