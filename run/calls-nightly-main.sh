#!/bin/bash
# calls-nightly-main.sh <ref> [label] (was ~/bench/calls1025.sh): erigon <ref> serves every eth_call fixture at the pinned block.
# On mn1 since 2026-12-21 (n0 before). The caller holds the box locks; nothing here takes them again (a nested flock deadlocks):
# mn1 crontab: 0 3 * * * cd ~/vm-bench-calls/repo && git fetch -q origin main && { git merge-base --is-ancestor HEAD FETCH_HEAD && git checkout -q --detach FETCH_HEAD || true; }; flock -w 600 /tmp/vmbench-calls.lock flock -w 600 /tmp/mn1bench.lock flock -w 600 /tmp/bench.lock flock -w 28800 /tmp/sweep20.lock ~/vm-bench-calls/repo/run/calls-nightly-main.sh main >> ~/vm-bench-calls/cron.log 2>&1
# vmbench-calls.lock keeps the box queue from starting a job; sweep20.lock is the one the Bronze lab jobs hold, so the run waits for the current one.
# No Nethermind arm: mn1 has no Nethermind mainnet datadir. Output: ~/vm-bench-calls/out/<UTC stamp>-main.csv and .ver; run/calls-relay.sh carries them to n5.
# /erigon-data/calls_v3: snapshots hardlinked from /erigon-data/s49-np-v73 (commitment v3), chaindata copied; ~/fair4/CALLS_PIN = its head, written on the first run.
# SMOKE=1: erigon only, the div-loop fixture only (block body, then latest), 5 s of wrk.
export PATH=/usr/local/go/bin:/home/erigon/go/bin:$HOME/bin:$PATH GOTOOLCHAIN=local XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
R=$(cd "$(dirname "$0")/.." && pwd)
B2=/home/erigon/bench B=/home/erigon/bench E=/home/erigon/erigon DONE=CALLS
. $B2/lib.sh
S=$(sha $1) || fail "NO_REF $1"; L=${2:-erigon-${S:0:10}}
STAMP=$(date -u +%Y-%m-%dT%H%M)
D=$B2/runs/calls-${S:0:8}-$(date -u +%m%d%H%M)${SMOKE:+-smoke}; mkdir -p $D $B2/bin
exec > >(tee -a $D/log) 2>&1
echo "log $D/log ref=$S label=$L"
EBIN=$B2/bin/erigon-${S:0:12}
if [ ! -x $EBIN ]; then
  w=$(wt $S) || fail WT_FAIL
  (cd $w && timeout 30m make erigon) > $D/build.log 2>&1 && cp $w/build/bin/erigon $EBIN.tmp && mv $EBIN.tmp $EBIN || fail BUILD_FAIL $D/build.log
  git -C $E worktree remove --force $w
  ls -t $B2/bin/erigon-* | tail -n +4 | xargs -r rm -f # keep the 3 newest binaries
fi
SWEEP_LIB=1 source $R/run/sweep21.sh
export LUA=$R/run/bodies3.lua
OUT=$D ERIGON_BIN=$EBIN
# Erigon at one fixed block: a frozen clone of a commitment-v3 mainnet node; ~/fair4/CALLS_PIN starts with its head.
DD=/erigon-data/calls_v3
PORTS="--port=30403 --authrpc.port=8651 --torrent.port=42169"
erigon_up() { systemd-run --user -P -t -G --wait -p MemoryMax=$MEM --unit=erigon-bench \
    taskset -c "$SRV" "$ERIGON_BIN" --datadir "$DD" --chain=mainnet --prune.mode=full \
    --private.api.addr=127.0.0.1:9195 \
    --externalcl --nodiscover --maxpeers=0 --no-downloader --txpool.disable --experimental.commitment-v3=true $PORTS \
    --http.port=$EP --http.api=eth,debug,trace,net,web3 --log.console.verbosity=warn \
    --pprof --pprof.addr=127.0.0.1 --pprof.port=6070 > "$OUT/erigon-$1.log" 2>&1 < /dev/null & ERUN=$!; }
