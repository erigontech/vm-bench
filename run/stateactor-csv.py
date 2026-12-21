#!/usr/bin/env python3
# stateactor-csv.py DIR CLIENT...: newPayload Mgas/s of the "test" step per test and client from DIR/res-p{1,2}-<client> (run/stateactor.sh).
# A test counts for a client when it passed in every pass that client ran; its cell is the mean over those passes.
# Writes DIR/stateactor.csv (test,client,mgas) and prints passes, the geomean over tests valid for every client, erigon's ratio
# and its 5 worst tests.
import csv, glob, json, math, os, sys

d, C = sys.argv[1], sys.argv[2:]
g = lambda xs: math.exp(sum(map(math.log, xs)) / len(xs)) if xs else float("nan")


def load(r):
    v = {}
    for n, t in json.load(open(glob.glob(f"{r}/runs/*/result.json")[0]))["tests"].items():
        a = t["steps"].get("test", {}).get("aggregated")
        if a and a["fail"] == 0 and a["success"] > 0 and a["gas_used_time_total"] > 0:
            v[n] = a["gas_used_total"] / a["gas_used_time_total"] * 1e3
    return v, len(json.load(open(glob.glob(f"{r}/runs/*/result.json")[0]))["tests"])


mean = {}
for c in C:
    runs = [load(r) for p in (1, 2) if os.path.isdir(r := f"{d}/res-p{p}-{c}") and glob.glob(f"{r}/runs/*/result.json")]
    assert runs, f"no results for {c}"
    ok = set.intersection(*(set(v) for v, _ in runs))
    for i, (v, n) in enumerate(runs):
        print(f"{c} p{i + 1}: {len(v)} passed of {n}")
    mean[c] = {t: sum(v[t] for v, _ in runs) / len(runs) for t in ok}
with open(f"{d}/stateactor.csv", "w", newline="") as f:
    csv.writer(f).writerows((t, c, f"{mean[c][t]:.2f}") for c in C for t in sorted(mean[c]))
common = set.intersection(*(set(mean[c]) for c in C))
gm = {c: g([mean[c][t] for t in common]) for c in C}
print(f"VERDICT {len(common)} tests valid for all; geomean Mgas/s " + ", ".join(f"{c} {gm[c]:.1f}" for c in C))
for c in C:
    if c != "erigon" and "erigon" in C:
        print(f"erigon/{c} {gm['erigon'] / gm[c]:.3f}; worst 5 tests (erigon/{c}, Mgas/s):")
        for t in sorted(common, key=lambda t: mean["erigon"][t] / mean[c][t])[:5]:
            print(f"  {mean['erigon'][t] / mean[c][t]:.2f} {mean['erigon'][t]:.0f} vs {mean[c][t]:.0f} {t.split('::')[-1]}")
