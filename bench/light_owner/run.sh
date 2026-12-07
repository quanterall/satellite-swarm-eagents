#!/usr/bin/env bash
# Phase 0, step 2: measure the light satellite owner (apps/swarm).
#
#   bench/light_owner/run.sh [steps...]     default steps: 1000 10000 100000
#
# Compiles this repository, starts a node with the swarm application only
# (no eagent, no model, no network), grows it to each population and writes
# runs/light-owner-<time>/report.json.
# SSE_ERL_ARGS: more erl arguments, e.g. "-swarm partitions 128".
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
STEPS=("$@"); [ ${#STEPS[@]} -gt 0 ] || STEPS=(1000 10000 100000)

RUN="$REPO/runs/light-owner-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/swarm_bench.erl"
read -r -a EXTRA <<< "${SSE_ERL_ARGS:-}"

echo "==> $(git -C "$REPO" rev-parse --short HEAD), steps ${STEPS[*]}, run in $RUN${SSE_ERL_ARGS:+, erl $SSE_ERL_ARGS}"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin "${EXTRA[@]}" +P 4000000 \
    -eval '
        try swarm_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "${STEPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