echo "vm-bench $(git -C $R log -1 --format='%h %cd' --date=short) erigon-procs=$(pgrep -c erigon) load=$(cut -d' ' -f1-3 /proc/loadavg)"
(cd $R && run/calls.py | head -1 | cut -f2) > $D/first-body
measure() { # measure <label> <url> <csv>; the node at <url> must report the client <label> starts with
  local cv; cv=$(curl -s -m 10 -X POST -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"web3_clientVersion","params":[]}' $2 | jq -r .result)
  case "${cv,,}" in "${1%%-*}"*) ;; *) echo "WRONG_NODE $1: $2 answers as ${cv:-nothing}"; : > $D/$3; return 1;; esac
  echo "$1 $cv head=$(( $(curl -s -m 10 -X POST -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' $2 | jq -r .result) )) $(date -u +%T)"
  taskset -c $LOAD wrk -t4 -c16 -d60s --timeout 30s -s $LUA $2 -- $D/first-body > $D/warm-$1.txt
  (cd $R && SECS=10 taskset -c $LOAD run/calls.sh $1 $2 > $D/$3 2> $D/$3.err); echo "$1 calls.sh rc=$? rows=$(wc -l < $D/$3) latest=$(grep -c ',latest$' $D/$3) failed=$(grep -c 'call failed' $D/$3.err)"
}
erigon_up calls; wait_stable $EP || { echo NO_RESPONSE erigon; tail -20 $D/erigon-calls.log; echo CALLS_DONE; exit 1; }
echo "erigon $(sha256sum $EBIN | cut -c1-16)"
mkdir -p $HOME/fair4
[ -s $HOME/fair4/CALLS_PIN ] || echo "$(( $(curl -s -m 10 -X POST -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' http://127.0.0.1:$EP/ | jq -r .result) )) head of $DD, $(date -u +%F)" > $HOME/fair4/CALLS_PIN
read -r PIN _ < $HOME/fair4/CALLS_PIN && [ "$PIN" -gt 0 ] || { echo "NO_PIN $HOME/fair4/CALLS_PIN"; erigon_down x; echo CALLS_DONE; exit 1; }; export PIN
if [ -n "${SMOKE:-}" ]; then
  u=http://127.0.0.1:$EP/
  (cd $R && run/calls.py | grep div-loop) | while IFS=$'\t' read -r f body latest; do
    printf '%s\n' "$body" > $D/b; at=block
    curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | head -c 300; echo
    curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | grep -q '"result"' || { at=latest; printf '%s\n' "$latest" > $D/b; curl -s -m 60 -H 'Content-Type: application/json' --data-binary @$D/b $u | head -c 300; echo; }
    taskset -c $LOAD wrk -t4 -c16 -d5s --timeout 30s -s $LUA $u -- $D/b | grep '^{' | jq -c --arg f "$f" --arg at $at '{f: $f, at: $at, rps: ((.requests - .status - .rpc_err) / (.duration_us / 1e6) | floor), err: (.status + .rpc_err)}'
  done
  erigon_down x; echo CALLS_DONE; exit 0
fi
. $R/run/execpass.lib.sh
measure $L http://127.0.0.1:$EP/ calls-erigon.csv
printf "erigon-run64,%s\npin,%s\ncalls-neth,dropped since 2026-12-21: the eth_call box (mn1) has no Nethermind mainnet datadir\n" "$(cd $R && run/run64.sh $EBIN)" "$PIN" > $D/versions.csv
execpass http://127.0.0.1:$EP/ $D/calls-erigon.csv; echo "execpass rows=$(grep -c ",[0-9.]*,[0-9.]*$" $D/calls-erigon.csv)"
erigon_down x
(cd $R && run/calls-match.py $D/calls-erigon.csv > $D/calls.csv)
[ -s $D/calls.csv ] || { echo "NO_ROWS $D/calls.csv"; echo CALLS_DONE; exit 1; }
mkdir -p $HOME/vm-bench-calls/out && cp $D/versions.csv $HOME/vm-bench-calls/out/$STAMP-main.ver && cp $D/calls.csv $HOME/vm-bench-calls/out/$STAMP-main.csv
echo "out $HOME/vm-bench-calls/out/$STAMP-main.csv"
echo CALLS_DONE
