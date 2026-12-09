#!/usr/bin/env bash
# The engine's orbital physics against Orekit (an independent astrodynamics library, Java), the same cases as
# the PQCF gate where Orekit has the same force model: two-body, J2, J2 and drag in one atmospheric band.
#
#   bench/external_comparison/orekit/run.sh
#
# Needs Java 17+ and network access once: Orekit 13.1.10 and Hipparchus 4.0.3 are fetched from Maven Central
# into $OREKIT_CACHE (default ~/.cache/sse-orekit). Runs under bench/guard.sh. A comparison, not a gate:
# it reports the differences (report.json) and exits 0 when the run completed.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
. "$REPO/bench/guard.sh"
CACHE="${OREKIT_CACHE:-$HOME/.cache/sse-orekit}"
OV=13.1.10; HV=4.0.3; M=https://repo1.maven.org/maven2
mkdir -p "$CACHE"
test -s "$CACHE/orekit-$OV.jar" || curl -sf -o "$CACHE/orekit-$OV.jar" "$M/org/orekit/orekit/$OV/orekit-$OV.jar"
for a in core geometry ode fitting optim filtering stat; do
    test -s "$CACHE/hipparchus-$a-$HV.jar" || curl -sf -o "$CACHE/hipparchus-$a-$HV.jar" "$M/org/hipparchus/hipparchus-$a/$HV/hipparchus-$a-$HV.jar"
done
CP="$CACHE/orekit-$OV.jar$(for a in core geometry ode fitting optim filtering stat; do printf ':%s' "$CACHE/hipparchus-$a-$HV.jar"; done)"
RUN="$REPO/runs/orekit-comparison-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin" "$RUN/classes"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/oc_cases.erl"
javac -cp "$CP" -d "$RUN/classes" "$HERE/OrekitPropagate.java"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), Orekit $OV, run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'oc_cases:main(init:get_plain_arguments()), halt().' -extra "$RUN" 2>&1 | tee "$RUN/console.log"
java -cp "$CP:$RUN/classes" OrekitPropagate < "$RUN/cases.txt" > "$RUN/orekit.txt"
erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'oc_cases:main(["post" | init:get_plain_arguments()]), halt().' -extra "$RUN"
python3 "$HERE/oc_compare.py" "$RUN" | tee -a "$RUN/console.log"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
