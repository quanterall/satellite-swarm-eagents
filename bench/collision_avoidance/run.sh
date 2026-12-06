#!/usr/bin/env bash
# Collision avoidance for a cluster of 10 (ca_bench.erl).
#
#   bench/collision_avoidance/run.sh [satellites] [cases...]   default: 1000 nominal short propulsion battery
#
# SSE_PLANES_PER_SHELL (default 72): a cluster of 10 needs 10 satellites in a plane (1,000: use 12).
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"
N="${1:-1000}"; shift || true
CASES=("$@"); [ ${#CASES[@]} -gt 0 ] || CASES=(nominal short propulsion battery)
RUN="$REPO/runs/collision-avoidance-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/ca_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), $N satellites, ${SSE_PLANES_PER_SHELL:-72} planes per shell, ${CASES[*]}, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin +P 4000000 \
    -eval 'try ca_bench:main(init:get_plain_arguments()) of _ -> halt(0)
           catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$N" "${CASES[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard)|rror' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
