# vm-bench

Results: **https://erigontech.github.io/vm-bench/** (EVM blocks tier nightly, other tiers when rerun).

Cross-client EVM and node benchmarks for erigon: where erigon is slower than other clients, and whether erigon's
`dbg` build (main + open PRs) regressed against main. Every number on the page can be rerun from this repository.

```
tier                what is timed                                         clients                          how to run
EVM blocks          EEST tests-benchmark@v0.0.9 150M blocks through each  erigon geth nethermind evmone    run/all.sh (nightly, run/nightly.sh)
                    client's blockchain-test tool, minus an empty-block twin revm revm2
EVM per sub-test    one 150M block per EEST sub-test, erigon builds       erigon builds, nethermind        run/subtests.sh, see "Per sub-test"
                    against each other
Node                benchmarkoor engine_newPayload Mgas/s, small state    erigon reth neth geth ethrex     run/node.sh, see "Node tier"
Node, BAL on        same on Amsterdam blocks with a block access list     + besu ethrex nimbus             run/nodebal.sh, see "BAL-on node tier"
State tests         mainnet transactions as EEST state tests              erigon (geth revm evmone neth)   make bench, run/<client>.sh
```

Each run writes one snapshot `history/<UTC time>/*.csv` (+ `versions.csv`); `run/history.py` turns all snapshots into
`docs/index.html`, the published page. Measure on a quiet Linux box, never a laptop, one run at a time under one lock
(`BENCH_LOCK`).

The Goal section at the top of the page is fetched, not measured: `run/winrate.py` (Lab mainnet newPayload wins per day,
missing days only) and `run/wins.py` (merged erigon PRs with a perf table, last 7 days) write `winrate.csv` and `wins.csv`;
the nightly runs both.

## State tests

