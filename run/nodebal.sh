#!/usr/bin/env bash
# nodebal.sh [filter] [smoke filter]: BAL-on node tier. benchmarkoor newPayload Mgas/s over the Amsterdam fixtures that
# run/balfix.sh builds (BALFIX, default balfix/) for erigon and the pinned release images of the other clients in the BAL-mode
# setup of the ethpandaops/benchmarkoor-tests clients.yaml. Smoke every client on <smoke filter> (one test); a client that fails it is reported
# NOT_RUN and left out. Then <filter> in ORDER and reversed, then run/nodebal-csv.py into
# history/<UTC time>/{nodebal,passbal,versions}.csv. SMOKE_ONLY=1 stops after the smoke. Env: see run/node-lib.sh.
FILTER=${1:-value_150M} SMOKE=${2:-opcode_PUSH0-benchmark-gas-value_150M}
TIER=bal ORDER=${ORDER:-"erigon reth nethermind geth besu ethrex nimbus"} PASS_TIMEOUT=2h
declare -A IMG=(
	[reth]=ghcr.io/paradigmxyz/reth:v2.12.1@sha256:196fb068635d1364c58b8a0982ddcb975c6f04a0d74e0c6b47797e1b0e28586c
	[nethermind]=nethermind/nethermind:2.3.0@sha256:659265e18d98c0d0acd3876d54d2c5177f5a57b0ab18c8ede66c19a8292bbd6f
	[geth]=ethereum/client-go:v1.17.12@sha256:0574f31f1fa9b8327b59eea5ec347c4d3e9ea9ec63e958c8ed0c7a2c9d0a31e2
	[besu]=hyperledger/besu:26.12.1@sha256:48f37aeb4881bb69394928ae383b3255d0a5026158a83af37469ba32ad6350e3
	[ethrex]=ghcr.io/lambdaclass/ethrex:34.0.0@sha256:c087a0f61e851798f78cbc3c46d94027767c6286e205c3aaa945e9169fb9bd10
	[nimbus]=statusim/nimbus-eth1:v0.4.5@sha256:e5a7681c76c4c5d41cea911f9405ea63a59cc189a512d3af18c1aa483a526778)
# IMG_<client>=<image> overrides a pin (the weekly job passes each client's latest release).
for c in "${!IMG[@]}"; do v=IMG_$c; [ -z "${!v:-}" ] || IMG[$c]=${!v}; done
declare -A ARGS=(
	[erigon]="--exec.no-merge=true --exec.no-prune=true --exec.no-background-maintenance --experimental.parallel-commitment"
	[geth]="--cache.noprecompile --engine.maxreorgdepth=1024"
	[reth]="${RETH_ARGS:-}"
	[nethermind]="--FlatDb.Enabled=true --FlatDb.CompactionOffset=0 --FlatDb.MinReorgDepth=1024 --FlatDb.MaxReorgDepth=1024 --Blocks.ParallelExecution=true --Blocks.ParallelExecutionBatchRead=true --Blocks.PrecompileCacheMaxKilobytes=0"
	[besu]="--Xplugin-rocksdb-high-spec-enabled=true --Xbal-perfect-parallelization-enabled=true --Xbal-state-root-enabled=true"
	[ethrex]="--skip-genesis-validation --no-precompile-cache"
	[nimbus]="")
BALFIX=$(cd "$(dirname "$0")/.." && realpath -m "${BALFIX:-balfix}")
[ -d "$BALFIX/fixtures/blockchain_tests_engine_x" ] || { echo "no fixtures in $BALFIX: run run/balfix.sh first"; exit 1; }
. "$(dirname "$0")/node-lib.sh"
SOURCE="          local_fixtures_dir: $BALFIX
          local_genesis_dir: $BALFIX/genesis"
echo "filter=$FILTER smoke=$SMOKE fixtures=$BALFIX"
{
	echo 'fixtures,"EEST tests@v21.0.3 tests/benchmark/compute, filled for Amsterdam at 150M gas with the geth v1.17.12 t8n"'
	echo "erigon,$EV"
	[ -n "${ERUN64:-}" ] && echo "erigon-run64,$ERUN64"
	for c in $ORDER; do
		[ $c = erigon ] && continue
		r=${REF[$c]%@*} d=${REF[$c]##*@sha256:} v=VER_$c
		echo "$c,${!v:-${r##*:}@${d:0:12}}"
	done
	printf 'modes,"'
	for c in $ORDER; do printf '%s%s %s' "${sep:-}" $c "${ARGS[$c]:-defaults}"; sep="; "; done
	echo '"'
	echo 'missing,"8 of the 1237 tests are absent: EEST skips them at 150M gas (unchunkified_bytecode x7, bls12_pairing_uncachable with 24 pairs). The 5 blockhash tests each have their own genesis group, so the warm-up drop removes them"'
} > "$D/versions.csv"

instance_extra() {
	[ $1 = besu ] && cat << 'YML'
      environment:
        BESU_OPTS: "-Xms8g -Xmx8g -XX:+AlwaysPreTouch"
YML
	erigon_env $1
	# benchmarkoor's default nethermind command minus --Blocks.CachePrecompilesOnBlockProcessing and
	# --Merge.NewPayloadBlockProcessingTimeout, which nethermind master no longer accepts.
	if [ $1 = nethermind ]; then
		echo "      command:"
		for a in --datadir=/data --Network.DiscoveryPort=0 --Network.MaxActivePeers=0 --Init.DiscoveryEnabled=false \
			--Sync.MaxAttemptsToUpdatePivot=0 --Network.ExternalIp=127.0.0.1 --JsonRpc.Enabled=true --JsonRpc.Host=0.0.0.0 \
			--JsonRpc.Port=8545 --JsonRpc.EnabledModules=Net,Eth,Consensus,Subscribe,Web3,Admin,Debug,Rpc,Health,TxPool \
			--JsonRpc.Timeout=600000 --JsonRpc.JwtSecretFile=/tmp/jwtsecret --JsonRpc.EngineHost=0.0.0.0 --JsonRpc.EnginePort=8551 \
			--Metrics.Enabled=true --Metrics.ExposePort=8008 --config=none --HealthChecks.Enabled=true --Init.AutoDump=None \
			--Merge.TerminalTotalDifficulty=0; do echo "        - \"$a\""; done
	fi
	if [ -z "${ARGS[$1]:-}" ]; then echo "      extra_args: []"; else
		echo "      extra_args:"
		for a in ${ARGS[$1]:-}; do echo "        - \"$a\""; done
	fi
}
ok=""
for c in $ORDER; do
	if smoke $c "$SMOKE" 20m; then ok="$ok $c"; else
		sed "s/\x1b\[[0-9;]*m//g" "$D/run-smoke-$c.log" | grep -iE "error|fail|invalid|mismatch" | tail -8
		ls "$D"/res-smoke-$c/runs/*/container.log 2> /dev/null | head -1 | xargs -r tail -15
	fi
done
echo "SMOKE ok:$ok"
[ -n "$ok" ] || fail SMOKE_FAIL
[ -n "${SMOKE_ONLY:-}" ] && { echo NODEBAL_DONE; exit 0; }
passes "$FILTER" $ok
snapshot nodebal-csv.py "nodebal.csv passbal.csv" $ok
echo NODEBAL_DONE
