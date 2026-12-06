#!/usr/bin/env bash
# Phase 0, step 3: simulation throughput.
#
#   bench/simulation/run.sh [populations...]      default: 1000 10000 100000
#
# SSE_STEPS: clock steps measured per phase (default 10).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
POPS=("$@"); [ ${#POPS[@]} -gt 0 ] || POPS=(1000 10000 100000)
RUN="$REPO/runs/simulation-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/sim_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), populations ${POPS[*]}, run in $RUN"
# SSE_ERL_ARGS: more erl arguments, e.g. "-swarm metrics false"
read -r -a EXTRA <<< "${SSE_ERL_ARGS:-}"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin "${EXTRA[@]}" +P 4000000 \
    -eval '
        try sim_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "${SSE_STEPS:-10}" "${POPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|physics|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
