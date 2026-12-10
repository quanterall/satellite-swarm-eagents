#!/usr/bin/env python3
"""oc_fidelity.py DIR: the engine's simplified physics against Orekit's fuller models (DIR/engine_fidelity.txt,
DIR/orekit_fidelity.txt) after a day; DIR/report.json, and a table printed.
- each model's own effect: Orekit's consecutive layers apart (field vs J2, + Sun and Moon, + radiation pressure,
  + drag in the engine's atmosphere, NRLMSISE-00 instead of it);
- the engine against Orekit with the same models (J2; J2 and the engine's atmosphere) and against the fullest."""
import json, math, sys
d = sys.argv[1]
def read(f, n):
    out = {}
    for l in open(f"{d}/{f}"):
        w = l.split()
        if w: out[tuple(w[:n])] = [float(x) for x in w[n:]]
    return out
eng, ore = read("engine_fidelity.txt", 2), read("orekit_fidelity.txt", 2)
dist = lambda a, b: math.dist(a[:3], b[:3])
rows = []
for case in sorted({k[0] for k in eng}, key=lambda c: int(c.split("-")[1])):
    O = lambda l: ore[(case, l)]
    r = {"case": case, "alt_km": int(case.split("-")[1]),
         "effect_pole_m": dist(O("j2_pole"), O("j2")),
         "effect_field_beyond_j2_m": dist(O("field"), O("j2_pole")),
         "  of_it_zonal_j3_j4_m": dist(O("zonal4"), O("j2_pole")),
         "  of_it_beyond_zonal4_m": dist(O("field"), O("zonal4")),
         "  of_it_degree2_m": dist(O("field2"), O("j2_pole")),
         "  of_it_degree3_4_m": dist(O("field4"), O("field2")),
         "  of_it_degree5_8_m": dist(O("field8"), O("field4")),
         "  of_it_degree9_70_m": dist(O("field"), O("field8")),
         "effect_sun_moon_m": dist(O("sun_moon"), O("field")),
         "effect_srp_m": dist(O("srp"), O("sun_moon")),
         "effect_drag_table_m": dist(O("drag_table"), O("srp")),
         "effect_msis_instead_m": dist(O("drag_msis"), O("drag_table")),
         "engine_j2_vs_orekit_j2_m": dist(eng[(case, "j2")], O("j2")),
         "engine_vs_orekit_full_table_m": dist(eng[(case, "j2_drag")], O("drag_table")),
         "engine_vs_orekit_full_msis_m": dist(eng[(case, "j2_drag")], O("drag_msis")),
         "zonal_engine_vs_orekit_zonal4_m": dist(eng[(case, "zonal")], O("zonal4")),
         "zonal_engine_vs_orekit_full_table_m": dist(eng[(case, "zonal_drag")], O("drag_table")),
         "zonal_engine_vs_orekit_full_msis_m": dist(eng[(case, "zonal_drag")], O("drag_msis")),
         "geo_engine_vs_orekit_field8_m": dist(eng[(case, "geopotential")], O("field8")),
         "geo_engine_vs_orekit_full_table_m": dist(eng[(case, "geopotential_drag")], O("drag_table")),
         "geo_engine_vs_orekit_full_msis_m": dist(eng[(case, "geopotential_drag")], O("drag_msis"))}
    rows.append(r)
json.dump({"reference": "Orekit 13.1.10: EIGEN-6S 70x70 (ITRF, IERS 2010), Sun and Moon (DE-440), SRP Cr 1.5, "
           "drag in the engine's table or NRLMSISE-00 (CSSI); epoch 2025-06-01 UTC; 1e-4 m",
           "duration_s": 86400, "rows": rows}, open(f"{d}/report.json", "w"), indent=1)
keys = [k for k in rows[0] if k not in ("case", "alt_km")]
print("after a day, metres:       " + "".join(f"{r['alt_km']:>12d} km" for r in rows))
for k in keys:
    print(f"{k:32s}" + "".join(f"{r[k]:15.4g}" for r in rows))
