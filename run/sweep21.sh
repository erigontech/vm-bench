# sweep21.sh (stand-in for n0's ~/fair4/sweep21.sh, sourced with SWEEP_LIB=1): what calls-nightly-main.sh uses from it.
# mn1: 8 cores x 2 SMT, cpu i and i+8 are siblings; erigon on cores 2-7, wrk on cores 0-1.
MEM=${MEM:-64G} SRV=${SRV:-2-7,10-15} LOAD=${LOAD:-0-1,8-9} EP=${EP:-8945}
wait_stable() { # wait_stable <port>: until the node at <port> answers eth_blockNumber, at most 20 min
  local i
  for i in $(seq 240); do
    curl -s -m 5 -H 'Content-Type: application/json' --data '{"jsonrpc":"2.0","id":1,"method":"eth_blockNumber","params":[]}' "http://127.0.0.1:$1/" | grep -q '"result"' && return 0
    sleep 5
  done
  return 1
}
erigon_down() { systemctl --user stop erigon-bench 2> /dev/null; wait "${ERUN:-}" 2> /dev/null || true; }
