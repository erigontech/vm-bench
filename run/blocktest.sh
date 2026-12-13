#!/usr/bin/env bash
# Blockchain-test fixtures through each client's own test runner, wall time minus the no-block twin.
# usage: run/blocktest.sh <client>   client = erigon | erigon-notrie | geth | revme | revm2 | nethermind | evmone | gevm  (FILTER=<file glob>)
# One block per process (see eest-select.py). Every client runs on the same one core (BT_CPU), so a client that spreads
# work over cores (geth recovers tx senders in parallel) gets no more CPU than erigon's one exec worker.
# prints file,client,gas,ms,twin_ms,first_ms,first_twin_ms,peak_rss_kb  (ms = best of REPEAT runs of the whole file, first = its first run,
# peak RSS = the largest over the file's runs, from wait4 via GNU time)
# erigon arms also print <arm>-exec: the same runs minus erigon's own flush+commit (its "Timings: Forkchoice" log line), which
# writes the state to its database; the other runners keep state in memory and write none.
# nethermind: file and twin each run second in one nethtest process, after a pass of one fixed unrelated block (NETH_WARM), so dotnet
# start-up and JIT warm-up cancel; warming on the timed block itself would replay its precompile and code caches.
set -uo pipefail
cd "$(dirname "$0")/.."
client=$1
case $client in
	# erigon's Close waits for background file builds in 3 s ticks, which added 0-12 s to a file at random; the builds are node
	# maintenance, not block execution. One exec worker: this tier compares interpreters, and erigon's parallel executor would
	# spread a one-sender block over several cores
	erigon)     cmd=(env EXEC_MODULE_TESTER_LOG_LEVEL=info NO_BACKGROUND_E3_BUILD=true EXEC3_WORKERS=1 "${ERIGON_EVM:-$HOME/bin/erigon-evm}" blocktest) ;;
	# erigon in exec-only mode: no state root, so it checks gevm's post-state fixtures instead; erigon / erigon-notrie is the commitment share
	erigon-notrie) cmd=(env EXEC_MODULE_TESTER_LOG_LEVEL=info ERIGON_DISCARD_COMMITMENT=true NO_BACKGROUND_E3_BUILD=true EXEC3_WORKERS=1 "${ERIGON_EVM:-$HOME/bin/erigon-evm}" blocktest) ;;
	geth)       cmd=(evm blocktest) ;;
	revme)      cmd=(revme blockchaintest) ;;
	revm2)       cmd=(evm2 replay) ;;  # interpreter; a skipped test is a failure, or it would time as fast
	nethermind) cmd=("${NETHTEST:-$HOME/nethtest/nethtest}" -b --bal-sequential -x -j -n) ;;  # sequential EVM, like the others; file names on stdin
	evmone)     cmd=("${EVMONE:-$HOME/evmone/bin/evmone}" test) ;;
	# gevm checks postState account by account and computes no state root: its fixtures carry geth's post-state dump (gevm-fixtures.py)
	gevm)       cmd=("${GEVM:-$HOME/bin/gevm-blocktest}") ;;
	*) echo "unknown client $client" >&2; exit 2 ;;
esac
rss=$(mktemp) log=$(mktemp); trap 'rm -f -- "$rss" "$log"' EXIT
cmd=(/usr/bin/time -f %M -o "$rss" taskset -c "${BT_CPU:-3}" "${cmd[@]}")
NETH_WARM=blocktests/eest/contract/fibonacci.json NETH_WARM2=blocktests/eest/contract/factorial.json
now() { perl -MTime::HiRes=time -e 'printf "%.0f", time * 1e3'; }
# erigon arms print their FAIL lines to stderr (fd 3); evm blocktest exits 1 on a failed test
exec 3>&2
run() { case $client in
	nethermind) printf '%s\n' "$@" "" | "${cmd[@]}" | jq -es "length == $# and (add | all(.pass))" >/dev/null ;;
	erigon*) local o rc; o=$("${cmd[@]}" "$1" 2>"$log"); rc=$?; grep -a FAIL <<< "$o" | cut -c1-300 >&3; return $rc ;;
	revm2) "${cmd[@]}" "$1" | grep ' 0 skipped' >/dev/null ;;
	*) "${cmd[@]}" "$1" >/dev/null ;;
esac; }
# flushms: erigon's flush+commit in the last run, ms (Go durations: 89µs, 31ms, 1.2s)
flushms() { grep -ao 'flush+commit=[0-9.]*[µm]*s' "$log" | awk -F= '{v = $2; s += v ~ /µs$/ ? v / 1000 : v ~ /ms$/ ? v + 0 : v * 1000} END {printf "%.0f", s}'; }
best() { local b= f= m=0 r x= d; for _ in $(seq "${REPEAT:-3}"); do : > "$log"; s=$(now); run "$@" 2>/dev/null || return 1; e=$(now); r=$(tail -1 "$rss"); [ "$r" -gt "$m" ] && m=$r; f=${f:-$((e - s))}; [ -z "$b" ] || [ $((e - s)) -lt "$b" ] && b=$((e - s)); d=$((e - s - $(flushms))); [ -z "$x" ] || [ "$d" -lt "$x" ] && x=$d; done; echo "$b $f $m $x"; }
for f in blocktests/eest/*/${FILTER:-*}.json; do
	name=${f#blocktests/eest/}; name=${name%.json}
	gas=$(python3 -c 'import json,sys; print(sum(int(b["blockHeader"]["gasUsed"],16) for t in json.load(open(sys.argv[1])).values() for b in t["blocks"]))' "$f")
	warm=; [ "$client" = nethermind ] && { warm=$NETH_WARM; [ "$f" = "$warm" ] && warm=$NETH_WARM2; }
	[ "$client" = gevm ] && grep -qx "$name" run/gevm-skip.txt && continue
	src=$f tw=blocktests/eest-twin/$name.json
	case $client in gevm|erigon-notrie) src=blocktests/eest-gevm/$name.json; [ -e "$src" ] || continue
		[ -e "blocktests/eest-gevm-twin/$name.json" ] && tw=blocktests/eest-gevm-twin/$name.json ;; esac
	r=$(best $warm "$src") || { echo "$client: $name failed" >&2; continue; }
	rw=$(best $warm "$tw") || { echo "$client: $name twin failed" >&2; continue; }
	read -r t tf m tx <<< "$r"; read -r tw twf _ twx <<< "$rw"
	echo "$name,$client,$gas,$t,$tw,$tf,$twf,$m"
	case $client in erigon*) echo "$name,$client-exec,$gas,$tx,$twx" ;; esac
done
