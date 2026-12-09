#!/usr/bin/env bash
# The Starlink constellation as the public catalogue shows it today: the baseline for comparing eSE with Starlink.
#
#   bench/external_comparison/starlink/run.sh
#
# Fetches CelesTrak's GP data for the starlink group (public, no account) into the run, and analyses it.
# A dated snapshot: the constellation changes every week.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/bench/guard.sh"
RUN="$REPO/runs/starlink-baseline-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN"
write_manifest "$RUN"
# CelesTrak refuses a second download of the same group within its 2-hour update cycle (HTTP 403): a file already
# fetched can be given instead (STARLINK_GP), its download time recorded from the file
if [ -n "${STARLINK_GP:-}" ]; then
    cp "$STARLINK_GP" "$RUN/starlink-gp.json"
    FETCHED="$(date -u -r "$STARLINK_GP" +%Y-%m-%dT%H:%MZ) (given file)"
else
    curl -sf -o "$RUN/starlink-gp.json" "https://celestrak.org/NORAD/elements/gp.php?GROUP=starlink&FORMAT=json" \
        || { echo "CelesTrak refused or failed (it allows one download of a group per 2-hour update); see STARLINK_GP" | tee "$RUN/console.log"; exit 1; }
    FETCHED="$(date -u +%Y-%m-%dT%H:%MZ)"
fi
echo "==> $(git -C "$REPO" rev-parse --short HEAD), CelesTrak GP starlink fetched $FETCHED, run in $RUN" | tee "$RUN/console.log"
guarded_run python3 "$HERE/starlink_baseline.py" "$RUN" 2>&1 | tee -a "$RUN/console.log"
gzip -9 "$RUN/starlink-gp.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
