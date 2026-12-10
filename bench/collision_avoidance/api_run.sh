#!/usr/bin/env bash
# api_run.sh SCENARIO PARAMS_JSON SIM_H OUT: one run of the engine with its HTTP interface, locally (port 18610, no
# token), until SIM_H simulated hours, then paused. Saved: OUT.json (the run's conjunctions, or formations),
# OUT.status.json, OUT.events.json (burns, coordination, plans and returns). The harness behind the train and
# collision measurements of docs/results/phase3-collision-avoidance.md; whenshow.py OUT.json summarises a train.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"
LOG="${OUT_LOG:-/dev/null}"
(SWARM_API_AUTH=off SWARM_API_PORT=18610 timeout 900 erl -noshell +P 4000000 -pa _build/default/lib/*/ebin \
    -eval '{ok,_} = application:ensure_all_started(swarm_api), receive after infinity -> ok end.' > "$LOG" 2>&1 &)
for i in $(seq 1 30); do sleep 1; curl -s -o /dev/null http://127.0.0.1:18610/v1/health && break; done
U=http://127.0.0.1:18610/v1
curl -s -X POST $U/runs -d "{\"scenario_id\":\"$1\",\"params\":$2}" > /dev/null
R=$(curl -s $U/runs | python3 -c 'import json,sys; print(json.load(sys.stdin)["runs"][0]["run_id"])')
T0=$(date +%s)
while true; do
  S=$(curl -s "$U/runs/$R/status" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("sim_time_ns") or 0)')
  python3 -c "import sys; sys.exit(0 if $S >= $3*3.6e12 else 1)" && break
  [ $(( $(date +%s) - T0 )) -gt 800 ] && echo "timeout at sim $S" && break
  sleep 0.5
done
curl -s -X POST $U/runs/$R/pause > /dev/null
curl -s "$U/runs/$R/status" > $4.status.json
curl -s "$U/runs/$R/events?types=command_decided,conjunction_coordinated,conjunction_planned,conjunction_returning,conjunction_returned&limit=5000" > $4.events.json
case $1 in formation) curl -s "$U/runs/$R/formations" > $4.json;; collision) curl -s "$U/runs/$R/conjunctions" > $4.json;; esac
echo "$4: wall $(( $(date +%s) - T0 )) s, paused at sim $(python3 -c "import json; print(round(json.load(open('$4.status.json'))['sim_time_ns']/3.6e12,3))") h"
pid=$(ss -ltnpH 'sport = :18610' | grep -o 'pid=[0-9]*' | head -1 | cut -d= -f2); [ -n "$pid" ] && kill $pid; sleep 3
