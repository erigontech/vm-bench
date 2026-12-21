# execpass.lib.sh (stand-in for n0's ~/bench/execpass.lib.sh): execpass <url> <csv> appends exec,over (µs per call) to each calls.sh row.
# Per row: a 15 s CPU profile of erigon (pprof on 127.0.0.1:6070) while wrk serves the row's call at 16 connections;
# exec = CPU under protocol.ApplyMessage, over = every other CPU of the process, both divided by the calls wrk got served.
# Needs R (repo), LOAD, LUA and PIN from calls-nightly-main.sh.
execpass() {
  local url=$1 csv=$2 tmp f rest at n ex ov
  tmp=$(mktemp -d)
  (cd "$R" && run/calls.py) > "$tmp/bodies"
  while IFS=, read -r -u 3 f rest; do
    at=$(cut -d, -f6 <<< "$rest")
    awk -F'\t' -v f="$f" -v at="$at" '$1 == f { print (at == "block" ? $2 : $3); exit }' "$tmp/bodies" > "$tmp/b"
    ex= ov=
    if [ -s "$tmp/b" ]; then
      curl -s -m 40 -o "$tmp/p" "http://127.0.0.1:6070/debug/pprof/profile?seconds=15" < /dev/null & local cp=$!
      n=$(taskset -c "$LOAD" wrk -t4 -c16 -d15s --timeout 30s -s "$LUA" "$url" -- "$tmp/b" < /dev/null 2> /dev/null | grep '^{' | jq '.requests - .status - .rpc_err')
      wait $cp
      # the eth_call path may enter through a wrapper of ApplyMessage: the largest cum under that name, never a sum
      read -r ex ov < <(go tool pprof -top -cum -unit=ms -nodefraction=0 "$tmp/p" 2> /dev/null < /dev/null | awk -v n="${n:-0}" '
        / of [0-9.]+ms total/ { for (i = 1; i <= NF; i++) if ($i == "total") t = $(i - 1) + 0 }
        /protocol\.ApplyMessage/ { c = $4 + 0; if (c > a) a = c }
        END { if (n > 0 && t > 0 && a > 0) printf "%.2f %.2f\n", a * 1000 / n, (t - a) * 1000 / n }') || true
    fi
    echo "$f,$rest${ex:+,$ex,$ov}"
  done 3< "$csv" > "$tmp/out"
  mv "$tmp/out" "$csv"
  rm -r "$tmp"
}
