#!/usr/bin/env bash
# The engine's orbital physics against PQCF's arbitrary-precision Taylor integrator (pr_check.erl).
#
#   PQCF_DIR=~/pqcf bench/pqcf_reference/run.sh
#
# PQCF_DIR: a checkout of github.com/quanterall/pqcf (only its pure-Erlang pq_mp and pq_jet are used:
# no Rust needed). Runs under bench/guard.sh. A few minutes. A regression gate: exits 2 when a check
# exceeds its limit (pr_check.erl, limits/0). Publish numbers only from a run on committed code
# (the manifest records whether the tree was clean).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"
: "${PQCF_DIR:?set PQCF_DIR to a checkout of github.com/quanterall/pqcf}"
RUN="$REPO/runs/pqcf-reference-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$PQCF_DIR/src/pq_mp.erl" "$PQCF_DIR/src/pq_jet.erl" "$HERE/pr_check.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), PQCF $(git -C "$PQCF_DIR" rev-parse --short HEAD 2>/dev/null || echo '?'), run in $RUN"
set +e
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'try pr_check:main(init:get_plain_arguments()) of _ -> halt(0)
           catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(3) end.' \
    -extra "$RUN/report.json" 2>&1 | tee "$RUN/console.log"
STATUS=${PIPESTATUS[0]}
set -e
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
# a regression gate: 0 every check within its limit, 2 a limit exceeded, 3 the run failed
exit "$STATUS"
