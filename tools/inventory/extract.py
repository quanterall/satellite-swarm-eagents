#!/usr/bin/env python3
"""extract.py FILE NAME...: each Erlang function NAME of FILE as it is in the source, every clause, with the
comment block directly above it. For docs/requests/PQCF-math-inventory.md (tools/inventory/build.py)."""
import re, sys

def functions(path, names):
    lines = open(path).read().split("\n")
    out = []
    for name in names:
        starts = [i for i, l in enumerate(lines) if re.match(re.escape(name) + r"\(", l)]
        if not starts:
            raise SystemExit(f"{path}: no function {name}")
        i = starts[0]
        c = i
        while c > 0 and lines[c - 1].startswith("%"):
            c -= 1
        j = i
        while True:
            code = re.sub(r"%.*$", "", lines[j]).rstrip()
            if code.endswith("."):
                k = j + 1
                while k < len(lines) and (lines[k].strip() == "" or lines[k].startswith("%")):
                    k += 1
                if k < len(lines) and re.match(re.escape(name) + r"\(", lines[k]):
                    j = k
                    continue
                break
            j += 1
        out.append((name, c + 1, j + 1, "\n".join(lines[c:j + 1])))
    return out

if __name__ == "__main__":
    for name, a, b, text in functions(sys.argv[1], sys.argv[2:]):
        print(f"-- {name} ({a}-{b})\n{text}\n")
