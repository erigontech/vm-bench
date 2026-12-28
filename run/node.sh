#!/usr/bin/env bash
# node.sh [filter] [smoke filter]: node tier. benchmarkoor newPayload Mgas/s over the Osaka fixtures that FORK=Osaka run/balfix.sh
# builds (NODEFIX, default balfix-osaka/: EEST tests@v21.0.3 tests/benchmark/compute, engine_x, a genesis per group, small state) for erigon and the pinned release images of reth, nethermind, geth and ethrex, one fresh container per client
# and pass. Smoke every client on <smoke filter> (one test; stops unless every client passes it), then <filter> in ORDER and
# reversed, then run/node-csv.py into history/<UTC time>/{node,pass,versions}.csv. Env: see run/node-lib.sh.
FILTER=${1:-value_150M} SMOKE=${2:-absent_accounts_False-opcode_BALANCE-benchmark-gas-value_150M}
TIER=node ORDER=${ORDER:-"erigon reth nethermind geth ethrex"}
declare -A IMG=(
	[reth]=ghcr.io/paradigmxyz/reth:v2.7.0@sha256:a7f059d470878a5a59f3c575f3fc81b536d0d2d56d7a1cbed73e717a4f766336
	[nethermind]=nethermind/nethermind:2.2.0@sha256:5cc0061e6a317e9249e1e1f537a0a40a2036525c62f1cb250943432f4c000a38
	[geth]=ethereum/client-go:v1.17.8@sha256:abf3605177f8bdcfce436985a8054cca4ae59256323a4ffb72c56c04f3d1fadd
	[ethrex]=ghcr.io/lambdaclass/ethrex:33.0.0@sha256:65ef0d4714f33ba758b75d8f51e238cb188c85fe1cfd5126f42c7f97e36634f0)
# IMG_<client>=<image> overrides a pin (the weekly job passes each client's latest release).
for c in "${!IMG[@]}"; do v=IMG_$c; [ -z "${!v:-}" ] || IMG[$c]=${!v}; done
# EEST precompile tests repeat one input: every client runs with its precompile result cache off (reth's benchmarkoor default already is).
declare -A ARGS=([nethermind]="--Blocks.PrecompileCacheMaxKilobytes=0" [geth]="--cache.noprecompile" [ethrex]="--no-precompile-cache")
NODEFIX=$(cd "$(dirname "$0")/.." && realpath -m "${NODEFIX:-balfix-osaka}")
[ -d "$NODEFIX/fixtures/blockchain_tests_engine_x" ] || { echo "no fixtures in $NODEFIX: run FORK=Osaka run/balfix.sh first"; exit 1; }
. "$(dirname "$0")/node-lib.sh"
SOURCE="          local_fixtures_dir: $NODEFIX
          local_genesis_dir: $NODEFIX/genesis"
echo "filter=$FILTER smoke=$SMOKE fixtures=$NODEFIX"
{
	echo 'fixtures,"EEST tests@v21.0.3 tests/benchmark/compute, filled for Osaka at 150M gas with the geth v1.17.12 t8n"'
	echo "erigon,$EV"
	[ -n "${ERUN64:-}" ] && echo "erigon-run64,$ERUN64"
	for c in $ORDER; do [ $c = erigon ] || { r=${REF[$c]%@*}; echo "$c,${r##*:}"; }; done
	printf 'modes,"'
	for c in $ORDER; do printf '%s%s %s' "${sep:-}" $c "${ARGS[$c]:-defaults}"; sep="; "; done
	echo '"'
} > "$D/versions.csv"
instance_extra() {
	erigon_env $1
	[ -n "${ARGS[$1]:-}" ] || return 0
	echo "      extra_args:"
	for a in ${ARGS[$1]}; do echo "        - \"$a\""; done
}

bad="" ok=""
for c in $ORDER; do
	if smoke $c "$SMOKE"; then ok="$ok $c"; else bad="$bad $c"; fi
done
[ -n "$ok" ] || fail "SMOKE_FAIL$bad" "$D/run-smoke-${bad##* }.log"
ORDER=${ok# }
echo SMOKE_OK
passes "$FILTER" $ORDER
snapshot node-csv.py "node.csv pass.csv" $ORDER
echo NODE_DONE
[ -z "$bad" ] || { echo "NOT_RUN$bad"; exit 1; }
