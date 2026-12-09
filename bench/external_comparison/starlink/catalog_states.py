#!/usr/bin/env python3
"""catalog_states.py DATADIR OUTDIR WINDOWS HOURS: the catalogue's states for comparison B, by SGP4.

DATADIR holds CelesTrak GP data (OMM JSON): active.json (every active satellite, Starlink included) and debris groups
(*-debris.json). Each object is tagged starlink (OBJECT_NAME starting STARLINK) or other, kept only if its orbit can
reach Starlink's altitudes (perigee below 700 km, apogee above 250 km), and its state computed by SGP4 (the propagator
GP elements are made for) at the start of each of WINDOWS windows of HOURS hours, from T0: the latest element epoch,
rounded down to the hour. States in SGP4's TEME frame, metres and m/s (one frame for all: only relative geometry
matters here). Writes OUTDIR/window-K.txt (id tag x y z vx vy vz) and OUTDIR/catalog.json (counts, T0, sources)."""
import glob, json, math, os, sys
from datetime import datetime, timedelta, timezone
from sgp4 import omm
from sgp4.api import Satrec, jday

data, out, windows, hours = sys.argv[1], sys.argv[2], int(sys.argv[3]), float(sys.argv[4])
MU, RE = 3.986004418e14, 6378137.0
objs = {}
for f in sorted(glob.glob(os.path.join(data, "*.json"))):
    for o in json.load(open(f)):
        objs.setdefault(o["NORAD_CAT_ID"], (o, os.path.basename(f)))
kept, skipped = [], {"altitude": 0, "sgp4_error": 0}
for nid, (o, src) in objs.items():
    n = o["MEAN_MOTION"] * 2 * math.pi / 86400.0
    a = (MU / (n * n)) ** (1 / 3)
    e = o["ECCENTRICITY"]
    if a * (1 - e) - RE > 700e3 or a * (1 + e) - RE < 250e3:
        skipped["altitude"] += 1
        continue
    s = Satrec()
    omm.initialize(s, o)
    tag = "starlink" if o["OBJECT_NAME"].startswith("STARLINK") else "other"
    kept.append((nid, tag, s, o["EPOCH"], src))
epochs = [datetime.fromisoformat(e).replace(tzinfo=timezone.utc) for _, _, _, e, _ in kept]
t0 = max(epochs).replace(minute=0, second=0, microsecond=0)
os.makedirs(out, exist_ok=True)
counts = []
for k in range(windows):
    t = t0 + timedelta(hours=hours * k)
    jd, fr = jday(t.year, t.month, t.day, t.hour, t.minute, t.second)
    lines, bad = [], 0
    for nid, tag, s, _, _ in kept:
        err, r, v = s.sgp4(jd, fr)
        if err != 0:
            bad += 1
            continue
        lines.append(f"{nid} {tag} {r[0]*1e3:.3f} {r[1]*1e3:.3f} {r[2]*1e3:.3f} {v[0]*1e3:.6f} {v[1]*1e3:.6f} {v[2]*1e3:.6f}\n")
    open(os.path.join(out, f"window-{k}.txt"), "w").writelines(lines)
    counts.append({"window": k, "start": t.isoformat(), "bodies": len(lines), "sgp4_errors": bad})
ages = sorted((t0 - e).total_seconds() / 86400 for e in epochs)
json.dump({"t0": t0.isoformat(), "objects_in_files": len(objs), "kept": len(kept),
           "starlink": sum(1 for x in kept if x[1] == "starlink"), "other": sum(1 for x in kept if x[1] == "other"),
           "skipped": skipped, "windows": counts, "hours": hours,
           "element_age_days_median": ages[len(ages) // 2], "element_age_days_p90": ages[int(len(ages) * 0.9)],
           "sources": sorted({x[4] for x in kept})}, open(os.path.join(out, "catalog.json"), "w"), indent=1)
print(json.dumps(json.load(open(os.path.join(out, "catalog.json"))), indent=None)[:600])
