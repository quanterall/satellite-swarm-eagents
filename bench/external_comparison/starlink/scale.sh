#!/usr/bin/env bash
# Comparison A: eSE in Starlink's shape (the layout starlink-2026-12-08) against its own layout at the same size.
#
#   bench/external_comparison/starlink/scale.sh [POPULATION (10495)] [RATE (600)] [WALL_S (180)]
#
# Two local engines in turn, on port 18620, under bench/guard.sh.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/bench/guard.sh"
RUN="$REPO/runs/starlink-scale-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
echo "==> $(git -C "$REPO" rev-parse --short HEAD), population ${1:-10495}, rate ${2:-600}x, ${3:-180} s each, run in $RUN" | tee "$RUN/console.log"
guarded_run python3 "$HERE/scale_run.py" "$REPO" "$RUN" "${1:-10495}" "${2:-600}" "${3:-180}" 2>&1 | tee -a "$RUN/console.log"
rm -rf "$RUN/store"
gzip -9 "$RUN"/engine-*.log
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
