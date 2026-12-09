#!/usr/bin/env bash
# The engine's orbital physics against Basilisk (AVSLab's spacecraft simulation framework), on the Orekit
# comparison's cases where Basilisk has the same model: two-body, J2, J2 and drag in one atmospheric band, and a
# formation member's motion relative to its reference (the burn is not compared).
#
#   bench/external_comparison/basilisk/run.sh
#
# Needs Python 3.9+ and network access once: Basilisk 2.12.2 (the bsk wheel from PyPI) into a virtual environment
# in $BASILISK_CACHE (default ~/.cache/sse-basilisk). Runs under bench/guard.sh. A comparison, not a gate.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
OREKIT="$HERE/../orekit"
. "$REPO/bench/guard.sh"
CACHE="${BASILISK_CACHE:-$HOME/.cache/sse-basilisk}"
BV=2.12.2
if ! "$CACHE/venv/bin/python" -c "import Basilisk" 2>/dev/null; then
    python3 -m venv "$CACHE/venv"
    "$CACHE/venv/bin/pip" install -q "bsk==$BV"
fi
RUN="$REPO/runs/basilisk-comparison-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$OREKIT/oc_cases.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), Basilisk $("$CACHE/venv/bin/python" -c 'from Basilisk import __version__; print(__version__)'), run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'oc_cases:main(init:get_plain_arguments()), halt().' -extra "$RUN" 2>&1 | tee "$RUN/console.log"
"$CACHE/venv/bin/python" "$HERE/basilisk_propagate.py" "$RUN" < "$RUN/cases.txt" > "$RUN/basilisk.txt" 2> "$RUN/basilisk.log"
erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'oc_cases:main(["post" | init:get_plain_arguments()]), halt().' -extra "$RUN" basilisk.txt
python3 "$OREKIT/oc_compare.py" "$RUN" basilisk.txt "Basilisk $BV, RKF78, relative 1e-12, absolute ${BSK_ABS_TOL:-1e-6}, task step ${BSK_TASK_S:-60} s" | tee -a "$RUN/console.log"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
