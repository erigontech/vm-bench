#!/usr/bin/env bash
# stateactor-build.sh <v2|v3> <client>: the upstream state-actor datadir of <client> (benchmarkoor-tests
# configs/datadirs/state-actor/<snap>/builder.yaml: its image, spec, seed, fork, gas limit and target size, the same argv
# benchmarkoor's builder passes) into $STATE/<snap>/<client>. A build never overlaps a measurement: it waits for a running
# vm-bench nightly or weekly, then holds the box lock (BOX_LOCK, default /tmp/n5bench.lock) while it runs, on the CPUs outside
# the lab cpuset with the lowest CPU and IO weight. The container name has no "benchmarkoor-" prefix, so the harnesses' orphan reaping
# leaves it alone. Ends with STATE_BUILD_DONE and the state root, which must equal the root in the fixtures' manifest.
# Env: STATE (default ~/sa/state), BT (benchmarkoor-tests checkout, default ~/sa/benchmarkoor-tests), BUILD_CPUS (default 0,1,2,8,9,10).
set -uo pipefail
S=${1:?v2|v3} C=${2:?client} STATE=${STATE:-$HOME/sa/state} BT=${BT:-$HOME/sa/benchmarkoor-tests}
Y=$BT/configs/datadirs/state-actor/$S/builder.yaml OUT=$STATE/$S/$C
val() { sed -n "s/^ *$1: *\"\{0,1\}\([^\" #]*\).*/\1/p" "$Y" | head -1; }
IMAGE=$(sed -n "s/^ *$C: *\(ghcr.io[^ ]*\).*/\1/p" "$Y" | head -1)
[ -n "$IMAGE" ] || { echo "no state-actor image for $C in $Y"; exit 1; }
mkdir -p "$STATE/$S"
SPEC=$STATE/$S/spec.yaml # the builder's inline spec, verbatim (a YAML round trip would turn the 0x addresses into numbers)
awk '/^    spec:$/{f=1;next} f && /^ {0,4}[^ #]/{f=0} f{print substr($0,7)}' "$Y" > "$SPEC"
grep -q '^entities:' "$SPEC" || { echo "no spec in $Y"; exit 1; }
[ -e "$OUT" ] && { echo "$OUT exists: remove it to rebuild"; exit 1; }
mkdir -p "$OUT"
for l in /tmp/vmbench.lock /tmp/vmbench-weekly.lock; do flock "$l" true; done
exec 8> "${BOX_LOCK:-/tmp/n5bench.lock}"; flock 8
N=sa-$S-$C
docker rm -f "$N" > /dev/null 2>&1
echo "build $S $C image=$IMAGE $(date -u +%T)"
docker run --name "$N" --user "$(id -u):$(id -g)" --cpuset-cpus "${BUILD_CPUS:-0,1,2,8,9,10}" --cpu-shares 2 --blkio-weight 10 \
	-v "$OUT:$OUT" -v "$SPEC:$SPEC:ro" "$IMAGE" --db="$OUT" --client="$C" --target-size="$(val target_size)" --spec="$SPEC" \
	--seed="$(val seed)" --fork="$(val fork)" --gas-limit="$(val gas_limit)"
rc=$?
echo "STATE_BUILD_DONE $S $C rc=$rc $(date -u +%T) $(du -sh "$OUT" | cut -f1) root=$(jq -r .result.state_root "$OUT/state-actor-manifest.json" 2> /dev/null)"
docker rm "$N" > /dev/null
exit $rc
