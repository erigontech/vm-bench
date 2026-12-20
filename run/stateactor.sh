#!/usr/bin/env bash
# stateactor.sh <suite> [filter] [smoke filter]: the benchmarkoor state-actor suites of benchmarkoor.core.ethpandaops.io/suites
# for erigon and ORDER's other clients, from the upstream ethpandaops/benchmarkoor-tests configs (pinned by BT_REF) on the
# published lab topology. <suite>:
#   gl-compute   state-actor-glamsterdam-compute-full    state-actor/v2, amsterdam
#   gl-stateful  state-actor-glamsterdam-stateful-full   state-actor/v2, amsterdam
#   he-compute   state-actor-hegota-devnet-0-compute     state-actor/v3, bogota
#   he-stateful  state-actor-hegota-devnet-0-stateful    state-actor/v3, bogota
# Missing state-actor datadirs ($STATE/<v2|v3>/<client>, ~520-590 GB each) are built with BUILDER and missing fixtures are
# downloaded from the release the suite's runner file names. Every client smokes <smoke filter> first (one test); then PASSES
# passes over <filter> (default all tests), clients in ORDER and reversed, then run/stateactor-csv.py.
# Env: ORDER (default "erigon reth"), PASSES (1|2, default 2), STATE, FX, BT (benchmarkoor-tests checkout), BUILDER (a recent
# benchmarkoor for the datadir build), LAUNCHER (run-with-cpufreq-lock of an installed toolchain), CPUSET, MEMORY, BOX_LOCK,
# ERIGON_REF (fetch and check out this ref of ERIGON_SRC first), plus run/node-lib.sh's.
SUITE=${1:?suite: gl-compute|gl-stateful|he-compute|he-stateful} FILTER=${2:-} SMOKE=${3:-}
case $SUITE in
gl-*) SNAP=v2 SUB=state-actor/v2/glamsterdam-forks-bogota ;;
he-*) SNAP=v3 SUB=state-actor/v3/hegota-devnet-0 ;;
*) echo "unknown suite $SUITE"; exit 1 ;;
esac
TYPE=${SUITE#*-} TIER=sa-$SUITE ORDER=${ORDER:-"erigon reth"} PASSES=${PASSES:-2} PASS_TIMEOUT=${PASS_TIMEOUT:-14h}
STATE=${STATE:-$HOME/sa/state} FX=${FX:-$HOME/sa/fx}/$SUITE BT=${BT:-$HOME/sa/benchmarkoor-tests} BT_REF=${BT_REF:-a88d040}
BUILDER=${BUILDER:-$HOME/sa/bin/benchmarkoor} WORK=${WORK:-results/stateactor}
LAUNCHER=${LAUNCHER:-/usr/local/libexec/benchmarkoor/84959fda12c81ce95b31d5f3a2bc38604334b13c98f54b35e43ce3687ef71d3f/run-with-cpufreq-lock}
CPUSET=${CPUSET:-3,11,4,12,5,13,6,14,7,15} BENCHMARKOOR=${BENCHMARKOOR:-$(dirname "$LAUNCHER")/benchmarkoor}
exec 8> "${BOX_LOCK:-/tmp/n5bench.lock}"; flock 8 # the box lock first, then node-lib takes BENCH_LOCK (/tmp/bench.lock)
git -C "$BT" checkout -q "$BT_REF" || { echo "BT_REF $BT_REF not in $BT"; exit 1; }
C=$BT/configs/contexts/repricing/$SUB R=$C/test-source.$TYPE.runner.yaml
[ -n "${ERIGON_REF:-}" ] && { git -C "$ERIGON_SRC" fetch -q origin "$ERIGON_REF" && git -C "$ERIGON_SRC" checkout -q --detach FETCH_HEAD || exit 1; }
declare -A IMG
for c in $ORDER; do [ $c = erigon ] || IMG[$c]=$(awk -v c=$c '$2=="client:" && $3==c {f=1} f && $1=="image:" {print $2; exit}' "$C/clients.yaml"); done
. "$(dirname "$0")/node-lib.sh"
echo "suite=$SUITE $SUB $TYPE benchmarkoor-tests=$(git -C "$BT" rev-parse --short HEAD) filter=${FILTER:-all} passes=$PASSES"

# Fixtures: the runner file's release tarball (or its parts, joined), unpacked once into $FX.
if [ ! -d "$FX/benchmarkoor-build-artifacts" ]; then
	mkdir -p "$FX" && rm -f "$FX/fx.tar.gz"
	for u in $(grep -oE 'https://[^ ]+\.tar\.gz(\.part-[0-9]+)?' "$R"); do curl -sfL "$u" >> "$FX/fx.tar.gz" || fail "FIXTURE_FAIL $u"; done
	tar xzf "$FX/fx.tar.gz" -C "$FX" && rm "$FX/fx.tar.gz" || fail "FIXTURE_FAIL untar"
fi
echo "fixtures $FX $(find "$FX" -name '*.json' -path '*blockchain_tests*' | wc -l) files"
# Datadirs: the upstream state-actor build of each client, with the box locks held.
for c in $ORDER; do
	[ -f "$STATE/$SNAP/$c/state-actor-manifest.json" ] && continue
	echo "build $SNAP $c $(date -u +%T)"
	printf 'global:\n  env:\n    STATE_DIR: %s\nbuilder:\n  cleanup_on_start: false\n  state_actor:\n    container_runtime: docker\n' "$STATE/$SNAP" > "$D/build-$c.yaml"
	B=$BT/configs/datadirs/state-actor/$SNAP
	BENCHMARKOOR_BUILDER_CLEANUP_ON_START=false timeout 10h "$BUILDER" build --config "$B/global.yaml" --config "$B/builder.yaml" \
		--config "$D/build-$c.yaml" --limit-state-actor-target=$c > "$D/build-$c.log" 2>&1 || fail "STATE_BUILD_FAIL $c" "$D/build-$c.log"
done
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
arm() {
	local out=$D/res-$2 cfg=$D/cfg-$2.yaml
	idle
	sudo -n rm -rf "${out:?}" "${D:?}/overlay" && mkdir -p "$out" "$D/overlay"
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
    tmp_datadir: $D/overlay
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
	BENCHMARKOOR_RUNNER_CLEANUP_ON_START=false timeout "${4:-6h}" sudo -n "$LAUNCHER" "$CPUSET" run \
		--config "$B/global.yaml" --config "$B/runner.yaml" --config "$C/global.yaml" --config "$D/runner-$2.yaml" \
		--config "$D/clients-$2.yaml" --config "$cfg" --limit-instance-id "$1-bal-full" > "$D/run-$2.log" 2>&1
	echo "=== $2 rc=$? $(summary "$D/run-$2.log") $(date -u +%T)"
	sudo -n rm -rf "${D:?}/overlay"
}

SMOKE=${SMOKE:-$(find "$FX" -name '*.json' -path '*blockchain_tests*' ! -path '*/.meta/*' | sort | head -1 | xargs basename | sed 's/\.json$//')}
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
python3 run/stateactor-csv.py "$D" $ok || fail CSV_FAIL
echo STATEACTOR_DONE
