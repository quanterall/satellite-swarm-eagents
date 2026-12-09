#!/usr/bin/env bash
# Comparison C: eSE's physics on real Starlink orbits, against CelesTrak's supplemental GP data (element sets fitted to
# SpaceX's own ephemerides) over 1 to 12 hours.
#
#   SUPGP=<starlink SupGP JSON> bench/external_comparison/starlink/supgp.sh [N (300)] [SEED (1)]
#
# SUPGP: fetched once (CelesTrak allows one download per 2 hours). Needs sgp4 in $SGP4_VENV (~/.cache/sse-sgp4/venv).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/bench/guard.sh"
: "${SUPGP:?set SUPGP to the starlink SupGP JSON file}"
VENV="${SGP4_VENV:-$HOME/.cache/sse-sgp4/venv}"
RUN="$REPO/runs/starlink-supgp-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin"
write_manifest "$RUN"
cp "$SUPGP" "$RUN/starlink-supgp.json"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/supgp_compare.erl"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), SupGP $(date -u -r "$SUPGP" +%Y-%m-%dT%H:%MZ), run in $RUN" | tee "$RUN/console.log"
"$VENV/bin/python" "$HERE/supgp_states.py" "$RUN/starlink-supgp.json" "$RUN" "${1:-300}" "${2:-1}" | tee -a "$RUN/console.log"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'supgp_compare:main(init:get_plain_arguments()), halt().' -extra "$RUN" 2>&1 | tee -a "$RUN/console.log"
python3 - "$RUN" <<'PY' | tee -a "$RUN/console.log"
import json, math, sys, collections
d = sys.argv[1]
ref = {(w[0], int(w[1])): [float(x) for x in w[2:5]] for w in (l.split() for l in open(f"{d}/supgp_ref.txt"))}
diff = collections.defaultdict(list)
for w in (l.split() for l in open(f"{d}/ese.txt")):
    diff[(w[1], int(w[2]))].append(math.dist([float(x) for x in w[3:6]], ref[(w[0], int(w[2]))]))
rows = []
for (mode, h), ds in sorted(diff.items()):
    ds.sort(); q = lambda p: ds[min(len(ds) - 1, int(p * len(ds)))]
    rows.append({"mode": mode, "hours": h, "satellites": len(ds), "median_m": q(0.5), "p90_m": q(0.9), "max_m": ds[-1]})
json.dump({"reference": "SGP4 of CelesTrak SupGP (fitted to SpaceX ephemerides)", "fit": json.load(open(f"{d}/supgp_meta.json")),
           "rows": rows}, open(f"{d}/report.json", "w"), indent=1)
for r in rows:
    print(f"{r['mode']:11s} {r['hours']:3d} h: median {r['median_m']:9.0f} m, p90 {r['p90_m']:9.0f} m, max {r['max_m']:9.0f} m ({r['satellites']})")
PY
rm -f "$RUN"/supgp_*.txt "$RUN/ese.txt"; gzip -9 "$RUN/starlink-supgp.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
