#!/usr/bin/env python3
"""union_merge.py FILE...: resolve merge conflicts in the run archive's append-only logs (index.jsonl,
tests.jsonl, HISTORY.md) by keeping both sides' lines, ours first, each line once. For those files only: every
branch appends to them, so both sides are always wanted."""
import sys
for path in sys.argv[1:]:
    out, ours, theirs, state = [], [], [], None
    for line in open(path):
        if line.startswith("<<<<<<< "): state, ours, theirs = "ours", [], []; continue
        if line.startswith("=======") and state == "ours": state = "theirs"; continue
        if line.startswith(">>>>>>> ") and state == "theirs":
            seen = set()
            for l in ours + theirs:
                if l not in seen: out.append(l); seen.add(l)
            state = None; continue
        (ours if state == "ours" else theirs if state == "theirs" else out).append(line)
    open(path, "w").writelines(out)
    print(path, "resolved")
