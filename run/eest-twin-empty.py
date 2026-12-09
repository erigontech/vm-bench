#!/usr/bin/env python3
"""run/eest-twin-empty.py [glob]: rewrite every twin as genesis + one empty block, so T(file) - T(twin) cancels each client's
per-block fixed cost (block import, header checks, system calls, root, fork choice) along with start-up and the pre-state load.
The empty block takes the first block's environment; geth's `evm t8n` gives its post-state and roots, `evm b11r` its RLP and hash.
Rewrites blocktests/eest-twin/<name>.json, and blocktests/eest-gevm-twin/<name>.json where that twin exists; run it after run/eest-select.py
and cmd/contracts, which write twins with no block."""
import glob, json, os, subprocess, sys, tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
bt = root / "blocktests"
EMPTY_TRIE = "0x56e81f171bcc55a6ff8345e692c0f86e5b48e01b996cadc001622fb5e363b421"
EMPTY_OMMERS = "0x1dcc4de8dec75d7aab85b567b6ccd41ad312451b948a7413f0a142fd40d49347"
# EEST header name -> geth header JSON name
GETH = {"parentHash": "parentHash", "coinbase": "miner", "stateRoot": "stateRoot", "transactionsTrie": "transactionsRoot", "receiptTrie": "receiptsRoot",
        "bloom": "logsBloom", "difficulty": "difficulty", "number": "number", "gasLimit": "gasLimit", "gasUsed": "gasUsed", "timestamp": "timestamp",
        "extraData": "extraData", "mixHash": "mixHash", "nonce": "nonce", "baseFeePerGas": "baseFeePerGas", "withdrawalsRoot": "withdrawalsRoot",
        "blobGasUsed": "blobGasUsed", "excessBlobGas": "excessBlobGas", "parentBeaconBlockRoot": "parentBeaconBlockRoot", "requestsHash": "requestsHash",
        "uncleHash": "sha3Uncles", "blockAccessListHash": "blockAccessListHash", "slotNumber": "slotNumber"}

def rlp(b, i=0):
    """The RLP item at b[i]: (bytes or list, end offset)."""
    p = b[i]
    if p < 0x80: return b[i:i + 1], i + 1
    if p < 0xc0:
        s, n = (i + 1, p - 0x80) if p < 0xb8 else (i + 1 + p - 0xb7, int.from_bytes(b[i + 1:i + 1 + p - 0xb7], "big"))
        return b[s:s + n], s + n
    s, n = (i + 1, p - 0xc0) if p < 0xf8 else (i + 1 + p - 0xf7, int.from_bytes(b[i + 1:i + 1 + p - 0xf7], "big"))
    out, j = [], s
    while j < s + n:
        x, j = rlp(b, j); out.append(x)
    return out, s + n

def bal_json(hexrlp):
    """t8n's RLP block access list in the fixtures' JSON form (EIP-7928 order: address, storage changes, storage reads, balance, nonce, code)."""
    q = lambda x: "0x" + (x.hex() or "00")
    return [{"address": q(a), "nonceChanges": [{"blockAccessIndex": q(i), "postNonce": q(v)} for i, v in nonce],
             "balanceChanges": [{"blockAccessIndex": q(i), "postBalance": q(v)} for i, v in bal],
             "codeChanges": [{"blockAccessIndex": q(i), "newCode": q(v)} for i, v in code],
             "storageChanges": [{"slot": q(k), "slotChanges": [{"blockAccessIndex": q(i), "postValue": q(v)} for i, v in ch]} for k, ch in sc],
             "storageReads": [q(k) for k in sr]}
            for a, sc, sr, bal, nonce, code in rlp(bytes.fromhex(hexrlp[2:]))[0]]

def evm(*args, cwd):
    subprocess.run(["evm", *args], cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)