Real mainnet transactions as [EEST state tests](https://github.com/ethereum/execution-spec-tests), to compare EVM implementations on the same work.

`fixtures/mainnet-edge-cases/` and `fixtures/mainnet-popular/` hold one state test per mainnet transaction: the prestate the transaction touched, the block environment, the signed transaction (`txbytes`, so no secret key) and the post-state root and logs hash. Every runner that reads the EEST state-test format can time them; this repository ships the erigon runner.

```
make bench                      # erigon, every fixture, go benchmark output
make bench ARGS='-bench Mainnet/4-'   # one fixture
make fetch TX=0xhash=label,... GROUP=mainnet-popular  # add mainnet transactions from an archive node (RPC=<url>, default drpc)
make fill TXREPLAY=<dir>        # rebuild fixtures/mainnet-edge-cases from erigon TxReplay fixtures
make fill-benchmarkoor PAYLOADS=<dir>   # rebuild fixtures/benchmarkoor from the benchmarkoor compute payloads
make refill                     # recompute every fixture's post state after a format change
run/all.sh                      # every installed runner, then the Mgas/s table
ERIGON=<sha|branch|dir> run/erigon.sh   # another erigon as column erigon-<ref>, compared against go.mod's
```

## Other clients

`run/<client>.sh` prints `fixture,client,ns` per transaction; `run/compare.py results/*.csv` turns the files into a Mgas/s table with each client's ratio to erigon. Each script's header says how to install its tool.

```
client      tool                           what the time covers
erigon      bench_test.go                  execution
geth        evm statetest --bench          execution
revme       revme statetest                execution
evmone      evmone test                    process wall time: load + execution
nethermind  nethtest                       process wall time: load + execution, benchmarkoor fixtures only
```

Wall-time numbers are only meaningful on the benchmarkoor fixtures (100 ms and up). nethtest derives the sender from `secretKey`, so it cannot run the mainnet fixtures, whose senders are real accounts; the benchmarkoor fixtures use the EEST test account instead.

`fixtures/benchmarkoor/` holds the compute-suite tests erigon runs slowest, listed in `fill/benchmarkoor_tests.txt`: the setup payloads of each test run on an empty state with funded senders, the state they leave is the prestate, and the first transaction of the benchmark block is the test. The payloads are signed for the devnet's chain id, so these fixtures carry the sender and no `txbytes`.

The erigon runner links erigon, which is LGPL-3.0; this repository is Apache-2.0.

## Fair cross-client numbers: EEST benchmark blocks

The comparable number on the page. Each client runs the same blockchain-test fixture through its own spec-test tool,
so nobody has to accept a benchmark patch and any team can rerun it from the public fixture tarball plus the binaries:

```
geth, erigon   evm blocktest <file>
revm           revme blockchaintest <file>
revm2           evm2 replay <file>   (RUSTFLAGS="-C target-cpu=znver4" cargo +nightly-2026-11-30 install --locked --git https://github.com/alloy-rs/evm2 --rev 96c645114740f0fbad1820ec9e19371f399a61b2 evm2-cli;
                nightly turns on its tail-call interpreter; target-cpu=native crashes rustc on the bench host)
nethermind     printf '%s\n' <file> <file> '' | nethtest -b --bal-sequential -x -j -n
evmone         evmone test <file>   (the release tag built with cmake -DNATIVE=ON, run/weekly.sh)
```

Why it is fair:

- The unit is big. A file is eight copies of one 150M-gas block from `tests-benchmark@v0.0.9`, run one after another in one
  process; setup is O(pre-state), execution is O(gas). A state-test harness fails on exactly this: a 50k-gas transaction
  against 50 ms of harness.
- Setup is subtracted, not estimated. Every file has a twin with the same genesis and one empty block (no
  transactions, the first block's environment); Mgas/s = gas / (T(file) − T(twin)), best of REPEAT runs. The empty block
  makes the twin pay each client's fixed cost of importing a block (header checks, system calls, root, fork choice),
  which a twin with no block skipped: for erigon about 1.4 ms per test, 8 tests per file. The twin time is kept in the CSV so the harness cost of each client stays
  visible. A result is grey when the twin is more than 30% of the run or the net time is under 100 ms.
- nethtest's dotnet start-up is ~3 s, so nethermind runs the file and the twin as the second input of one process,
  after a pass of one fixed unrelated block W (contract/fibonacci; contract/factorial for the fibonacci file):
  ms = T(W, file), twin = T(W, twin). Start-up and JIT warm-up cancel. W shares no code, txs or keys with the timed
  block, so nethermind's sender, code and keccak caches, which live for the whole process, never replay it. Its cells
  are grey only under 100 ms net.
- Everyone does the same work: parse the fixture, execute the block, compute the state root, check it. Runners that
  would execute a file's tests in parallel (nethtest, revme) see one block at a time; nethermind's BAL parallel
  execution is off.
- Same inputs as the EF's benchmarkoor and gas-repricing work, so the table can be cross-checked against their results.

What the groups mean: `instruction` and `scenario` are the EVM comparison. `precompile` repeats one input per block,
and geth and nethermind serve repeated precompile calls from a result cache, so that group compares caches, not
precompiles; it is shown but kept out of the hero.

`run/eest-select.py <fixtures dir> 150M 8`, then `run/eest-twin-empty.py` (geth's `evm` on PATH), builds `blocktests/eest/` and the twins from the tarball
(`fixtures_benchmark.tar.gz` of the execution-specs release `tests-benchmark@v0.0.9`, the version erigon's CI pins, sha256
`5aee5d1bf7430d5b6ca5b48269dd2a1fb0f9df39ac1e980bac9fc56ad403b8c7`);
`run/blocktest.sh <client>` prints `file,client,gas,ms,twin_ms`; `run/all.sh` includes it when `blocktests/eest/`
exists. The other two tiers on the page are honest about what they measure: the node tier is benchmarkoor
newPayload Mgas/s (erigon, reth, geth, nethermind, no evmone), the RPC tier is eth_call rps on one mainnet node,
erigon and reth only, as a regression tracker.

`contract/` holds the 16 contract workloads of [refcell/needlefish](https://github.com/refcell/needlefish)'s cross-EVM suite (docs/BENCHMARKS.md;
its 5 precompile workloads are covered by the EEST precompile files, its 4 loop workloads are not published), the same test format and runners:
cmd/contracts/needlefish/ holds the state tests needlefish runs, [alloy-rs/evm2](https://github.com/alloy-rs/evm2) `data/` at
`37fb326b91a76dd07308c703b3f3c85152a6230b` (needlefish's pinned commit; fibonacci is `fibonacci-calldata.json`, curve_stableswap is
`curve-stableswap-2pool.json`), MIT, notice in `cmd/contracts/needlefish/LICENSE`. The workload's caller gets a driver contract that calls the
contract with the workload's calldata in a loop, fails the block when a call fails and stores the hash of the output, so every client must return
the same output with the same gas; calls from other contracts to the driver stop at once, as at an account without code. About 12M gas per tx and
100M per block; in a workload that moves its own state (weth, curve_stableswap) the driver reverts each call, so every call starts from the prestate. They have their own mean.
Since 2026-12-06 also 10 more contract workloads of [alloy-rs/evm2](https://github.com/alloy-rs/evm2) `data/` at
`3f3238d4ec87b5f10afd02b44fed8a3693c4b7ef` (MIT, in `cmd/contracts/evm2/`; `onchain_lm_v2` is `onchain-lm-v2.json`). Five more of its
contract files are left out: a second call in the same state fails (entry_point_v0_7 also fails the first one, it needs tx.origin as caller), so a block
holds one call of 66k-346k gas, too short to time: aggregation_router_v6, entry_point_v0_7, uniswap_v4_pool_manager, universal_router, usdt.
Also the workloads of two older cross-EVM suites, the same way: `ipsilon_*` are the state tests of
[ipsilon/evm-benchmarks](https://github.com/ipsilon/evm-benchmarks) at `d8b88f4046a87d6b902378cef752591f95427b43` (`benchmarks/main` and
`benchmarks/micro`, Apache-2.0, in `cmd/contracts/ipsilon/`), one workload per labeled input, their London code run under Cancun;
`evmbench_*` are the Solidity benchmarks of [ziyadedher/evm-bench](https://github.com/ziyadedher/evm-bench) at
`994942c07a6716fe6058ef23cef153b3f7b0d66d` (GPL-3.0, sources and license in `cmd/contracts/evm-bench/`), compiled with `solc --optimize`
by `cmd/contracts/evm-bench/build.sh`, the state after the constructor as the prestate. Its snailtracer needs solc 0.4.26 and is not built.
`dos_jumpdest_24kb` (`go run . dos`) follows the adversarial row of [evmts/guillotine](https://github.com/evmts/guillotine) (all-JUMPDEST code
of 24576 bytes): 100 distinct contracts of `PUSH2 t JUMP` and then JUMPDESTs, t = 24575 - i so each has its own code hash, called warm round
robin by a hub contract, about 430000 calls in one block of 97M gas. A client that analyzes a code on every call scans 24 KB per call; one that
caches the analysis by code hash does not, so the row shows each client's jumpdest-analysis cache. Its prestate holds 2.4 MB of code, so its twin
checks the root after its empty block, or for clients without a trie one account, not a postState copy of the prestate.
Rebuild: `cd cmd/contracts && go run . needlefish ../../blocktests && go run . evm2 ../../blocktests && go run . ipsilon ../../blocktests ipsilon_ && go run . evm-bench ../../blocktests evmbench_ && go run . dos ../../blocktests`,
then `run/gevm-fixtures.py` and `run/eest-twin-empty.py`.

## Per sub-test

The EVM tier above times the first sub-test of each EEST file, eight copies; this one times every 150M sub-test of the
same tarball (one per opcode, input size or variant), one block per process. Same method: ms minus the no-block twin,
best of REPEAT (default 3), erigon with one exec worker, nethermind warm in one process. Arms run interleaved per
sub-test, so a drift of the machine hits every arm alike. List the erigon builds base first: the page compares every
later build with the first one, and the last one with nethermind.

```
run/subtests-split.py           # download tests-benchmark@v0.0.9 to testdata/, check its sha256, write blocktests/subtests/
mkdir -p results; run/subtests.sh main=<erigon evm binary> dbg=<erigon evm binary> nethermind > results/subtests.csv   # takes BENCH_LOCK
run/subtests-publish.py results/subtests.csv 'main=main <sha>' 'dbg=dbg <sha>'   # new history/<UTC time>/
run/history.py
```

An erigon evm binary is `make evm` in an erigon checkout (`build/bin/evm`). `geth` and `revme` are arms too, run as in
`run/blocktest.sh`; `CATS=precompile` runs one group.

## Node tier

Each client runs as a real node in docker and imports the same EEST benchmark blocks through the engine API;
[benchmarkoor](https://github.com/ethpandaops/benchmarkoor) times every `engine_newPayload` and the number is Mgas/s of
the test block. Linux with docker, Go, python3 and benchmarkoor at commit `3a17faa08a5c` built with
`make build-core` (binary `bin/benchmarkoor`):

```
FORK=Osaka run/balfix.sh         # -> balfix-osaka/
BENCHMARKOOR=<benchmarkoor>/bin/benchmarkoor ERIGON_SRC=<erigon checkout> CPUSET=<cores> NODEFIX=balfix-osaka run/node.sh
```

- Fixtures: `tests-benchmark@v0.0.11` is filled for Amsterdam only, so the Osaka set is filled here the way the BAL-on set is
  (see "BAL-on node tier"): `FORK=Osaka run/balfix.sh` downloads the published set, `FORK=Osaka FILL=1 run/balfix.sh`
  rebuilds it from execution-specs `tests@v21.0.3` `tests/benchmark/compute`, Osaka, 150M gas, t8n = go-ethereum
  `v1.17.12`, plus geth/besu/nethermind genesis files made from the `0x3366276940b877be` group of the
  `tests-benchmark@v0.0.9` `benchmark_genesis.tar.gz` (sha256 `cb545c1ed581920004ffded3a4ef73ec5f7e168fefbc1a2b6972e11cbe8beaa8`).
  Earlier nights ran the `tests-benchmark@v0.0.9` fixtures; history marks the switch as a fixture change.
- Clients: erigon is `make erigon` at the HEAD of a clean `ERIGON_SRC`, copied into
  `erigontech/erigon:main-8801f8e@sha256:fbefb6897887…` (Debian 13, glibc 2.41: build on a host with the same or an
  older glibc; the release images are Debian 12), or any image in `ERIGON_IMAGE`. reth v2.7.0, nethermind 2.2.0 and geth v1.17.8 are the release images,
  pinned by digest in `run/node.sh`; the run log prints the digest of every image it ran.
- Method: every client first runs one smoke test, and the run stops unless all pass it. Then every client runs the whole
  filter (default `value_150M`, the 150M-gas tests) in a fresh container, in the order erigon, reth, nethermind, geth and
  then reversed. The first test of every genesis group is a warm-up and is dropped. A cell is the mean of the two passes
  over the tests valid in all eight runs; `pass.csv` is each client's pass-2/pass-1 geomean, which should stay within 2%.
- Env: `CPUSET` (full cores with their SMT siblings, default none: the page uses three), `MEMORY` (default 32g),
  `ERIGON_LABEL=dbg` for a branch build, `WORK` (benchmarkoor cache, logs and raw results, default `results/node/`),
  `BENCH_LOCK`. The result lands in `history/<UTC time>/{node,pass,versions}.csv`; `run/history.py` puts it on the page.
- What it is: each client's default node, multi-core, on a small genesis state, so it measures execution plus the
  engine API and state-root path of a node. What it is not: the large-state number. A mainnet-sized state makes reads
  hit disk; that is benchmarkoor's stateful suite, not this tier.

## BAL-on node tier

The same harness on Amsterdam blocks, where every block carries a block-level access list (EIP-7928) and every client
runs in its BAL mode. No published release holds the benchmark tests filled for Amsterdam at 150M gas, so
`run/balfix.sh` downloads the published set (a vm-bench release asset, sha256 checked; not published yet for this set,
use `FILL=1` until it is); `FILL=1 run/balfix.sh` rebuilds it from execution-specs `tests@v21.0.3` (commit `391d8a05d5cb`),
`tests/benchmark/compute`, Amsterdam, 150M gas, t8n = go-ethereum `v1.17.12` (`d3ba1c855165`), plus geth/besu/nethermind
genesis files made from the `0x5b5dd186e71b56ce` group of the `tests-benchmark@v0.0.11` `benchmark_genesis.tar.gz`. The fill needs [uv](https://docs.astral.sh/uv/), takes hours and up to ~20 GB of RAM per
worker; the script ends with a digest of every test's fixture hash and fails if it differs from the published set.

```
run/balfix.sh                    # -> balfix/
BENCHMARKOOR=<benchmarkoor>/bin/benchmarkoor ERIGON_SRC=<erigon checkout> CPUSET=<cores> run/nodebal.sh
```

- Clients: erigon as above, with `--exec.no-merge=true --exec.no-prune=true --exec.no-background-maintenance
  --experimental.parallel-commitment`; reth, nethermind, geth, besu, ethrex and nimbus are the release images
  (reth v2.12.1, nethermind 2.3.0, geth v1.17.12, besu 26.12.1, ethrex 34.0.0, nimbus-eth1 v0.4.5) with the BAL-mode flags of
  [benchmarkoor-tests](https://github.com/ethpandaops/benchmarkoor-tests) `clients.yaml`, pinned by digest in
  `run/nodebal.sh`. `ORDER` picks the clients.
- Method: as the node tier, except that a client that fails the smoke test is left out (`NOT_RUN` in the log) and each
  client keeps the tests valid in both of its passes. Output: `history/<UTC time>/{nodebal,passbal,versions}.csv`.
- What it is: Amsterdam gas costs and BAL parallel execution on a small state. What it is not: comparable to the Osaka
  node tier cell by cell (Amsterdam reprices gas), and not the large-state number. 8 of the 1237 tests are absent: EEST
  skips them at 150M gas. The 5 blockhash tests each have their own genesis group, so the warm-up drop removes them.

## State-actor suites

The state-actor-v4 suites [benchmarkoor.core.ethpandaops.io/suites](https://benchmarkoor.core.ethpandaops.io/suites) lists,
run from the upstream [benchmarkoor-tests](https://github.com/ethpandaops/benchmarkoor-tests) configs (`BT_REF`, default
a50a05e), so erigon and reth are measured on the same blocks and the same state as there. One state serves all four:

| suite | `run/stateactor.sh` | context | fork | erigon |
|---|---|---|---|---|
| state-actor-v4-glamsterdam-compute-full | `gl-compute` | state-actor/v4/glamsterdam | amsterdam | main |
| state-actor-v4-glamsterdam-stateful-full | `gl-stateful` | state-actor/v4/glamsterdam | amsterdam | main |
| state-actor-v4-hegota-devnet-0-compute | `he-compute` | state-actor/v4/hegota-devnet-0 | bogota at 1 | clients.yaml image |
| state-actor-v4-hegota-devnet-0-stateful | `he-stateful` | state-actor/v4/hegota-devnet-0 | bogota at 1 | clients.yaml image |

```
ERIGON_SRC=<erigon checkout> ERIGON_REF=main run/stateactor.sh gl-compute    # ORDER="erigon reth" PASSES=2 by default
run/stateactor-weekly.sh                                                    # all four, snapshot, page (cron: Sunday 01:00 UTC)
```

- Trend: the Progress section gets one point per weekly run of the two glamsterdam suites (erigon main), computed by `run/history.py` from `history/*/sa-gl-*.csv`.
  Points before 2026-12-27 (`history/*T0002/sa-gl-stateful.csv`) are older mains measured on 2026-12-29, one pass each, with the reth results of 2026-12-27.
- Schedule: `run/stateactor-weekly.sh` from cron on Sunday 01:00 UTC
  (`0 1 * * 0 flock -n /tmp/vmbench-sa.lock ~/vm-bench/run/stateactor-weekly.sh >> ~/vm-bench/stateactor-weekly.log 2>&1`):
  the Saturday nightly ends around 00:15, Sunday has no weekly, and `UNTIL` (16:00 UTC) stops the last arm before the 16:00 hot-key job and the 19:30
  nightly. Shortest suite first (he-compute, he-stateful, gl-stateful, gl-compute). Each suite lands in
  `history/<stamp>/sa-<suite>.csv` (test,client,Mgas/s) with `sa-<suite>-*` lines in `versions.csv`; the page shows each
  suite's latest run and the self-check flags a suite older than 8 days.
- State: each client's own state-actor/v4 datadir (upstream `datadirs/state-actor/v4/builder.yaml`: seed 42, 350 GB target,
  genesis base fee 0), built by `run/stateactor-build.sh v4 erigon reth` (both clients in parallel; it holds
  `/tmp/n5bench.lock` and pauses while the nightly, weekly or this tier runs) into `$STATE/v4/<client>`. `$STATE/v4` is an XFS
  volume (`run/stateactor-mount.sh`: a sparse `$STATE/v4.xfs` on a loop device): the stateful suites recreate the container
  per test, and on XFS overlayfs copies reth's ~300 GB `mdbx.dat` up by reflink instead of copying it (on ext4 that copy ran
  past benchmarkoor's 120 s RPC wait). The fixtures expect the genesis state root in the release's
  `state-actor-manifest.json`; the datadir's own manifest must show the same root.
- Fixtures: the release the suite's runner file names, downloaded once into `$FX/<release>`.
- Run: the upstream run config (datadir, context, test-source runner and `clients.yaml` files, so the client flags are
  upstream's), then the lab overrides: overlayfs over the datadir instead of schelk, docker instead of podman, the lab cpuset
  `3,11,4,12,5,13,6,14,7,15` with the 3.6 GHz cpufreq lock and 32 GB, no live reporting or upload. Runs go through the cpufreq
  launcher `LAUNCHER` under `/tmp/n5bench.lock` and then `/tmp/bench.lock`. Other clients are the `clients.yaml` images
  pinned to the digest pulled at the start (the log prints it). What differs from the Lab is in `run/fairness.json` (`sa`).
- Hegota: erigon main has no `--override.bogota` (upstream runs erigontech/erigon#27974), so `he-*` run the erigon image the
  hegota-devnet-0 `clients.yaml` names, as the Lab does.
- Method: every client smokes one test, then `PASSES` passes over the suite in `ORDER` and reversed. A test counts for a
  client when it passed in every pass; `stateactor.csv` holds Mgas/s of the test block per test and client, and the log ends
  with the geomean over the tests every client passed.

## RPC workloads

`workloads/<name>/` is a request corpus anyone can replay against their own mainnet node: `requests.jsonl` (one
JSON-RPC body per line, block tags pinned to a block number), `rates` (the open-loop rate ladder) and a `README` with
the method shares and the blocks a node must hold. `run/rpc.sh <workload> <url> <client>` runs the ladder with vegeta
and prints `workload,client,rate,rps,p50_ms,p95_ms,p99_ms,err`; `run/rpc-workload.py` builds a new workload from a
vegeta targets file or a file of JSON-RPC bodies. Results from different machines compare on latency at equal rate and
on the knee rate, not on peak rps.
[`workloads/README.md`](workloads/README.md) lists the node flags each client needs, which workloads each client can
serve, and how to regenerate the QA workloads at a new block.
