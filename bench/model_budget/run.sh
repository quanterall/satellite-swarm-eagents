#!/usr/bin/env bash
# Phase 0, step 6: an anomaly burst against the model budget.
#
#   bench/model_budget/run.sh [populations...] [fractions...]
#       default: 100000 0.01 0.1      (fractions are written with a dot)
#
# SSE_MODEL_DELAY_MS: the fake model's answer time (default 2000). No real model is called.
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
ARGS=("$@"); [ ${#ARGS[@]} -gt 0 ] || ARGS=(100000 0.01 0.1)
RUN="$REPO/runs/model-budget-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/budget_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), ${ARGS[*]}, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin +P 4000000 \
    -eval '
        try budget_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "${SSE_MODEL_DELAY_MS:-2000}" "${ARGS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
