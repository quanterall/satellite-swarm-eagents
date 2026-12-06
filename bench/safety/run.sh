#!/usr/bin/env bash
# Phase 0, step 5: the Safety Validator under load.
#
#   bench/safety/run.sh [populations...]     default: 10000 100000
#
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB). The audit logs
# go to the run directory.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
POPS=("$@"); [ ${#POPS[@]} -gt 0 ] || POPS=(10000 100000)
RUN="$REPO/runs/safety-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin" "$RUN/audit"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/safety_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), populations ${POPS[*]}, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin +P 4000000 \
    -eval '
        try safety_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$RUN/audit" "${POPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
du -sh "$RUN/audit" | sed 's/^/audit logs: /'
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
