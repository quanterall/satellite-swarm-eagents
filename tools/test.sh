#!/usr/bin/env bash
# Run the test suite and record the run in docs/results/history/tests.jsonl:
# when, which commit, uncommitted changes or not, passed, failed, how long.
#
#   tools/test.sh            the whole suite
#   tools/test.sh MODULE     one test module (recorded as such)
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
exit $RC
