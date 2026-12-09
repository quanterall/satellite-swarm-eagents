# Collision avoidance beside Starlink's reported numbers (comparison B)

8–9 December 2026, host A. Harness: `bench/external_comparison/starlink/catalog.sh`; run
[history/starlink-catalog-20261209-020236](history/starlink-catalog-20261209-020236/) (commit `a8080c4`, no
uncommitted code). Earlier runs, with the pole tilted twice (see the correction below):
[starlink-catalog-20261208-214610](history/starlink-catalog-20261208-214610/) and the one-window
`starlink-catalog-20261208-214251`. Plan and cautions:
[bench/external_comparison/starlink/README.md](../../bench/external_comparison/starlink/README.md).

## What was done

- **The catalogue:** CelesTrak's GP data fetched at 19:41 UTC on 8 December 2026: every active satellite (16,922,
  Starlink included) and the debris of four break-ups (Fengyun-1C, Cosmos 2251, Iridium 33, Cosmos 1408: 2,682).
  Kept: the objects whose orbits reach 250–700 km, 11,148 Starlink satellites and 4,102 others. The elements' median
  age was 0.3 days.
- **States:** by SGP4 (the propagator GP elements are made for), at the start of each of four 6-hour windows from
  16:00 UTC on 8 December.
- **Screening:** eSE's grid screening (`swarm_screen`, below), Starlink against every other object (not against other
  Starlink satellites, which SpaceX coordinates itself), with eSE's J2–J4 physics, threshold 5 km, 10 s steps.
- **Decision:** for each conjunction the collision probability (eSE's `swarm_pc`, hard-body radius 10 m) with an
  *assumed* covariance for both bodies (the public data has none), and a maneuver where it exceeds SpaceX's threshold,
  3e-7. Three assumptions, 1-sigma per body (radial, along-track, cross-track): low 50 / 200 / 100 m, mid
  100 m / 1 km / 300 m, high 300 m / 3 km / 1 km.

## Results: one day, scaled to a year

| Per Starlink satellite per year | eSE on the public catalogue |
|---|---|
| conjunctions under 5 km | 336 |
| conjunctions under 1 km | 12.9 |
| maneuvers at Pc > 3e-7, low assumed covariance | 3.3 |
| maneuvers at Pc > 3e-7, **mid** | **24.6** |
| maneuvers at Pc > 3e-7, high | 106 |
| *SpaceX's reported maneuvers, Dec 2025 – May 2026* | *36 (Gen 1) and 46 (Gen 2)* |

The four windows agree closely: 2,598, 2,589, 2,530 and 2,558 conjunctions under 5 km. Of the maneuvers under the mid
assumption, 727 of 751 (97%) are for other active satellites and 24 for debris. SpaceX's report likewise names active
satellites as the objects most maneuvered for, and one of its top ten (NUSAT-44, Maria Mitchell) is among the most
frequent here as well.

## What it means, and what it does not

- **The decision load is of the same order as Starlink's.** With a plausible covariance for GP data (mid), eSE's rule at
  SpaceX's threshold would maneuver each Starlink satellite about 25 times a year, against the 36–46 SpaceX reports.
- **It depends mostly on the assumed covariance:** from 3 to 106 a year across the three assumptions. That covariance is
  an assumption here, not data. SpaceX screens its own precise ephemerides with real covariances, and adds
  miss-distance criteria not modelled here.
- **It undercounts debris.** CelesTrak distributes the debris of a few break-ups, not the whole catalogue (that needs a
  Space-Track account), so debris conjunctions are a lower bound.
- **One day,** not six months; the GP data is about a kilometre accurate; Starlink's own maneuvers during the day are
  not known.
- So this is an order-of-magnitude comparison of the decision load, a functional comparison, not a reproduction of
  SpaceX's operations.

## A correction (9 December 2026)

The states come from SGP4 in its TEME frame, whose Z axis is already the Earth's pole of date. The first runs gave
eSE's `zonal` physics the run's epoch, so it tilted the pole again by the precession since J2000 (0.15 degrees). Found
in comparison C ([starlink-orbits](starlink-orbits.md)), where it made `zonal_drag` worse than `j2_drag`. The zonal
terms are now taken about the frame's own Z axis. Run again, the figures moved little (every body had been tilted
alike): mid 25.0 → 24.6 maneuvers per satellite per year, conjunctions under 5 km 338 → 336.

## The screening that made it possible

eSE's pair-by-pair screening compares every pair sample by sample; for 11,148 satellites against 4,102 objects over a
day that is far too slow. `swarm_screen` advances all bodies together in 10 s steps, puts each step's path into 100 km
cells, keeps the pairs sharing a cell whose straight paths come within the threshold and a margin, and refines only
those. Against pair-by-pair screening on a random population (2,000 against 500, 6 h) it found the same 95
conjunctions, misses within a micrometre, five times faster (a test checks it); 10,000 against 20,000 over 6 h took
28 s; here, a 6-hour window of 15,250 bodies took about 3 minutes with J2–J4.
