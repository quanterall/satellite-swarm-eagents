#!/usr/bin/env bash
# Phase 0, step 4: the hierarchy of managers.
#
#   bench/hierarchy/run.sh [populations...]     default: 10000 100000
#
# SSE_FANOUT: each manager's fanout_limit (default 1000).
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
POPS=("$@"); [ ${#POPS[@]} -gt 0 ] || POPS=(10000 100000)
RUN="$REPO/runs/hierarchy-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/hier_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), populations ${POPS[*]}, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin +P 4000000 \
    -eval '
        try hier_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "${SSE_FANOUT:-1000}" "${POPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
