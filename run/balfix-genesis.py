#!/usr/bin/env python3
"""balfix-genesis.py <fixtures> <template-group-dir> <out> [fork]: client genesis files for EEST engine_x pre_alloc groups, fork
(default Amsterdam) at 0.

Templates are one group of an EEST benchmark_genesis release of that fork: config is kept, alloc and header come from the group.
A template without a config (nethermind's in the Osaka release, whose chainspec.json is in the parity format) takes geth's."""
import json, sys
from pathlib import Path

# benchmarkoor reads nethermind's genesis from chainspec.json; nethermind also accepts the geth format there.
FILES = {"go-ethereum_default": "genesis.json", "besu_default": "genesis.json", "nethermind_default": "chainspec.json"}
fx, tpl, out = map(Path, sys.argv[1:4])
fork = sys.argv[4] if len(sys.argv) > 4 else "Amsterdam"
tpls = {c: json.load(open(tpl / c / "genesis.json")) for c in FILES}
for t in tpls.values():
    t.setdefault("config", tpls["go-ethereum_default"]["config"])
for f in sorted((fx / "blockchain_tests_engine_x/pre_alloc").glob("*.json")):
    g = json.load(open(f))
    assert g["network"] == fork, (f, g["network"])
    h = g["genesis"]
    cid = int(g["chainId"], 16) if isinstance(g["chainId"], str) else g["chainId"]
    alloc = {a.lower(): v for a, v in g["pre"].items()}
    for c, t in tpls.items():
        head = [k for k in t if k not in ("config", "alloc")]
        assert all(k in h for k in head), (f, c, [k for k in head if k not in h])
        ck = "chainId" if "chainId" in t["config"] else "chainID"
        x = {k: h[k] for k in head} | {"config": dict(t["config"], **{ck: cid}, **({"amsterdamTime": 0} if fork == "Amsterdam" else {})), "alloc": alloc}
        (d := out / "genesis" / f.stem / c).mkdir(parents=True, exist_ok=True)
        json.dump(x, open(d / FILES[c], "w"))
    print(f.stem, len(alloc), len(g.get("testIds", [])), "expect genesis", h["hash"])
