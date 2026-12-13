#!/usr/bin/env bash
# client,version of every installed tool, for the history snapshot.
cd "$(dirname "$0")/.."
echo "erigon,$(go list -m -f '{{.Version}}' github.com/erigontech/erigon)"
evm=${ERIGON_EVM:-$HOME/bin/erigon-evm}
[ -x "$evm" ] && echo "erigon-evm,$(cat "$evm.version" 2>/dev/null || "$evm" --version 2>/dev/null | awk '{print $NF}')"
run=$([ -x "$evm" ] && run/run64.sh "$evm")
[ -n "$run" ] && echo "erigon-evm-run64,$run"
command -v evm >/dev/null && echo "geth,$(evm --version | awk '{print $NF}')"
command -v revme >/dev/null && echo "revme,$(cargo install --list 2>/dev/null | sed -n 's/^revme .*#\([0-9a-f]*\)).*/\1/p')"
command -v evm2 >/dev/null && echo "revm2,$(cargo install --list 2>/dev/null | sed -n 's/^evm2-cli .*#\([0-9a-f]*\)).*/\1/p')"
[ -x "${EVMONE:-}" ] && echo "evmone,$("$EVMONE" --version | awk '{print $2}')"
[ -x "${NETHTEST:-}" ] && echo "nethermind,$("$NETHTEST" --version | awk '{print $NF}')"
[ -x "${GEVM:-$HOME/bin/gevm-blocktest}" ] && echo "gevm,$(awk '/Giulio2002\/gevm/{print $2}' cmd/gevm-blocktest/go.mod)"
# a tuned build leaves <binary>.build next to it (run/fairness.json, methodology point 3)
for c in revm2:"$(command -v evm2)" evmone:"${EVMONE:-}"; do [ -s "${c#*:}.build" ] && echo "${c%%:*}-build,$(tr , ';' < "${c#*:}.build")"; done
[ -s blocktests/eest/.fixtures ] && echo "bt-fixtures,$(cat blocktests/eest/.fixtures)"
echo "host-cpu,$(lscpu | sed -n 's/^Model name: *//p' | head -1 | tr , ' ')"
echo "host-ram,$(free -g | awk '/^Mem:/{print $2 " GB"}')"
echo "host-kernel,$(uname -r)"
exit 0
