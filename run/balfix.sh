#!/usr/bin/env bash
# balfix.sh [out dir]: download (default) or, with FILL=1, build node-tier fixtures: EEST tests@v21.0.3 tests/benchmark/compute
# filled for FORK at 150M gas with the geth v1.17.12 t8n, plus geth/besu/nethermind genesis files for each pre-alloc group.
# FORK=Amsterdam (default, the BAL-on tier, out dir balfix/) or Osaka (the BAL-off tier, out dir balfix-osaka/). Prints the
# fixture digest and fails when it differs from the fork's published set (WANT).
# Needs git, go 1.25 or newer, uv, python3, curl; NPROC fill workers (default 3, up to ~20 GB RAM each).
set -euo pipefail
cd "$(dirname "$0")/.."
EEST_TAG=tests@v21.0.3 EEST_SHA=391d8a05d5cb182542ac7e7330c858b6ee03f990
GETH_SHA=d3ba1c855165511672968a391c4b51dbfc8db3a0 # go-ethereum v1.17.12
# pytest -k expression of the tests the set leaves out. None: the tests absent from a set are skipped by EEST itself at 150M gas
# (Amsterdam: 8 of 1237, bls12_pairing_uncachable with 24 pairs, unchunkified_bytecode x7: their setup does not fit the block).
K=""
# Per fork: the benchmark_genesis release whose group TEMPLATE gives the client configs, the digest of the set (WANT), and the
# published set, made from a FILL=1 output dir with `tar czf balfix.tgz -C balfix fixtures genesis` (empty: not published yet).
FORK=${FORK:-Amsterdam}
case $FORK in
Amsterdam)
	OUT=balfix
	GENESIS_URL=https://github.com/ethereum/execution-specs/releases/download/tests-benchmark%40v0.0.11/benchmark_genesis.tar.gz
	GENESIS_SHA256=e4adec4cb38b85082c2e97ed04e63e0cd1ef691d635efbf71ced26d3673c576a TEMPLATE=0x5b5dd186e71b56ce
	WANT="1229 13b70af78707150dc6f70fd677b7564ec5213e78dc08afe3d79635a6dbe592d6"
	RELEASE_URL=https://github.com/erigontech/vm-bench/releases/download/balfix-tests-v21.0.3/balfix.tgz
	RELEASE_SHA256=775ea60b11cea2a89d3da65037e0df00f2f104b17b48ef2860921068eae89a6b ;;
Osaka) # tests-benchmark@v0.0.11 has Amsterdam only; v0.0.9 is the last Osaka genesis release
	OUT=balfix-osaka
	GENESIS_URL=https://github.com/ethereum/execution-specs/releases/download/tests-benchmark%40v0.0.9/benchmark_genesis.tar.gz
	GENESIS_SHA256=cb545c1ed581920004ffded3a4ef73ec5f7e168fefbc1a2b6972e11cbe8beaa8 TEMPLATE=0x3366276940b877be
	# The test's expected gas leaves out the EIP-7702 refund for an authority that exists, which Osaka still pays: 8 tests fail their own gas check.
	K="not (test_auth_transaction and empty_authority_False)"
	WANT="1188 a47e33874433a643f02b3d11d043f5e2ba15db14b1d42fb20b79b9ca44039d89"
	RELEASE_URL=https://github.com/erigontech/vm-bench/releases/download/balfix-osaka-tests-v21.0.3/balfix-osaka.tgz
	RELEASE_SHA256=e703144e9c0db84a18d5359f16e41cdc1aa83b7168d319efad40a3e7669dbeb4 ;;
*) echo "FORK: Amsterdam or Osaka"; exit 1 ;;
esac
out=$(realpath -m "${1:-$OUT}") && W=$out.work
if [ -z "${FILL:-}" ]; then # the published set; FILL=1 rebuilds it from source instead
	[ -n "$RELEASE_URL" ] || { echo "no published $FORK set for $EEST_TAG yet: run FILL=1 $0"; exit 1; }
	mkdir -p "$W" && curl -sSfL -o "$W/balfix.tgz" $RELEASE_URL
	echo "$RELEASE_SHA256  $W/balfix.tgz" | sha256sum -c -
	rm -rf "$out" && mkdir -p "$out" && tar xzf "$W/balfix.tgz" -C "$out"
	got=$(python3 run/balfix-digest.py "$out/fixtures")
	echo "fixtures $got, published $WANT"
	[ "$got" = "$WANT" ]
	exit
fi
mkdir -p "$W"
[ -d "$W/execution-specs" ] || git clone -q --depth 1 --branch "$EEST_TAG" https://github.com/ethereum/execution-specs.git "$W/execution-specs"
[ "$(git -C "$W/execution-specs" rev-parse HEAD)" = $EEST_SHA ] || { echo "$W/execution-specs is not at $EEST_SHA"; exit 1; }
if [ ! -x "$W/evm" ]; then
	git init -q "$W/go-ethereum"
	git -C "$W/go-ethereum" fetch -q --depth 1 https://github.com/ethereum/go-ethereum.git $GETH_SHA
	git -C "$W/go-ethereum" checkout -q FETCH_HEAD
	(cd "$W/go-ethereum" && go build -o "$W/evm" ./cmd/evm)
fi
fill() { uv run fill --fork=$FORK --gas-benchmark-values 150 ./tests/benchmark/compute --evm-bin="$W/evm" \
	-n "${NPROC:-3}" --dist=worksteal --output "$W/fixtures" --no-html "$@"; }
rm -rf "$W/fixtures"
(
	cd "$W/execution-specs"
	uv sync --all-extras -q || uv sync -q
	fill --generate-pre-alloc-groups ${K:+-k "$K"}
	fill --use-pre-alloc-groups ${K:+-k "$K"}
)
rm -rf "$out" && mkdir -p "$out/fixtures"
cp -r "$W/fixtures/blockchain_tests_engine_x" "$out/fixtures/"
curl -sSfL -o "$W/benchmark_genesis.tar.gz" $GENESIS_URL
echo "$GENESIS_SHA256  $W/benchmark_genesis.tar.gz" | sha256sum -c -
mkdir -p "$W/tpl" && tar xzf "$W/benchmark_genesis.tar.gz" -C "$W/tpl" genesis/$TEMPLATE
python3 run/balfix-genesis.py "$out/fixtures" "$W/tpl/genesis/$TEMPLATE" "$out/genesis" $FORK
got=$(python3 run/balfix-digest.py "$out/fixtures")
echo "fixtures $got, published $WANT"
[ "$got" = "$WANT" ]
