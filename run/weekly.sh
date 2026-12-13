#!/usr/bin/env bash
# Weekly: upgrade every other client to its latest release, record the versions, then measure the other clients in the tiers
# the nightly runs for erigon only (node BAL-on, sub-tests). The nightly EVM blocks tier runs every client and
# picks up the upgraded tools. A client that fails to upgrade or run is listed in ~/vm-bench-weekly.txt, which A1 reads; a node-tier
# smoke failure lands there (and in the self-check) as soon as it happens.
# crontab (Saturday 01:00 UTC): 0 1 * * 6 BENCH_LOCK=/tmp/bench.lock flock -n /tmp/vmbench-weekly.lock ~/vm-bench/run/weekly.sh >> ~/vm-bench/weekly.log 2>&1
set -uo pipefail
cd "$(dirname "$0")/.."
export PATH=$HOME/go/bin:$HOME/.cargo/bin:$HOME/.dotnet:$PATH DOTNET_ROOT=${DOTNET_ROOT:-$HOME/.dotnet}
export EVMONE=${EVMONE:-$HOME/evmone/bin/evmone} NETHTEST=${NETHTEST:-$HOME/nethtest/nethtest}
export LD_LIBRARY_PATH=$HOME/evmone/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export BENCHMARKOOR=${BENCHMARKOOR:-$HOME/vm-bench-tools/benchmarkoor}
export SMOKE_REPORT=$HOME/vm-bench-weekly.txt
report=$SMOKE_REPORT fails=()
echo "weekly $(date -u +%FT%TZ)" | tee "$report"
git pull -q --ff-only || fails+=("git pull")
latest() { curl -sfL "https://api.github.com/repos/$1/releases/latest" | jq -re .tag_name; }
# Progress goes to stderr: a step can redirect the stdout of its command into a results file.
step() { local what=$1; shift; echo "== $what" >&2; "$@" || { echo "FAILED $what" >&2; fails+=("$what"); return 1; }; }

# EVM tier tools (the nightly runs them)
up_geth() { local t; t=$(latest ethereum/go-ethereum) && go install "github.com/ethereum/go-ethereum/cmd/evm@$t"; }
up_revme() { local t; t=$(latest bluealloy/revm) && cargo install -q --locked --force --git https://github.com/bluealloy/revm --tag "$t" revme; }
# evmone from source with NATIVE=ON: x1.059 over the release binary (run/fairness.json, methodology point 3); cmake from pip --user
up_evmone() {
	local t src=$HOME/evmone-src tmp=$HOME/evmone.new; t=$(latest ethereum/evmone) || return 1
	git -C "$src" fetch -q --depth 1 origin tag "$t" && git -C "$src" checkout -q "$t" && rm -rf "${src:?}/build-native" "${tmp:?}" &&
		PATH=$HOME/.local/bin:$PATH cmake -S "$src" -B "$src/build-native" -DCMAKE_BUILD_TYPE=Release -DNATIVE=ON -DEVMONE_TESTING=ON -DCMAKE_INSTALL_PREFIX="$tmp" > /dev/null &&
		PATH=$HOME/.local/bin:$PATH cmake --build "$src/build-native" -j8 > /dev/null && PATH=$HOME/.local/bin:$PATH cmake --install "$src/build-native" > /dev/null &&
		echo "built with NATIVE=ON" > "$tmp/bin/evmone.build" &&
		LD_LIBRARY_PATH=$tmp/lib "$tmp/bin/evmone" --version > /dev/null && rm -rf "$HOME/evmone" && mv "$tmp" "$HOME/evmone"
}
# The release's global.json names the .NET SDK it needs. A NuGet advisory on a package the release pins is a warning here, not an
# error. The new build replaces the old one only if it runs with the options of run/subtests.sh.
up_nethtest() {
	local t src=$HOME/nethermind-src; t=$(latest NethermindEth/nethermind) || return 1
	[ -d "$src" ] || git clone -q https://github.com/NethermindEth/nethermind "$src" || return 1
	git -C "$src" fetch -q --tags origin && git -C "$src" checkout -q "$t" &&
		curl -sfSL https://dot.net/v1/dotnet-install.sh | bash -s -- --jsonfile "$src/global.json" --install-dir "$DOTNET_ROOT" --no-path > "$HOME/nethtest-build.log" 2>&1 &&
		rm -rf "$HOME/nethtest.new" &&
		(cd "$src" && dotnet build src/Nethermind/Nethermind.Test.Runner -c Release -o "$HOME/nethtest.new" "-p:WarningsNotAsErrors=NU1901%3BNU1902%3BNU1903%3BNU1904") >> "$HOME/nethtest-build.log" 2>&1 &&
		printf '%s\n' blocktests/eest/contract/fibonacci.json "" | "$HOME/nethtest.new/nethtest" -b --bal-sequential -x -j -n | jq -es 'length == 1 and (add | all(.pass))' > /dev/null &&
		rm -rf "$HOME/nethtest" && mv "$HOME/nethtest.new" "$HOME/nethtest"
}
step "geth evm upgrade" up_geth
step "revme upgrade" up_revme
step "evmone upgrade" up_evmone
step "nethtest upgrade" up_nethtest

# Node BAL-on: the newest image under each pinned devnet tag. The nightly measures node BAL-off for every client.
src=${ERIGON_MAIN:-$HOME/erigon-vmb-main}
for c in reth nethermind geth besu ethrex nimbus; do
	ref=$(sed -n "s/^\t\[$c\]=\([^@]*\)@.*/\1/p" run/nodebal.sh)
	[ -n "$ref" ] && export "IMG_$c=$ref"
done
step "BAL-on node tier (reth nethermind geth besu ethrex nimbus)" env ERIGON_SRC="$src" BALFIX="${BALFIX:-$HOME/bench/balfix}" ORDER="reth nethermind geth besu ethrex nimbus" run/nodebal.sh

# Sub-tests of the other clients; the nightly erigon run keeps their columns for 8 days.
if step "sub-tests (geth revme nethermind)" run/subtests.sh geth revme nethermind > results/st-weekly.csv 2> results/st-weekly.err; then
	step "sub-tests publish" run/subtests-publish.py results/st-weekly.csv "geth=geth $(evm --version | awk '{print $NF}')" \
		"revme=revm $(cargo install --list | sed -n 's/^revme .*tag=\([^#]*\).*/\1/p')" "nethermind=nethermind $("$NETHTEST" --version | awk '{print $NF}')" > /dev/null
fi
# Commit the snapshot alone, rebase it onto main, rebuild the page on the merged tree, push; a rejected push drops only the
# page commit and tries again. The snapshot commit is never dropped.
git checkout -q -- docs
git add history
if git -c user.name=vm-bench -c user.email=vm-bench@erigon.tech commit -q -m "weekly: other clients $(date -u +%F)"; then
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
while read -r _ _ tier c _; do fails+=("smoke $tier $c"); done < <(grep " SMOKE_FAIL " "$report")
verdict=$([ ${#fails[@]} = 0 ] && echo OK || printf 'FAILED %s; ' "${fails[@]}")
echo "$(date -u +%FT%H:%MZ) $verdict" | tee -a "$report"
