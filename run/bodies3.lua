-- bodies3.lua (stand-in for n0's ~/bench/bodies3.lua): wrk script for run/calls.sh and calls-nightly-main.sh.
-- wrk ... -s bodies3.lua URL -- FILE: POSTs the JSON-RPC bodies of FILE, one per line, round robin.
-- done() prints one JSON line: requests, status (non-2xx), rpc_err (a top-level "error":{ object), duration_us, p50_us, p99_us.
local threads = {}
function setup(thread) table.insert(threads, thread) end
function init(args)
  bodies, i, rpc_err = {}, 0, 0
  for l in io.lines(args[1]) do if #l > 0 then bodies[#bodies + 1] = l end end
  wrk.method, wrk.headers["Content-Type"] = "POST", "application/json"
end
function request() i = i % #bodies + 1; return wrk.format(nil, nil, nil, bodies[i]) end
function response(status, headers, body) if body:find('"error":{', 1, true) then rpc_err = rpc_err + 1 end end
function done(summary, latency, requests)
  local e = 0
  for _, t in ipairs(threads) do e = e + t:get("rpc_err") end
  io.write(string.format('{"requests":%d,"status":%d,"rpc_err":%d,"duration_us":%d,"p50_us":%d,"p99_us":%d}\n',
    summary.requests, summary.errors.status, e, summary.duration, latency:percentile(50), latency:percentile(99)))
end
