# Starlink as the public catalogue shows it: the baseline

8 December 2026. Harness: [bench/external_comparison/starlink](../../bench/external_comparison/starlink/README.md).
Run [history/starlink-baseline-20261208-210654](history/starlink-baseline-20261208-210654/), on CelesTrak's GP
data for the `starlink` group fetched 2026-12-08 19:05 UTC (element epochs 19 November to 8 December 2026).

The first step towards comparing eSE with Starlink: the constellation's structure, against which eSE would be run in
the same shape (comparison A in the harness's plan). The mean altitude comes from each object's mean motion (SGP4 mean
elements: a mean altitude, not an instantaneous one). Groups by inclination (to 0.5 degrees) and altitude (to 10 km)
with at least 50 satellites:

| Inclination | Mean altitude | Satellites |
|---|---|---|
| 43.0° | 350 km | 328 |
| 43.0° | 480 km | 3,147 |
| 53.0° | 350–430 km (nine 10 km groups of 53–353) | 989 |
| 53.0° | 460 km | 3,472 |
| 53.0° | 470 km | 288 |
| 70.0° | 360 km | 54 |
| 70.0° | 470 km | 655 |
| 70.0° | 480 km | 129 |
| 97.5° | 470 km | 1,433 |
| **in these groups** | | **10,495 of 11,169** |

The other 674 are between groups. The main shells are at 53° (460 km), 43° (480 km) and 97.5° (470 km), with 70° at
470–480 km. The groups at 350–430 km are most likely satellites raising their orbits after launch or lowering them at
the end of their lives, not shells; that is not checked here. Planes are not counted: grouping the ascending nodes by
degree overcounted them (a first run said 239 in one shell) and was dropped
([the first run](history/starlink-baseline-20261208-210632/), with the miscount).

For comparison A, eSE would need to be provisioned in this shape: about 11,000 satellites (it has run 20,000 in its
own layout, [phase2-real-eagents.md](phase2-real-eagents.md)), in shells at 43°, 53°, 70° and 97.5°.
