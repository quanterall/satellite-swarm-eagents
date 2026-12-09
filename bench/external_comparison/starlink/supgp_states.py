#!/usr/bin/env python3
"""supgp_states.py SUPGP_JSON OUTDIR N SEED: comparison C's reference. A sample of N Starlink satellites (by SEED) from
CelesTrak's supplemental GP data for Starlink (element sets fitted to SpaceX's own ephemerides): each one's state at its
element set's epoch and 1, 3, 6 and 12 hours later, by SGP4 (TEME, metres, m/s). Writes OUTDIR/supgp_start.txt
(id x y z vx vy vz epoch_iso) and OUTDIR/supgp_ref.txt (id hours x y z vx vy vz)."""
import json, random, sys
from datetime import datetime, timedelta, timezone
from sgp4 import omm
from sgp4.api import Satrec, jday

src, out, n, seed = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
sets = {}
for o in json.load(open(src)):
    if o["OBJECT_NAME"].startswith("STARLINK"):
        sets[o["NORAD_CAT_ID"]] = o                  # one set per satellite (the last in the file)
ids = sorted(sets)
random.Random(seed).shuffle(ids)
start, ref, rms = [], [], []
for nid in ids[:n]:
    o = sets[nid]
    s = Satrec(); omm.initialize(s, o)
    t0 = datetime.fromisoformat(o["EPOCH"]).replace(tzinfo=timezone.utc)
    rows = []
    for h in (0, 1, 3, 6, 12):
        t = t0 + timedelta(hours=h)
        jd, fr = jday(t.year, t.month, t.day, t.hour, t.minute, t.second + t.microsecond / 1e6)
        err, r, v = s.sgp4(jd, fr)
        if err != 0: break
        rows.append((h, r, v))
    if len(rows) < 5: continue
    (_, r, v) = rows[0]
    if o.get("RMS") not in (None, ""): rms.append(float(o["RMS"]))
    start.append(f"{nid} {r[0]*1e3:.3f} {r[1]*1e3:.3f} {r[2]*1e3:.3f} {v[0]*1e3:.6f} {v[1]*1e3:.6f} {v[2]*1e3:.6f} {o['EPOCH']}\n")
    ref += [f"{nid} {h} {r[0]*1e3:.3f} {r[1]*1e3:.3f} {r[2]*1e3:.3f} {v[0]*1e3:.6f} {v[1]*1e3:.6f} {v[2]*1e3:.6f}\n" for h, r, v in rows[1:]]
open(f"{out}/supgp_start.txt", "w").writelines(start)
open(f"{out}/supgp_ref.txt", "w").writelines(ref)
rms.sort()
json.dump({"sets": len(sets), "sampled": len(start), "fit_rms_km_median": rms[len(rms) // 2] if rms else None,
           "fit_rms_km_p90": rms[int(len(rms) * 0.9)] if rms else None}, open(f"{out}/supgp_meta.json", "w"))
print(f"{len(sets)} Starlink element sets; {len(start)} sampled; fit RMS (km) median {rms[len(rms)//2] if rms else None}, p90 {rms[int(len(rms)*0.9)] if rms else None}")
