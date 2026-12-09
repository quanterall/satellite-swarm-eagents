#!/usr/bin/env python3
"""oc_compare.py DIR: the engine's final states against Orekit's (DIR/engine.txt, DIR/orekit.txt),
written to DIR/report.json and printed. Position and velocity differences after a day."""
import json, math, sys
d = sys.argv[1]
ref_file = sys.argv[2] if len(sys.argv) > 2 else "orekit.txt"
ref_name = sys.argv[3] if len(sys.argv) > 3 else "Orekit 13.1.10 (Hipparchus 4.0.3), Dormand-Prince 8(5,3), 1e-6 m"
read = lambda f: {l.split()[0]: [float(x) for x in l.split()[1:]] for l in open(f"{d}/{f}") if l.strip()}
eng, ore = read("engine.txt"), read(ref_file)
rows = []
for k in eng:
    if k not in ore: continue
    e, o = eng[k], ore[k]
    dp = math.dist(e[:3], o[:3]); dv = math.dist(e[3:], o[3:])
    model, alt, inc = k.split("-")[:3]
    if model == "j2_burn": model = "j2_burn_" + ("end" if k.endswith("-600") else "day")
    rows.append({"case": k, "model": model, "alt_km": int(alt), "inc_rad": float(inc), "position_m": dp, "velocity_mps": dv})
import os
if os.path.exists(f"{d}/formation.txt"):
    for l in open(f"{d}/formation.txt"):
        k, e = l.split()
        rows.append({"case": k, "model": "formation_relative", "alt_km": 600, "inc_rad": 0.9, "position_m": float(e), "velocity_mps": None})
by = {}
for r in rows:
    by.setdefault(r["model"], []).append(r)
summary = {m: {"cases": len(rs), "worst_position_m": max(r["position_m"] for r in rs),
               "worst_velocity_mps": max((r["velocity_mps"] for r in rs if r["velocity_mps"] is not None), default=None),
               "worst_case": max(rs, key=lambda r: r["position_m"])["case"]} for m, rs in by.items()}
json.dump({"reference": ref_name, "duration_s": 86400,
           "engine_step_s": 30, "summary": summary, "rows": rows}, open(f"{d}/report.json", "w"), indent=1)
for m, s in summary.items():
    v = s['worst_velocity_mps']
    print(f"{m:18s} {s['cases']:2d} cases: worst position {s['worst_position_m']:.4g} m" + (f", velocity {v:.3g} m/s" if v is not None else "") + f" ({s['worst_case']})")
