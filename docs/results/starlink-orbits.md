# eSE's physics on real Starlink orbits (comparison C)

9 December 2026, host A. Harness: `bench/external_comparison/starlink/supgp.sh`; run
[history/starlink-supgp-20261209-020221](history/starlink-supgp-20261209-020221/) (commit `9771487`).

**The reference.** CelesTrak's supplemental GP data for Starlink: element sets fitted to SpaceX's own ephemerides
(fetched 21:07 UTC on 8 December 2026; 11,171 sets, epochs 5 to 8 December). Their fit to SpaceX's ephemerides has an
RMS of 0.20 km at the median, 0.27 km at the 90th percentile; that is part of every difference below. Propagated by
SGP4, the model the elements are fitted for.

**The test.** 300 Starlink satellites, sampled with a fixed seed: each one's state at its element set's epoch,
propagated by eSE in 30 s steps, and compared with the reference 1, 3, 6 and 12 hours later. eSE's drag uses its
nominal ballistic coefficient and its own atmosphere; the satellites' real ones are not known to it. Any maneuver a
satellite made in the span is in the reference and not in eSE.

| Position difference | 1 h | 3 h | 6 h | 12 h |
|---|---|---|---|---|
| eSE `j2_drag`, median | 52 m | 230 m | 824 m | 3.5 km |
| eSE `j2_drag`, 90th percentile | 186 m | 669 m | 2.5 km | 9.1 km |
| eSE `zonal_drag` (J2–J4), median | 88 m | 319 m | 1.0 km | 3.8 km |
| eSE `zonal_drag`, 90th percentile | 198 m | 713 m | 2.3 km | 8.8 km |
| eSE two-body (no perturbations), median | 33 km | 89 km | 178 km | 351 km |

The largest differences (36 km at 3 h, 148 km at 6 h) are a few satellites far from the rest, most likely raising,
lowering or maneuvering in the span; they are in the maxima of the report, not in the medians.

**What it shows.** On real Starlink orbits, eSE's physics with J2 and drag predicts a satellite to within about 50 m
after an hour, 0.8 km after six and 3.5 km after twelve (median), against SpaceX-quality trajectories; J3–J4 change
little here (the reference's own model, SGP4, has them, and the difference is dominated by drag and the terms
neither has in the same form). Without perturbations a prediction is tens of kilometres off within an hour. This is
consistent with the comparison against Orekit's full force model (15–18 km after a day,
[fidelity-orekit](fidelity-orekit.md)), which included the tesseral terms and a real atmosphere.

**A mistake in the first run.** SGP4 gives states in its TEME frame, whose Z axis is already the Earth's pole of date.
eSE's `zonal` mode was told the run's epoch and tilted the pole again by the precession since J2000 (0.15 degrees); in
that run `zonal_drag` came out worse than `j2_drag` (261 m against 52 m after an hour). The zonal terms are now taken
about the frame's own Z axis for TEME states ([the first run](history/starlink-supgp-20261209-020152/)). Comparison B
had the same mistake and was run again ([starlink-avoidance](starlink-avoidance.md)).
