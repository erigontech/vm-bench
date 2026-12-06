#!/bin/bash
# calls-nightly-main.sh <ref> <label> (was ~/bench/calls1025.sh): calls-nightly-dbg.sh plus a Nethermind arm; calls1020.sh with p2p/authrpc/torrent ports moved off the archive erigon's 30303/8551/42069.
# SMOKE=1: erigon only, the div-loop fixture only (block body, then latest), 5 s of wrk.
export PATH=/home/erigon/sdk/go1.27.1/bin:/home/erigon/go/bin:$PATH GOTOOLCHAIN=local
B2=/home/erigon/bench B=/home/erigon/bench E=/home/erigon/erigon DONE=CALLS
. $B2/lib.sh
S=$(sha $1) || fail "NO_REF $1"; L=$2
D=$B2/runs/calls-${S:0:8}-$(date -u +%m%d%H%M)${SMOKE:+-smoke}; mkdir -p $D
exec > >(tee -a $D/log) 2>&1
echo "log $D/log ref=$S label=$L"
EBIN=$B2/bin/erigon-${S:0:12}
if [ ! -x $EBIN ]; then
  w=$(wt $S) || fail WT_FAIL
  flock /tmp/sweep20.lock bash -c "cd $w && timeout 30m make erigon" > $D/build.log 2>&1 && cp $w/build/bin/erigon $EBIN.tmp && mv $EBIN.tmp $EBIN || fail BUILD_FAIL $D/build.log
fi
until flock -n /tmp/sweep20.lock true; do sleep 10; done
ARMS="erigon reth neth" SWEEP_LIB=1 source /home/erigon/fair4/sweep21.sh
OUT=$D ERIGON_BIN=$EBIN
# Erigon at one fixed block: a frozen clone of the commitment-v3 tip node; ~/fair4/CALLS_PIN starts with its head.
DD=/erigon-data/calls_v3; read -r PIN _ < $HOME/fair4/CALLS_PIN || fail "NO_PIN $HOME/fair4/CALLS_PIN"; export PIN
RP=8947 # sweep21's 8945 is also erigon-v3ch's (lab v3n0.sh) HTTP port
PORTS="--port=30403 --authrpc.port=8651 --torrent.port=42169"
erigon_up() { systemd-run --user -P -t -G --wait -p MemoryMax=$MEM --unit=erigon-bench \
    taskset -c "$SRV" "$ERIGON_BIN" --datadir "$DD" --chain=mainnet --prune.mode=full \
    --prune.experimental.include-commitment-history --private.api.addr=127.0.0.1:9195 \
    --externalcl --nodiscover --maxpeers=0 --no-downloader --txpool.disable --experimental.commitment-v3=true $PORTS \
    --http.port=$EP --http.api=eth,debug,trace,net,web3 --log.console.verbosity=warn \
    --pprof --pprof.addr=127.0.0.1 --pprof.port=6070 > "$OUT/erigon-$1.log" 2>&1 < /dev/null & ERUN=$!; }
reth_up() { systemctl --user reset-failed reth-bench 2>/dev/null
  systemd-run --user -t -G -p MemoryMax=$MEM --unit=reth-bench taskset -c "$SRV" \
    "$HOME/reth/reth" node --full --datadir "$RD" --http --http.addr 127.0.0.1 --http.port $RP \
    --http.api eth,debug,trace,net,web3,txpool --max-peers 0 --disable-discovery --port 30413 --authrpc.port 8661 \
    --rpc-cache.max-blocks 16 > "$OUT/reth-$1.log" 2>&1 & }
echo "vm-bench $(git -C ~/vm-bench log -1 --format='%h %cd' --date=short) archive-erigon=$(pgrep -cx erigon) load=$(cut -d' ' -f1-3 /proc/loadavg)"
(cd ~/vm-bench && run/calls.py | head -1 | cut -f2) > $D/first-body
measure() { # measure <label> <url> <csv>; the node at <url> must report the client <label> starts with
  local cv; cv=$(curl -s -m 10 -X POST -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"web3_clientVersion","params":[]}' $2 | jq -r .result)
  case "${cv,,}" in "${1%%-*}"*) ;; *) echo "WRONG_NODE $1: $2 answers as ${cv:-nothing}"; : > $D/$3; return 1;; esac
  echo "$1 $cv head=$(( $(curl -s -m 10 -X POST -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' $2 | jq -r .result) )) $(date -u +%T)"
  taskset -c $LOAD wrk -t4 -c16 -d60s --timeout 30s -s $B2/bodies3.lua $2 -- $D/first-body > $D/warm-$1.txt
  (cd ~/vm-bench && SECS=10 taskset -c $LOAD run/calls.sh $1 $2 > $D/$3 2> $D/$3.err); echo "$1 calls.sh rc=$? rows=$(wc -l < $D/$3) latest=$(grep -c ',latest$' $D/$3) failed=$(grep -c 'call failed' $D/$3.err)"
}
erigon_up calls; wait_stable $EP || { echo NO_RESPONSE erigon; tail -20 $D/erigon-calls.log; echo CALLS_DONE; exit 1; }
echo "erigon $(sha256sum $EBIN | cut -c1-16)"
if [ -n "${SMOKE:-}" ]; then
  u=http://127.0.0.1:$EP/
  (cd ~/vm-bench && run/calls.py | grep div-loop) | while IFS=$'\t' read -r f body latest; do
    printf '%s\n' "$body" > $D/b; at=block
    curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | head -c 300; echo
    curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | grep -q '"result"' || { at=latest; printf '%s\n' "$latest" > $D/b; curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | head -c 300; echo; }
    taskset -c $LOAD wrk -t4 -c16 -d5s --timeout 30s -s $B2/bodies3.lua $u -- $D/b | grep '^{' | jq -c --arg f "$f" --arg at $at '{f: $f, at: $at, rps: ((.requests - .status - .rpc_err) / (.duration_us / 1e6) | floor), err: (.status + .rpc_err)}'
  done
  erigon_down x; echo CALLS_DONE; exit 0
fi
. /home/erigon/bench/execpass.lib.sh
measure $L http://127.0.0.1:$EP/ calls-erigon.csv
printf "erigon-run64,%s\npin,%s\n" "$(cd ~/vm-bench && run/run64.sh $EBIN)" "$PIN" > $D/versions.csv
execpass http://127.0.0.1:$EP/ $D/calls-erigon.csv; echo "execpass rows=$(grep -c ",[0-9.]*,[0-9.]*$" $D/calls-erigon.csv)"
erigon_down x
# reth is off: /erigon-data/reth_full is at another block and cannot sync, and a ratio needs both clients at $PIN.
neth_up x; wait_stable $NP || { echo NO_RESPONSE neth; neth_down x; echo CALLS_DONE; exit 1; }
NV=$(timeout 60 sudo -n docker run --rm neth-bc16 --version 2>/dev/null | sed -n "s/^Version: *//p" | head -1)
PIN= AT_FROM=$D/calls-erigon.csv measure nethermind-${NV:-unknown} http://127.0.0.1:$NP/ calls-neth.csv
neth_down x
(cd ~/vm-bench && run/calls-match.py $D/calls-erigon.csv > $D/calls.csv)
[ -s $D/calls-neth.csv ] && (cd ~/vm-bench && AT_ANY=1 run/calls-match.py $D/calls-erigon.csv $D/calls-neth.csv | awk -F, '$2 ~ /^nethermind/' >> $D/calls.csv)
echo CALLS_DONE
