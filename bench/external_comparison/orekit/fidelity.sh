#!/usr/bin/env bash
# How far the engine's simplified physics (J2, drag in a fixed exponential atmosphere) is from a full force model,
# Orekit's: a gravity field to 70x70, the Sun and Moon, radiation pressure, NRLMSISE-00 with recorded space
# weather. Not a check of the engine's integration (run.sh is): a measure of what its model leaves out.
#
#   bench/external_comparison/orekit/fidelity.sh
#
# Needs Java 17+ and network access once: Orekit and Hipparchus from Maven Central, and Orekit's data
# (Earth orientation, EIGEN-6S, DE-440, space weather) from gitlab.orekit.org, into $OREKIT_CACHE.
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
if ! test -d "$CACHE/orekit-data-main"; then
    curl -sfL -o "$CACHE/orekit-data.zip" https://gitlab.orekit.org/orekit/orekit-data/-/archive/main/orekit-data-main.zip
    (cd "$CACHE" && unzip -q -o orekit-data.zip)
fi
CP="$CACHE/orekit-$OV.jar$(for a in core geometry ode fitting optim filtering stat; do printf ':%s' "$CACHE/hipparchus-$a-$HV.jar"; done)"
RUN="$REPO/runs/orekit-fidelity-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/ebin" "$RUN/classes"
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/oc_cases.erl"
javac -cp "$CP" -d "$RUN/classes" "$HERE/OrekitFidelity.java"
echo "==> $(git -C "$REPO" rev-parse --short HEAD), Orekit $OV, data $(ls -d "$CACHE"/orekit-data-main), run in $RUN"
guarded_run erl -noshell -pa "$RUN/ebin" -pa "$REPO"/_build/default/lib/*/ebin \
    -eval 'oc_cases:main(["fidelity" | init:get_plain_arguments()]), halt().' -extra "$RUN" 2>&1 | tee "$RUN/console.log"
java -cp "$CP:$RUN/classes" OrekitFidelity "$CACHE/orekit-data-main" < "$RUN/fidelity_cases.txt" > "$RUN/orekit_fidelity.txt"
python3 "$HERE/oc_fidelity.py" "$RUN" | tee -a "$RUN/console.log"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true
