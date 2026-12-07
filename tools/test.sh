#!/usr/bin/env bash
# Run the test suite and record the run in docs/results/history/tests.jsonl:
# when, which commit, uncommitted changes or not, passed, failed, how long.
#
#   tools/test.sh            the whole suite
#   tools/test.sh MODULE     one test module (recorded as such)
#
# With PQCF_DIR set (a checkout of github.com/quanterall/pqcf), the whole suite also runs
# the physics regression gate against PQCF (bench/pqcf_reference, a few minutes): the
# suite fails when the gate does. Without it the gate is skipped, and said so.
set -uo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO"
T0=$(date +%s)
ARGS=(); [ $# -gt 0 ] && ARGS=(--module="$1")
OUT=$(rebar3 eunit "${ARGS[@]}" 2>&1); RC=$?
T1=$(date +%s)
echo "$OUT" | grep -E 'passed|Failed|failed\*' | tail -5
python3 - "$OUT" "$RC" "$((T1 - T0))" "${1:-all}" <<'PY'
import json, re, subprocess, sys, datetime
out, rc, secs, scope = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
m = re.search(r"All (\d+) tests passed", out)
f = re.search(r"Failed: (\d+)\.\s+Skipped: (\d+)\.\s+Passed: (\d+)", out)
passed, failed = (int(m.group(1)), 0) if m else ((int(f.group(3)), int(f.group(1))) if f else (None, None))
# eunit names a failed test on the "in function module:test/0" line that follows *failed*
failing = sorted(set(re.findall(r"\*(?:failed|timed out)\*\s*\nin function (\w+:\w+)/", out)))
sh = lambda *c: subprocess.run(c, capture_output=True, text=True).stdout.strip()
rec = {"utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
       "commit": sh("git", "rev-parse", "--short", "HEAD"),
       "uncommitted_changes": bool(sh("git", "status", "--porcelain", "--untracked-files=no")),
       "scope": scope, "passed": passed, "failed": failed, "failing": failing, "exit_code": rc, "seconds": secs}
open("docs/results/history/tests.jsonl", "a").write(json.dumps(rec) + "\n")
PY
if [ $# -eq 0 ]; then
    if [ -n "${PQCF_DIR:-}" ]; then
        bench/pqcf_reference/run.sh 2>&1 | grep -E "PQCF-|pqcf reference|guard: refusing"
        G=${PIPESTATUS[0]}
        [ "$G" -eq 0 ] || { echo "  the PQCF physics gate failed (exit $G)"; [ $RC -eq 0 ] && RC=$G; }
    else
        echo "  the PQCF physics gate was skipped (set PQCF_DIR to a PQCF checkout to run it)"
    fi
fi
exit $RC
