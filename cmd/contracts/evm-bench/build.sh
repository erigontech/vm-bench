#!/usr/bin/env bash
# Compiles src/ (ziyadedher/evm-bench 994942c07a6716fe6058ef23cef153b3f7b0d66d, benchmarks/) with solc --optimize, as evm-bench does, and
# writes each benchmark as a state test here. Its snailtracer needs solc 0.4.26 and is not built.
set -euo pipefail
cd "$(dirname "$0")"
t=$(mktemp -d)
for b in erc20/approval-transfer:ERC20ApprovalTransfer erc20/mint:ERC20Mint erc20/transfer:ERC20Transfer ten-thousand-hashes:TenThousandHashes; do
	d=${b%%:*} c=${b##*:}
	solc --optimize --bin -o "$t" --overwrite "src/benchmarks/$d/$c.sol"
	(cd .. && go run . deploy "$t/$c.bin" 30627b7c) > "$(echo "${d##*/}" | tr - _).json"
done
solc --version | tail -1
