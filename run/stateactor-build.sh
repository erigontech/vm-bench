#!/usr/bin/env bash
# stateactor-build.sh <v2|v3|v4> <client>...: the upstream state-actor datadir of each <client> (benchmarkoor-tests
# configs/datadirs/state-actor/<snap>/builder.yaml: its image, spec, seed, fork, gas limit and target size, the same argv
# benchmarkoor's builder passes) into $STATE/<snap>/<client>; several clients build in parallel. A build never overlaps a measurement: it runs only while it holds
# the box lock (BOX_LOCK, default /tmp/n5bench.lock), and while the vm-bench nightly, weekly or state-actor weekly holds its lock it pauses the
# container and lets the box lock go (the nightly takes the box lock too), resuming after. CPUs outside the lab cpuset, the
# lowest CPU and IO weight. The container name has no "benchmarkoor-" prefix, so the harnesses' orphan reaping
# leaves it alone. v4 lives on an XFS volume (run/stateactor-mount.sh). Ends with STATE_BUILD_DONE and the state root per client, which must equal the root in the fixtures' manifest.
# Env: WAIT_MAX (seconds to wait for the box lock, default 86400), STATE (default ~/sa/state), BT (benchmarkoor-tests checkout, default ~/sa/benchmarkoor-tests), BUILD_CPUS (default 0,1,2,8,9,10).
set -uo pipefail
S=${1:?v2|v3|v4} STATE=${STATE:-$HOME/sa/state} BT=${BT:-$HOME/sa/benchmarkoor-tests}
shift; CS=${*:?client}
Y=$BT/configs/datadirs/state-actor/$S/builder.yaml
val() { sed -n "s/^ *$1: *\"\{0,1\}\([^\" #]*\).*/\1/p" "$Y" | head -1; }
[ $S = v2 ] || [ $S = v3 ] || "$(dirname "$0")/stateactor-mount.sh" "$STATE/$S" || exit 1
img() { sed -n "s/^ *$1: *\(ghcr.io[^ ]*\).*/\1/p" "$Y" | head -1; }
for C in $CS; do
	[ -n "$(img $C)" ] || { echo "no state-actor image for $C in $Y"; exit 1; }
	[ -e "$STATE/$S/$C" ] && { echo "$STATE/$S/$C exists: remove it to rebuild"; exit 1; }
done
mkdir -p "$STATE/$S"
SPEC=$STATE/$S/spec.yaml # the builder's inline spec, verbatim (a YAML round trip would turn the 0x addresses into numbers)
awk '/^    spec:$/{f=1;next} f && /^ {0,4}[^ #]/{f=0} f{print substr($0,7)}' "$Y" > "$SPEC"
grep -q '^entities:' "$SPEC" || { echo "no spec in $Y"; exit 1; }
held() { # the nightly or weekly runs: read /proc/locks (a flock probe at 19:30 would make the nightly's flock -n skip)
	local f i
	for f in /tmp/vmbench.lock /tmp/vmbench-weekly.lock; do # not vmbench-sa.lock: the state-actor weekly runs this build itself
		[ -e $f ] || continue; i=$(stat -c %i $f)
		awk -v i=$i '$2 != "->" {split($6, a, ":"); if (a[3] == i) f = 1} END {exit !f}' /proc/locks && return 0
	done
	return 1
}
box() { exec 8> "${BOX_LOCK:-/tmp/n5bench.lock}"; flock -n 8 || { exec 8>&-; return 1; }; } # take the box lock, or fail
t0=$SECONDS
until ! held && box; do [ $((SECONDS - t0)) -lt ${WAIT_MAX:-86400} ] || { echo "BOX_LOCK_TIMEOUT"; exit 1; }; sleep 30; done
bf=$(val base_fee) N=()
for C in $CS; do
	OUT=$STATE/$S/$C IMAGE=$(img $C) && mkdir -p "$OUT" && N+=(sa-$S-$C)
	docker rm -f "sa-$S-$C" > /dev/null 2>&1
	echo "build $S $C image=$IMAGE $(date -u +%T)"
	docker run -d --name "sa-$S-$C" --user "$(id -u):$(id -g)" --cpuset-cpus "${BUILD_CPUS:-0,1,2,8,9,10}" --cpu-shares 2 --blkio-weight 10 \
		-v "$OUT:$OUT" -v "$SPEC:$SPEC:ro" "$IMAGE" --db="$OUT" --client="$C" --target-size="$(val target_size)" --spec="$SPEC" \
		--seed="$(val seed)" --fork="$(val fork)" --gas-limit="$(val gas_limit)" ${bf:+--base-fee=$bf} > /dev/null || exit 1
	docker logs -f "sa-$S-$C" > "$STATE/$S/build-$C.log" 2>&1 8>&- & # 8>&-: a child holding the box-lock fd keeps the lock after the pause lets it go
done
trim() { [ $S = v2 ] || [ $S = v3 ] || sudo -n fstrim "$STATE/$S"; } # the sparse XFS file keeps deleted blocks until trimmed
running() { for n in "${N[@]}"; do [ "$(docker inspect -f '{{.State.Running}}' "$n" 2> /dev/null)" = true ] && return 0; done; return 1; }
on=1 k=0
while running; do
	[ $((++k % 60)) = 0 ] && trim
	if [ $on = 1 ] && held; then for n in "${N[@]}"; do docker pause "$n" > /dev/null 2>&1; done; exec 8>&-; on=0; echo "paused for the nightly/weekly $(date -u +%T)"
	elif [ $on = 0 ] && ! held && box; then for n in "${N[@]}"; do docker unpause "$n" > /dev/null 2>&1; done; on=1; echo "resumed $(date -u +%T)"; fi
	sleep 10
done
trim
rc=0
for C in $CS; do
	r=$(docker wait "sa-$S-$C"); [ "$r" = 0 ] || rc=1
	echo "STATE_BUILD_DONE $S $C rc=$r $(date -u +%T) $(du -sh "$STATE/$S/$C" | cut -f1) root=$(jq -r .result.state_root "$STATE/$S/$C/state-actor-manifest.json" 2> /dev/null)"
	docker rm "sa-$S-$C" > /dev/null
done
wait
exit $rc
