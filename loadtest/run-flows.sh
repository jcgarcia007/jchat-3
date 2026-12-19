#!/usr/bin/env bash
# JChat 3.0 — the flow matrix on the large seed (seed-scale.sql): venue, dms, feed, orders, realtime-dms, realtime × 10, 100, 500, 1000 VUs
# (30 s ramp + 90 s hold for the HTTP flows). LOCAL ONLY (run.sh / lib/common.js refuse anything that is not localhost).
#
#   bash loadtest/seed.sh --scale && bash loadtest/run-flows.sh            # everything
#   bash loadtest/run-flows.sh venue dms                                   # only those flows
#   LEVELS="10 100" bash loadtest/run-flows.sh feed                        # only those levels
# Same saturation rule as run-all.sh: a level with > 20 % failed requests (or < 50 % realtime joins) stops that flow.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/loadtest/results"; mkdir -p "$OUT"
FLOWS=("$@"); [ ${#FLOWS[@]} -eq 0 ] && FLOWS=(venue dms feed orders realtime-dms realtime)
export LOADTEST_USERS=10000 K6_NO_USAGE_REPORT=true
for s in "${FLOWS[@]}"; do
  for v in ${LEVELS:-10 100 500 1000}; do
    echo "=== $s @ $v VUs  ($(date +%H:%M:%S))"
    # the local gateway (Kong) can hang after a level that flooded it (dms @ 1000 did): restart it so the next flow starts clean
    if [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:54321/rest/v1/)" = "000" ]; then
      echo "local gateway not answering: restarting the Kong container" | tee -a "$OUT/saturated.txt"
      docker restart supabase_kong_jchat-local >/dev/null; sleep 10
    fi
    bash "$ROOT/loadtest/run.sh" "$s" "$v" 2>&1 | tail -1
    bad="$(python3 -c "
import json,sys
try: m=json.load(open('$OUT/$s-$v.json'))['metrics']
except Exception: print('nofile'); sys.exit()
print('yes' if m.get('http_req_failed',{}).get('value',0)>0.2 or m.get('realtime_join_ok',{}).get('value',1)<0.5 else 'no')")"
    if [ "$bad" != "no" ]; then echo "$s: saturated at $v VUs" | tee -a "$OUT/saturated.txt"; break; fi
    sleep 20
  done
done
