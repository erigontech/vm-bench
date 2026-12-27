#!/usr/bin/env bash
# stateactor.sh <suite> [filter] [smoke filter]: the benchmarkoor state-actor suites of benchmarkoor.core.ethpandaops.io/suites
# for erigon and ORDER's other clients, from the upstream ethpandaops/benchmarkoor-tests configs (pinned by BT_REF) on the
# published lab topology. <suite>:
#   gl-compute   state-actor-v4-glamsterdam-compute-full    amsterdam
#   gl-stateful  state-actor-v4-glamsterdam-stateful-full   amsterdam
#   he-compute   state-actor-v4-hegota-devnet-0-compute     bogota at timestamp 1
#   he-stateful  state-actor-v4-hegota-devnet-0-stateful    bogota at timestamp 1
# All four run on the state-actor/v4 datadirs ($STATE/v4/<client>, an XFS volume: run/stateactor-mount.sh).
# Before the box locks (not timed): missing fixtures are downloaded from the release the suite's runner file names, missing
# state-actor datadirs ($STATE/v4/<client>) are built by run/stateactor-build.sh and the erigon image is built; every
# datadir's state root must equal the root the fixtures were filled on. Then, under /tmp/n5bench.lock and /tmp/bench.lock,
# every client smokes <smoke filter> (one test), then PASSES passes over <filter> (default all tests), clients in ORDER and
# reversed, then run/stateactor-csv.py. Erigon: gl-* run `make erigon` at ERIGON_REF; he-* run the erigon image the context's
# clients.yaml names (erigon main has no --override.bogota). $D/versions.csv names what ran (sa-<suite>-<client>, sa-<suite>-tests).
# With UNTIL=<epoch seconds>, no arm runs past it (the weekly tier ends before the nightly).
# Env: ORDER (default "erigon reth"), PASSES (1|2, default 2), STATE, FX, BT (benchmarkoor-tests checkout), LAUNCHER
# (run-with-cpufreq-lock of an installed benchmarkoor toolchain), CPUSET, MEMORY, BOX_LOCK, ERIGON_SRC + ERIGON_REF (fetch and
# check out this ref first) or ERIGON_IMAGE, LOCK_WAIT (seconds, default 43200), UNTIL, plus run/node-lib.sh's.
set -uo pipefail
SUITE=${1:?suite: gl-compute|gl-stateful|he-compute|he-stateful} FILTER=${2:-} SMOKE=${3:-}
case $SUITE in
gl-*) SNAP=v4 SUB=state-actor/v4/glamsterdam ;;
he-*) SNAP=v4 SUB=state-actor/v4/hegota-devnet-0 ;;
*) echo "unknown suite $SUITE"; exit 1 ;;
esac
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TYPE=${SUITE#*-} TIER=sa-$SUITE ORDER=${ORDER:-"erigon reth"} PASSES=${PASSES:-2} PASS_TIMEOUT=${PASS_TIMEOUT:-14h}
STATE=${STATE:-$HOME/sa/state} BT=${BT:-$HOME/sa/benchmarkoor-tests} BT_REF=${BT_REF:-a50a05e}
WORK=${WORK:-$ROOT/results/stateactor}
LAUNCHER=${LAUNCHER:-/usr/local/libexec/benchmarkoor/84959fda12c81ce95b31d5f3a2bc38604334b13c98f54b35e43ce3687ef71d3f/run-with-cpufreq-lock}
CPUSET=${CPUSET:-3,11,4,12,5,13,6,14,7,15} BENCHMARKOOR=${BENCHMARKOOR:-$(dirname "$LAUNCHER")/benchmarkoor}
ERIGON_BASE=${ERIGON_BASE:-ethpandaops/erigon:glamsterdam-devnet-7@sha256:4023a007fe974301277fdcae8446e4c1c491dfefc92c762a81b70aaadb32d535}
git -C "$BT" checkout -q "$BT_REF" || { echo "BT_REF $BT_REF not in $BT"; exit 1; }
C=$BT/configs/contexts/repricing/$SUB R=$C/test-source.$TYPE.runner.yaml
mkdir -p "$WORK"
"$ROOT/run/stateactor-mount.sh" "$STATE/$SNAP" || { echo "MOUNT_FAIL $STATE/$SNAP"; exit 1; }

# Fixtures: the runner file's release tarball (or its parts, joined), unpacked once into $FX, one directory per release.
REL=$(grep -oE 'releases/download/[^/ ]+' "$R" | head -1 | cut -d/ -f3)
[ -n "$REL" ] || { echo "no fixture release in $R"; exit 1; }
FX=${FX:-$HOME/sa/fx}/$REL
if [ ! -d "$FX/benchmarkoor-build-artifacts" ]; then
	mkdir -p "$FX" && rm -f "$FX/fx.tar.gz"
	for u in $(grep -oE 'https://[^ ]+\.tar\.gz(\.part-[0-9]+)?' "$R"); do curl -sfL "$u" >> "$FX/fx.tar.gz" || { echo "FIXTURE_FAIL $u"; exit 1; }; done
	tar xzf "$FX/fx.tar.gz" -C "$FX" && rm "$FX/fx.tar.gz" || { echo "FIXTURE_FAIL untar"; exit 1; }
fi
# The genesis base fee is in the header, not the state: v3 and v4 share the state root, so the base fee is checked too.
sa_id() { jq -r '"\(.result.state_root) base_fee=\(.flags.base_fee // "none")"' "$1" | head -1; }
WANT=$(sa_id "$(ls "$FX"/benchmarkoor-build-artifacts/state-actor/*/state-actor-manifest.json | head -1)")
for c in $ORDER; do
	M=$STATE/$SNAP/$c/state-actor-manifest.json
	[ -f "$M" ] || STATE=$STATE BT=$BT "$ROOT/run/stateactor-build.sh" $SNAP $c || { echo "STATE_BUILD_FAIL $c"; exit 1; }
	[ "$(sa_id "$M")" = "$WANT" ] || { echo "STATE_ROOT_MISMATCH $c $(sa_id "$M") want $WANT"; exit 1; }
done
img_of() { awk -v c=$1 '($1=="client:" && $2==c) || ($2=="client:" && $3==c) {f=1} f && $1=="image:" {print $2; exit}' "$C/clients.yaml"; }
[[ $SUITE == he-* ]] && [ -z "${ERIGON_IMAGE:-}" ] && ERIGON_IMAGE=$(img_of erigon) ERIGON_LABEL=${ERIGON_LABEL:-image}
if [ -z "${ERIGON_IMAGE:-}" ]; then # node-lib.sh would build it under the bench lock
	[ -n "${ERIGON_REF:-}" ] && { git -C "$ERIGON_SRC" fetch -q origin "$ERIGON_REF" && git -C "$ERIGON_SRC" checkout -q --detach FETCH_HEAD || exit 1; }
	git -C "$ERIGON_SRC" diff --quiet HEAD || { echo "DIRTY $ERIGON_SRC"; exit 1; }
	SE=$(git -C "$ERIGON_SRC" rev-parse HEAD) X=$WORK/ctx-erigon
	nice make -C "$ERIGON_SRC" erigon > "$WORK/build-erigon.log" 2>&1 || { tail -20 "$WORK/build-erigon.log"; echo BUILD_FAIL; exit 1; }
	rm -rf "${X:?}" && mkdir -p "$X" && cp "$ERIGON_SRC/build/bin/erigon" "$X/"
	printf 'FROM %s\nCOPY --chown=0:0 erigon /usr/local/bin/erigon\n' "$ERIGON_BASE" > "$X/Dockerfile"
	docker build -q -t "vm-bench-erigon:${SE:0:12}" "$X" > /dev/null || { echo IMG_FAIL; exit 1; }
	export ERIGON_IMAGE=vm-bench-erigon:${SE:0:12}
fi

exec 8> "${BOX_LOCK:-/tmp/n5bench.lock}"; flock -w "${LOCK_WAIT:-43200}" 8 || { echo "BOX_LOCK_TIMEOUT"; exit 1; } # the box lock first, then node-lib takes BENCH_LOCK (/tmp/bench.lock)
declare -A IMG
for c in $ORDER; do [ $c = erigon ] || IMG[$c]=$(img_of $c); done
. "$ROOT/run/node-lib.sh"
EREF=$ERIGON_IMAGE
if [[ $EREF == vm-bench-erigon:* ]]; then EREF=main-${EREF##*:}
else d=$(docker image inspect --format '{{index .RepoDigests 0}}' "$EREF" 2> /dev/null) && EREF=${EREF%@*}@${d#*@}; fi # keep the tag, as REF does
{
	echo "sa-$SUITE-erigon,$EREF"
	for c in $ORDER; do [ $c = erigon ] || echo "sa-$SUITE-$c,${REF[$c]}"; done
	echo "sa-$SUITE-tests,benchmarkoor-tests $(git -C "$BT" rev-parse --short HEAD) ${SUB#state-actor/} $TYPE; fixtures ${FX##*/}"
} > "$D/versions.csv"
echo "suite=$SUITE $SUB $TYPE benchmarkoor-tests=$(git -C "$BT" rev-parse --short HEAD) filter=${FILTER:-all} passes=$PASSES root=$WANT"
du -sh "$STATE/$SNAP"/* | sed 's/^/datadir /'

# benchmarkoor's launcher keeps its CPU lock through container teardown: wait for it (lab.sh cpufreq_free).
cpufreq_free() {
	local d=/run/lock/benchmarkoor t
	[ -e $d/cpufreq.lock ] || return 0
	sudo -n flock -w 900 $d/cpufreq.lock true || return 1
	sudo -n test -e $d/cpufreq-recovery.json || return 0
	t=$(sudo -n jq -r .toolchain_id $d/cpufreq-recovery.json) && [[ "$t" =~ ^[0-9a-f]{64}$ ]] || return 1
	sudo -n rm -f $d/cpufreq-workload
	sudo -n /usr/local/libexec/benchmarkoor/$t/restore-cpufreq-state recover
}
# arm <client> <label> <filter> [timeout]: one run of the upstream config: datadirs/<snap>/{global,runner}, the context's global,
# test-source runner and clients files; then the lab overrides: local fixtures, overlayfs over the state-actor datadir (schelk
# upstream), docker, the lab cpuset/cpufreq/memory, no live reporting or upload, and the instance on the image this run pinned.
# The overlay's upper dirs live on the datadir's XFS volume: overlayfs then copies a file up by reflink, so reth's ~300 GB
# mdbx.dat costs no copy when the stateful suites recreate the container per test (on ext4 the copy-up ran past the 120 s RPC wait).
OV=$STATE/$SNAP/overlay
arm() {
	local out=$D/res-$2 cfg=$D/cfg-$2.yaml t=${4:-6h}
	if [ -n "${UNTIL:-}" ]; then
		t=$((UNTIL - $(date +%s)))
		[ $t -gt 600 ] || fail "UNTIL_REACHED before $2"
	fi
	idle
	[ -d "$OV" ] && sudo -n rm -rf "${OV:?}"
	sudo -n rm -rf "${out:?}" && mkdir -p "$out" "$OV"
	sed -e "/fixtures_url_parts:/i\\          local_fixtures_dir: $FX" -e '/fixtures_url_parts:/d' -e '/\.tar\.gz\.part-[0-9]*$/d' \
		-e "s#^\( *\)fixtures_url: .*#\1local_fixtures_dir: $FX#" -e 's/container_runtime: podman/container_runtime: docker/' "$R" > "$D/runner-$2.yaml"
	sed "s#^\( *\)image: *ethpandaops/$1:.*#\1image: ${IMG[$1]}\n\1pull_policy: never#" "$C/clients.yaml" > "$D/clients-$2.yaml"
	cat > "$cfg" << YML
global:
  env:
    STATE_DIR: $STATE/$SNAP
  directories:
    cachedir: $WORK/cache
runner:
  container_runtime: docker
  docker_network: benchmarkoor
  cleanup_on_start: false
  live_reporting:
    enabled: false
  directories:
    tmp_datadir: $OV
  benchmark:
    results_dir: $out
    results_owner: "$(id -u):$(id -g)"
    results_upload:
      s3:
        enabled: false
    tests:
      filter: "$3"
  client:
    config:
      drop_memory_caches: "steps"
      resource_limits:
        cpuset: [$CPUSET]
        cpu_freq: "3600MHz"
        cpu_turboboost: false
        cpu_freq_governor: performance
        memory: "$MEMORY"
        swap_disabled: true
    datadirs:
      $1:
        method: overlayfs
YML
	cpufreq_free || fail "CPUFREQ_LOCK_BUSY $2"
	local B=$BT/configs/datadirs/state-actor/$SNAP
	BENCHMARKOOR_RUNNER_CLEANUP_ON_START=false timeout "$t" sudo -n "$LAUNCHER" "$CPUSET" run \
		--config "$B/global.yaml" --config "$B/runner.yaml" --config "$C/global.yaml" --config "$D/runner-$2.yaml" \
		--config "$D/clients-$2.yaml" --config "$cfg" --limit-instance-id "$1-bal-full" > "$D/run-$2.log" 2>&1
	local rc=$? bin
	bin=$(grep -ohm1 'git_commit=[0-9a-f]\{12\}' "$out"/runs/*/container.log 2> /dev/null | head -1 | cut -d= -f2)
	echo "=== $2 rc=$rc bin=${bin:-none} $(summary "$D/run-$2.log") $(date -u +%T)"
	[ $1 != erigon ] || [[ $ERIGON_IMAGE != vm-bench-erigon:* ]] || [ "$bin" = "${ERIGON_IMAGE##*:}" ] || fail "SHA_MISMATCH $2 image=$ERIGON_IMAGE bin=${bin:-none}"
	[ -d "$OV" ] && sudo -n rm -rf "${OV:?}"
	sudo -n fstrim "$STATE/$SNAP" # give the sparse volume file back the blocks of the overlay
}

SMOKE=${SMOKE:-$(jq -r 'keys[0]' "$(find "$FX" -name '*.json' -path '*blockchain_tests*' ! -path '*/.meta/*' ! -path '*/pre_run/*' | sort | head -1)")}
ok=""
for c in $ORDER; do
	if smoke $c "$SMOKE" 1h; then ok="$ok $c"; else sed "s/\x1b\[[0-9;]*m//g" "$D/run-smoke-$c.log" | grep -iE "error|fail|invalid" | tail -8; fi
done
echo "SMOKE ok:$ok"
[ -n "$ok" ] || fail SMOKE_FAIL
[ -n "${SMOKE_ONLY:-}" ] && { echo STATEACTOR_DONE; exit 0; }
for c in $ok; do arm $c p1-$c "$FILTER" "$PASS_TIMEOUT"; done
[ "$PASSES" = 2 ] && for c in $(printf '%s\n' $ok | tac); do arm $c p2-$c "$FILTER" "$PASS_TIMEOUT"; done
exec 9>&- 8>&-
python3 "$ROOT/run/stateactor-csv.py" "$D" $ok || fail CSV_FAIL
echo STATEACTOR_DONE
