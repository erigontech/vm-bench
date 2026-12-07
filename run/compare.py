#!/usr/bin/env python3
"""Mgas/s per client from the runners' CSV files, and base/client, above 1 means the base
(the first erigon column, so an ERIGON=<ref> run compares against go.mod's erigon) is faster.

usage: run/compare.py results/*.csv
"""
import csv, json, sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
ns = {}
for path in sys.argv[1:]:
    for row in csv.reader(open(path)):
        if len(row) != 3:
            break
        fixture, client, t = row
        ns.setdefault(fixture, {})[client] = int(t)
clients = sorted({c for row in ns.values() for c in row}, key=lambda c: (c != "erigon", c))
base = next((c for c in clients if c.startswith("erigon")), clients[0])

def mgas(fixture, client):
    gas = int(next(iter(json.load(open(root / "fixtures" / (fixture + ".json"))).values()))["_info"]["gasUsed"], 16)
    return gas / ns[fixture][client] * 1e3

# Only erigon and revme time the same work (one cold execution of the transaction, applied to a pre-state built before the timer). The others
# get a * and no ratio: geth's --bench rebuilds the pre-state and computes two state roots per iteration, evmone and
# nethtest have no timer (process wall time with JSON load, pre-state build and post-state check).
UNLIKE = {"geth", "evmone", "nethermind"}
short = lambda c: {"revme": "revm", "nethermind": "neth"}.get(c, c) + ("*" if c in UNLIKE else "")
width = max(map(len, ns)) + 2
print("fixture".ljust(width) + "".join(f"{short(c):>12}" for c in clients) + "".join(f"{'e/' + short(c):>14}" for c in clients if c != base))
for fixture in sorted(ns):
    row = {c: mgas(fixture, c) for c in clients if c in ns[fixture]}
    cells = "".join(f"{row[c]:>12.1f}" if c in row else f"{'-':>12}" for c in clients)
    ratios = "".join(f"{row[base] / row[c]:>14.2f}" if c in row and base in row and c not in UNLIKE else f"{'-':>14}" for c in clients if c != base)
    print(fixture.ljust(width) + cells + ratios)
