#!/usr/bin/env bash
# Phase 1's exit gate: a stable run, everything at once.
#
#   bench/stability/run.sh [satellites] [wall minutes] [procedures]   default: 10000 30 false
#   (procedures=true: station-keeping everywhere, and a v2 shadowed, canaried and promoted mid-run)
#
# Writes runs/stability-<time>/report.json and metrics.jsonl. Runs under bench/guard.sh.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
N="${1:-10000}"; M="${2:-30}"; P="${3:-false}"
RUN="$REPO/runs/stability-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/stability_bench.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), $N satellites, $M minutes, procedures $P, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin +P 4000000 \
    -swarm metrics_log "\"$RUN/metrics.jsonl\"" -swarm metrics_sample 2000 \
    -eval '
        try stability_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$N" "$M" "$P" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|stability|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
