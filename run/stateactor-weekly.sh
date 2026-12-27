#!/usr/bin/env bash
# Weekly state-actor tier: the four state-actor-v4 suites of the public Lab (run/stateactor.sh, erigon vs reth, two passes),
# each into history/<stamp>/sa-<suite>.csv (test,client,Mgas/s) with its versions.csv lines, then the page.
# Sunday 01:00 UTC: the Saturday nightly ends ~00:15, Sunday has no weekly, the four suites take ~14 h, and UNTIL (default
# 16:00 UTC) stops the last arm before the 16:00 hot-key job and the 19:30 nightly. Shortest suites first, so a cut-off loses the longest one.
# crontab: 0 1 * * 0 flock -n /tmp/vmbench-sa.lock ~/vm-bench/run/stateactor-weekly.sh >> ~/vm-bench/stateactor-weekly.log 2>&1
# Env: SUITES, UNTIL (epoch seconds), ERIGON_SRC (default ~/sa/erigon) + ERIGON_REF (default main), NO_PUSH=1 (write the
# snapshot, commit nothing).
set -uo pipefail
cd "$(dirname "$0")/.."
export UNTIL=${UNTIL:-$(date -u -d 16:00 +%s)} ERIGON_SRC=${ERIGON_SRC:-$HOME/sa/erigon} ERIGON_REF=${ERIGON_REF:-main}
fails=() snap=history/$(date -u +%Y-%m-%dT%H%M)
echo "stateactor-weekly $(date -u +%FT%TZ)"
[ -n "${NO_PUSH:-}" ] || git pull -q --ff-only || fails+=("git pull")
for s in ${SUITES:-he-compute he-stateful gl-stateful gl-compute}; do
	n=sa-$s-$(date -u +%m%d%H%M)
	if NAME=$n run/stateactor.sh "$s"; then
		mkdir -p "$snap" && cp "results/stateactor/$n/stateactor.csv" "$snap/sa-$s.csv" && cat "results/stateactor/$n/versions.csv" >> "$snap/versions.csv"
	else
		fails+=("$s")
	fi
done
# As run/weekly.sh: commit the snapshot alone, rebase it onto main, rebuild the page on the merged tree, push; a rejected push
# drops only the page commit and tries again.
if [ -z "${NO_PUSH:-}" ] && [ -d "$snap" ]; then
	git checkout -q -- docs
	git add "$snap"
	if git -c user.name=vm-bench -c user.email=vm-bench@erigon.tech commit -q -m "state-actor: $(date -u +%F)"; then
		pushed=
		for i in 1 2 3; do
			git pull -q --rebase origin main || { git rebase --abort; fails+=("rebase"); break; }
			run/history.py
			git add docs && git -c user.name=vm-bench -c user.email=vm-bench@erigon.tech commit -q -m "page: $(ls history | tail -1)"
			git push -q origin HEAD:main && { pushed=1; break; }
			[[ $(git log -1 --format=%s) == page:* ]] && git reset -q --hard HEAD~1; sleep 30
		done
		[ -n "$pushed" ] || fails+=("push")
	fi
fi
echo "$(date -u +%FT%H:%MZ) $([ ${#fails[@]} = 0 ] && echo OK || printf 'FAILED %s; ' "${fails[@]}")"
