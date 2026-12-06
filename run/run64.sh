#!/usr/bin/env bash
# run64.sh <erigon binary>: offset of (*EVM).run in its 64-byte line; layout-sensitive numbers move with it (run/layout-sensitive.txt).
a=$( { nm "$1" 2>/dev/null || go tool nm "$1" 2>/dev/null; } | awk '/execution\/vm\.\(\*EVM\)\.run$/{print $1; exit}')
[ -n "$a" ] && echo $((16#$a % 64))
exit 0
