#!/usr/bin/env bash
# calls-relay.sh: carries the eth_call CSVs from mn1:~/vm-bench-calls/out to n5:~/vm-bench-calls-in through the laptop, before the n5 nightly (19:30 UTC).
# Each box through its own ssh config entry: no agent forwarding, no keys copied. Files reach n5 first; only then mn1 moves them
# to out/sent/, so a failed run sends them again next time and a repeated run sends nothing.
set -euo pipefail
src=${CALLS_SRC:-mn1} dst=${CALLS_DST:-n5}
o=(-a -o BatchMode=yes -o ConnectTimeout=20 -o ForwardAgent=no)
files=$(timeout 60 ssh "${o[@]}" "$src" 'mkdir -p vm-bench-calls/out && cd vm-bench-calls/out && ls -1' | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{4}-[a-z0-9]+\.(csv|ver)$' | tr '\n' ' ' || true)
[ -n "$files" ] || { echo "calls-relay: nothing to send"; exit 0; }
timeout 300 ssh "${o[@]}" "$src" "cd vm-bench-calls/out && tar -cf - $files" | timeout 300 ssh "${o[@]}" "$dst" 'mkdir -p vm-bench-calls-in && tar -C vm-bench-calls-in -xf -'
timeout 60 ssh "${o[@]}" "$src" "cd vm-bench-calls/out && mkdir -p sent && mv $files sent/"
echo "calls-relay: sent $files"
