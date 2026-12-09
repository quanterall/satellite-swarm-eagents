#!/usr/bin/env bash
# Comparison B: eSE screening the real Starlink orbits against the other catalogued objects, and the maneuvers its
# rule would make at SpaceX's threshold, beside SpaceX's reported numbers (README.md).
#
#   CATALOG=~/.cache/sse-celestrak/<UTC stamp> bench/external_comparison/starlink/catalog.sh [WINDOWS (4)] [HOURS (6)]
#
# CATALOG: CelesTrak GP data (OMM JSON: active.json and the debris groups), fetched once (CelesTrak allows one download
# of a group per 2-hour update). Needs the sgp4 Python package in $SGP4_VENV (default ~/.cache/sse-sgp4/venv).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/bench/guard.sh"
: "${CATALOG:?set CATALOG to a directory of CelesTrak GP JSON files}"
VENV="${SGP4_VENV:-$HOME/.cache/sse-sgp4/venv}"
"$VENV/bin/python" -c "import sgp4" 2>/dev/null || { python3 -m venv "$VENV"; "$VENV/bin/pip" install -q sgp4==2.24; }
W="${1:-4}"; H="${2:-6}"
RUN="$REPO/runs/starlink-catalog-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin" "$RUN/gp"
write_manifest "$RUN"
cp "$CATALOG"/*.json "$RUN/gp/"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/screen_catalog.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), catalogue $(basename "$CATALOG"), $W windows of $H h, run in $RUN" | tee "$RUN/console.log"
"$VENV/bin/python" "$HERE/catalog_states.py" "$RUN/gp" "$RUN" "$W" "$H" | tee -a "$RUN/console.log"
guarded_run erl -noshell +P 4000000 -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'screen_catalog:main(init:get_plain_arguments()), halt().' -extra "$RUN" "$W" "$H.0" 2>&1 | tee -a "$RUN/console.log"
python3 - "$RUN" <<'PY'
import json, sys
d = sys.argv[1]
s = json.load(open(f"{d}/conjunctions.json"))["summary"]
json.dump(s | {"catalog": json.load(open(f"{d}/catalog.json"))}, open(f"{d}/report.json", "w"), indent=1)
PY
rm -f "$RUN"/window-*.txt
tar -czf "$RUN/gp.tar.gz" -C "$RUN" gp && rm -rf "$RUN/gp"
gzip -9 "$RUN/conjunctions.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
