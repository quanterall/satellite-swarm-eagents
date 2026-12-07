#!/usr/bin/env bash
# The Phase 0 acceptance run (specification §20.2): the eight acceptance tests
# as one scenario, run twice from scratch for the replay comparison.
#
#   bench/acceptance/run.sh [population] [simulated hours]     default: 1000 24
#
# Writes runs/acceptance-<time>/report.json. Runs under bench/guard.sh.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
N="${1:-1000}"; H="${2:-24}"
RUN="$REPO/runs/acceptance-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN"
write_manifest "$RUN"
(cd "$REPO" && rebar3 as test compile >/dev/null)
echo "==> $(git -C "$REPO" rev-parse --short HEAD), $N satellites, $H simulated hours, run in $RUN"
guarded_run erl -noshell -pa "$REPO"/_build/test/lib/*/ebin -pa "$REPO"/_build/test/lib/swarm/test +P 4000000 \
    -eval '
        [Out, N, H] = init:get_plain_arguments(),
        try swarm_acceptance:run(#{n => list_to_integer(N), hours => list_to_integer(H)}) of
            R -> ok = file:write_file(Out, json:encode(R)),
                 #{passed := P, total := T} = R,
                 io:format("acceptance: ~p of ~p passed~n", [P, T]),
                 halt(case P =:= T of true -> 0; false -> 1 end)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$N" "$H" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|acceptance|guard)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
