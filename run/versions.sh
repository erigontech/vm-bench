#!/usr/bin/env bash
# client,version of every installed tool, for the history snapshot.
cd "$(dirname "$0")/.."
echo "erigon,$(go list -m -f '{{.Version}}' github.com/erigontech/erigon)"
evm=${ERIGON_EVM:-$HOME/bin/erigon-evm}
[ -x "$evm" ] && echo "erigon-evm,$(cat "$evm.version" 2>/dev/null || "$evm" --version 2>/dev/null | awk '{print $NF}')"
# Offset of the interpreter loop in its 64-byte line: the layout-sensitive files move with it (run/layout-sensitive.txt).
run=$( { nm "$evm" 2>/dev/null || go tool nm "$evm" 2>/dev/null; } | awk '/execution\/vm\.\(\*EVM\)\.run$/{print $1; exit}')
[ -x "$evm" ] && [ -n "$run" ] && echo "erigon-evm-run64,$((16#$run % 64))"
command -v evm >/dev/null && echo "geth,$(evm --version | awk '{print $NF}')"
command -v revme >/dev/null && echo "revme,$(cargo install --list 2>/dev/null | sed -n 's/^revme .*#\([0-9a-f]*\)).*/\1/p')"
command -v evm2 >/dev/null && echo "revm2,$(cargo install --list 2>/dev/null | sed -n 's/^evm2-cli .*#\([0-9a-f]*\)).*/\1/p')"
[ -x "${EVMONE:-}" ] && echo "evmone,$("$EVMONE" --version | awk '{print $2}')"
[ -x "${NETHTEST:-}" ] && echo "nethermind,$("$NETHTEST" --version)"
[ -x "${GEVM:-$HOME/bin/gevm-blocktest}" ] && echo "gevm,$(awk '/Giulio2002\/gevm/{print $2}' cmd/gevm-blocktest/go.mod)"
exit 0
