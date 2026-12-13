#!/usr/bin/env bash
# EEST benchmark blocks per sub-test: one 150M sub-test per process, wall time minus its no-block twin, best of REPEAT runs,
# arms interleaved per sub-test. Invocations, one exec worker for erigon and the nethermind warm pass are those of run/blocktest.sh.
# usage: run/subtests.sh <arm>...   arm = <name>=<erigon evm binary> | geth | revme | nethermind   (CATS="scenario instruction precompile")
# List erigon arms base build first: the page compares every later erigon arm with the first one.
# prints file,"sub",arm,gas,ms,twin_ms (CSV, the sub-test name may contain commas), and for an erigon arm a <name>-exec row without its flush+commit; builds blocktests/subtests/ with run/subtests-split.py if missing.
set -uo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || { sed -n 4p "$0" >&2; exit 2; }
names=() bins=()
for a in "$@"; do
	case $a in
	*=*) [ -x "${a#*=}" ] || { echo "${a%%=*}: ${a#*=} is not executable" >&2; exit 2; }; names+=("${a%%=*}") bins+=("${a#*=}") ;;
	geth | revme | nethermind) names+=("$a") bins+=("") ;;
	*) echo "unknown arm $a" >&2; exit 2 ;;
	esac
done
idx=blocktests/subtests/index.tsv
[ -f $idx ] || run/subtests-split.py >&2 || exit 1
exec 9>"${BENCH_LOCK:-/tmp/bench.lock}" # taken per sub-test, so a full pass cannot hold the box for hours
export PATH=$HOME/go/bin:$HOME/.cargo/bin:$PATH
export DOTNET_ROOT=${DOTNET_ROOT:-$HOME/.dotnet} NETHTEST=${NETHTEST:-$HOME/nethtest/nethtest}
log=$(mktemp); trap 'rm -f -- "$log"' EXIT
now() { perl -MTime::HiRes=time -e 'printf "%.0f", time * 1e3'; }
# run <arm index> <sub-test> <file to time>: nethermind times the file second in one process, after a pass of one fixed unrelated block
run() {
	if [ -n "${bins[$1]}" ]; then env EXEC_MODULE_TESTER_LOG_LEVEL=info NO_BACKGROUND_E3_BUILD=true EXEC3_WORKERS=1 "${bins[$1]}" blocktest "$3" >/dev/null 2>"$log"; return; fi
	case ${names[$1]} in
	geth) evm blocktest "$3" >/dev/null ;;
	revme) revme blockchaintest "$3" >/dev/null ;;
	nethermind) printf '%s\n' blocktests/eest/contract/fibonacci.json "$3" "" | "$NETHTEST" -b --bal-sequential -x -j -n | jq -es 'length == 2 and (add | all(.pass))' >/dev/null ;;
	esac
}
# flushms: erigon's flush+commit in the last run, ms (as run/blocktest.sh)
flushms() { grep -ao 'flush+commit=[0-9.]*[µm]*s' "$log" | awk -F= '{v = $2; s += v ~ /µs$/ ? v / 1000 : v ~ /ms$/ ? v + 0 : v * 1000} END {printf "%.0f", s}'; }
# prints the best wall time and the best wall time minus erigon's flush+commit
best() { local b= x= s e d; for _ in $(seq "${REPEAT:-3}"); do : > "$log"; s=$(now); run "$@" 2>/dev/null || return 1; e=$(now); [ -z "$b" ] || [ $((e - s)) -lt "$b" ] && b=$((e - s)); d=$((e - s - $(flushms))); [ -z "$x" ] || [ "$d" -lt "$x" ] && x=$d; done; echo "$b $x"; }
for cat in ${CATS:-scenario instruction precompile}; do
	# fd 3, so a client that reads stdin cannot eat the index
	while IFS=$'\t' read -r n c f gas sub <&3; do
		[ "$c" = "$cat" ] || continue
		t=blocktests/subtests/t/$n.json w=blocktests/subtests/w/$n.json
		flock 9
		for i in "${!names[@]}"; do
			r=$(best "$i" "$t" "$t") || { echo "${names[$i]}: $c/$f $sub failed" >&2; continue; }
			rw=$(best "$i" "$t" "$w") || { echo "${names[$i]}: $c/$f $sub twin failed" >&2; continue; }
			read -r ms msx <<< "$r"; read -r tw twx <<< "$rw"
			echo "$c/$f,\"${sub//\"/\"\"}\",${names[$i]},$gas,$ms,$tw"
			[ -n "${bins[$i]}" ] && echo "$c/$f,\"${sub//\"/\"\"}\",${names[$i]}-exec,$gas,$msx,$twx"
		done
		flock -u 9
	done 3< $idx
done