def empty_block(t):
    g, h = t["genesisBlockHeader"], t["blocks"][0]["blockHeader"]
    with tempfile.TemporaryDirectory() as d:
        env = {"currentCoinbase": h["coinbase"], "currentGasLimit": h["gasLimit"], "currentNumber": "0x1", "currentTimestamp": h["timestamp"],
               "currentRandom": h["mixHash"], "currentDifficulty": None, "currentBaseFee": h.get("baseFeePerGas"), "parentHash": g["hash"],
               "blockHashes": {"0x0": g["hash"]}, "withdrawals": [] if "withdrawalsRoot" in h else None,
               "parentBeaconBlockRoot": h.get("parentBeaconBlockRoot"), "currentExcessBlobGas": h.get("excessBlobGas"),
               "parentTimestamp": g["timestamp"], "parentGasLimit": g["gasLimit"], "parentGasUsed": g["gasUsed"]}
        json.dump({k: v for k, v in env.items() if v is not None}, open(f"{d}/env.json", "w"))
        json.dump(t["pre"], open(f"{d}/alloc.json", "w")); json.dump([], open(f"{d}/txs.json", "w"))
        chain = int(t.get("config", {}).get("chainid", "0x1"), 16)
        evm("t8n", "--input.alloc", "alloc.json", "--input.env", "env.json", "--input.txs", "txs.json", "--state.fork", t["network"],
            "--state.chainid", str(chain), "--output.basedir", d, "--output.result", "result.json", "--output.alloc", "post.json", cwd=d)
        r, post = json.load(open(f"{d}/result.json")), json.load(open(f"{d}/post.json"))
        # t8n leaves out zero fields; revm and evmone need all four in a postState account
        post = {a: {"nonce": "0x00", "balance": "0x00", "code": "0x", "storage": {}, **acc} for a, acc in post.items()}
        hdr = {**h, "stateRoot": r["stateRoot"], "transactionsTrie": EMPTY_TRIE, "receiptTrie": r["receiptsRoot"], "bloom": r["logsBloom"],
               "gasUsed": "0x00", "number": "0x01", "parentHash": g["hash"], "uncleHash": EMPTY_OMMERS}
        if "withdrawalsRoot" in h: hdr["withdrawalsRoot"] = r.get("withdrawalsRoot", EMPTY_TRIE)
        if "blobGasUsed" in h: hdr["blobGasUsed"] = "0x00"
        if "requestsHash" in h: hdr["requestsHash"] = r["requestsHash"]
        # Amsterdam: the empty block has its own access list (the system calls' entries), not the measured block's
        if "blockAccessListHash" in h: hdr["blockAccessListHash"] = r["blockAccessListHash"]
        json.dump({GETH[k]: v for k, v in hdr.items() if k in GETH}, open(f"{d}/header.json", "w"))
        json.dump([], open(f"{d}/ommers.json", "w")); json.dump([], open(f"{d}/wd.json", "w")); json.dump("0xc0", open(f"{d}/txs.rlp", "w"))
        args = ["--input.header", "header.json", "--input.ommers", "ommers.json", "--input.txs", "txs.rlp", "--output.basedir", d, "--output.block", "block.json"]
        if "withdrawalsRoot" in h: args += ["--input.withdrawals", "wd.json"]
        evm("b11r", *args, cwd=d)
        b = json.load(open(f"{d}/block.json"))
    hdr["hash"] = b["hash"]
    blk = {"blockHeader": hdr, "rlp": b["rlp"], "transactions": [], "uncleHeaders": [], "blocknumber": "1"}
    if "withdrawalsRoot" in h: blk["withdrawals"] = []
    if "blockAccessList" in t["blocks"][0]: blk["blockAccessList"] = bal_json(r["blockAccessList"])
    return blk, post

def twin(tests, old):
    """The twin checks what its measured file checks: a postState (over the accounts the old twin listed), or only the root."""
    out, memo = {}, {}
    for k, t in tests.items():
        key = json.dumps([t["genesisBlockHeader"]["hash"], t["network"], t["blocks"][0]["blockHeader"]], sort_keys=True)
        if key not in memo: memo[key] = empty_block(t)
        blk, post = memo[key]
        out[k] = {**t, "blocks": [blk], "lastblockhash": blk["blockHeader"]["hash"]}
        out[k].pop("postState", None); out[k].pop("postStateHash", None)
        if "postState" in t:  # nethtest checks postStateHash instead of postState when both are there
            keys = old[k].get("postState") or post
            out[k]["postState"] = post if len(keys) >= len(t["pre"]) else {a: post[a] for a in keys}
        else:
            out[k]["postStateHash"] = blk["blockHeader"]["stateRoot"]
    return out

for f in sorted(glob.glob(str(bt / "eest" / "*" / f"{sys.argv[1] if len(sys.argv) > 1 else '*'}.json"))):
    name = os.path.relpath(f, bt / "eest")
    for src, dst in (("eest", "eest-twin"), ("eest-gevm", "eest-gevm-twin")):
        if dst == "eest-gevm-twin" and not (bt / dst / name).exists(): continue
        old = json.load(open(bt / dst / name))
        json.dump(twin(json.load(open(bt / src / name)), old), open(bt / dst / name, "w"), separators=(",", ":"))
        # a twin no reference client accepts would time a failure: geth and erigon must pass it before any timing
        for cmd in (["evm", "blocktest"], [os.environ.get("ERIGON_EVM", os.path.expanduser("~/bin/erigon-evm")), "blocktest"]):
            if dst == "eest-twin" and subprocess.run([*cmd, str(bt / dst / name)], capture_output=True).returncode:
                sys.exit(f"{dst}/{name}: {os.path.basename(cmd[0])} does not pass the twin")
    print(name, flush=True)
