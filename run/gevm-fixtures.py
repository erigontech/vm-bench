#!/usr/bin/env python3
"""Write blocktests/eest-gevm: the EEST fixtures with an explicit postState from geth's `evm blocktest --dump`.
gevm and erigon-notrie compute no state root, so they check a postState account by account and ignore postStateHash.
Transaction "sender" fields are dropped, so gevm recovers senders like erigon does.
Storage values are written as 32 bytes: erigon's fixture parser takes no odd-length hex. A newer script rebuilds every fixture."""
import glob, json, os, subprocess

evm = os.environ.get("GETH_EVM", "evm")
for f in sorted(glob.glob("blocktests/eest/*/*.json")):
    out = f.replace("blocktests/eest/", "blocktests/eest-gevm/", 1)
    if os.path.exists(out) and os.path.getmtime(out) >= max(os.path.getmtime(f), os.path.getmtime(__file__)):
        continue
    r = subprocess.run([evm, "blocktest", "--dump", f], capture_output=True, text=True)
    dumps = {d["name"]: d for d in json.loads(r.stdout or "[]")}
    tests = json.load(open(f))
    bad = next((n for n in tests if not dumps.get(n, {}).get("pass")), None)
    if bad:  # no fixture: gevm and erigon-notrie skip the file
        print(f"{f}: geth did not pass {bad}, skipped")
        continue
    for name, t in tests.items():
        d = dumps[name]
        t.pop("postStateHash", None)
        # without "sender" gevm recovers every sender from the signature, as erigon does
        for b in t.get("blocks", []):
            for tx in b.get("transactions", []):
                tx.pop("sender", None)
        t["postState"] = {
            a: {
                "balance": hex(int(v["balance"])),
                "nonce": hex(v["nonce"]),
                "code": v.get("code", "0x"),
                "storage": {k: "0x" + s.zfill(64) for k, s in v.get("storage", {}).items()},
            }
            for a, v in d["state"]["accounts"].items()
        }
    os.makedirs(os.path.dirname(out), exist_ok=True)
    json.dump(tests, open(out, "w"))
    print(out)
