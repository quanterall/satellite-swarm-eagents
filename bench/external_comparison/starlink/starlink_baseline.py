#!/usr/bin/env python3
"""starlink_baseline.py RUNDIR: the Starlink constellation as the public catalogue shows it, as the baseline for comparing
eSE with Starlink (bench/external_comparison/starlink/README.md). Reads RUNDIR/starlink-gp.json (CelesTrak's GP data,
group starlink: SGP4 mean elements) and writes RUNDIR/report.json and a table.

The mean altitude comes from the mean motion (a = (mu / n^2)^(1/3), minus the Earth's equatorial radius): no
propagation is needed for the structure. Shells: inclination to 0.5 degrees and mean altitude to 10 km, those with at
least 50 satellites; the rest is reported as satellites raising, lowering or between shells. (Planes are not counted:
grouping the ascending nodes by degree overcounted them, the nodes drifting apart under J2 within a plane's launch
batch; a count needs a clustering that is not done here.)
"""
import collections, json, math, sys

MU, RE = 3.986004418e14, 6378137.0
d = sys.argv[1]
gp = json.load(open(f"{d}/starlink-gp.json"))
rows = []
for o in gp:
    n = o["MEAN_MOTION"] * 2 * math.pi / 86400.0
    a = (MU / (n * n)) ** (1.0 / 3.0)
    rows.append({"alt_km": (a - RE) / 1000.0, "inc_deg": o["INCLINATION"], "raan_deg": o["RA_OF_ASC_NODE"],
                 "ecc": o["ECCENTRICITY"], "epoch": o["EPOCH"]})
cells = collections.defaultdict(list)
for r in rows:
    cells[(round(r["inc_deg"] * 2) / 2, round(r["alt_km"] / 10) * 10)].append(r)
shells = []
for (inc, alt), rs in sorted(cells.items(), key=lambda kv: -len(kv[1])):
    if len(rs) < 50:
        continue
    shells.append({"inclination_deg": inc, "altitude_km": alt, "satellites": len(rs),
                   "mean_eccentricity": sum(r["ecc"] for r in rs) / len(rs)})
in_shells = sum(s["satellites"] for s in shells)
report = {"source": "CelesTrak GP, group starlink (SGP4 mean elements)", "objects": len(rows),
          "epochs": [min(r["epoch"] for r in rows), max(r["epoch"] for r in rows)],
          "in_shells": in_shells, "outside_shells": len(rows) - in_shells,
          "altitude_km_range": [min(r["alt_km"] for r in rows), max(r["alt_km"] for r in rows)],
          "shells": sorted(shells, key=lambda s: (s["inclination_deg"], s["altitude_km"]))}
json.dump(report, open(f"{d}/report.json", "w"), indent=1)
print(f"{len(rows)} Starlink objects, epochs {report['epochs'][0][:10]} to {report['epochs'][1][:10]}; "
      f"{in_shells} in {len(shells)} shells, {len(rows) - in_shells} raising, lowering or between shells")
print(f"{'inclination':>12s} {'altitude':>9s} {'satellites':>10s}")
for s in report["shells"]:
    print(f"{s['inclination_deg']:11.1f}° {s['altitude_km']:7.0f} km {s['satellites']:10d}")
