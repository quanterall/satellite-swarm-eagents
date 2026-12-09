# Comparing eSE with Starlink: preparation

Starlink is an operational constellation, not open software: it can be compared with only through what is public.
Three sources: CelesTrak's catalogue (GP mean elements for every Starlink object, updated every 2 hours), SpaceX's
own ephemerides published there (supplemental GP, from the operator's orbit determination), and SpaceX's semiannual
constellation reports to the FCC (collision-avoidance maneuvers and the policy behind them). eSE simulates; Starlink
flies. So every comparison here is of a kind stated in [../README.md](../README.md), and none claims equivalence.

## Done: the baseline

`run.sh`: the constellation as the catalogue shows it, as a dated snapshot ([starlink-baseline.md](../../../docs/results/starlink-baseline.md)).
CelesTrak allows one download of a group per 2-hour update; a file already fetched is given with `STARLINK_GP`.

A. **eSE in Starlink's shape** (`scale.sh`, run parameter `layout` `starlink-2026-12-08`): 10,495 satellites in
Starlink's nine shells held 600x and reached about 2,400x at most, as in eSE's own layout
([starlink-scale.md](../../../docs/results/starlink-scale.md)). eSE against itself in two shapes; Starlink's own
software is not public.

B. **Collision avoidance by the numbers** (`catalog.sh`): eSE screening 11,148 Starlink satellites against 4,102 other
catalogued objects for a day (SGP4 states, eSE's grid screening and J2–J4 physics), deciding at SpaceX's threshold:
about 25 (24.6) maneuvers per satellite per year with a plausible assumed covariance (3 to 106 across the assumptions),
against the 36–46 SpaceX reports; 97% of them for active satellites, as in SpaceX's report
([starlink-avoidance.md](../../../docs/results/starlink-avoidance.md)).

C. **Physics on real orbits** (`supgp.sh`): eSE's propagation of 300 Starlink satellites against SupGP (element sets
fitted to SpaceX's ephemerides, fit RMS 0.2 km): with J2 and drag about 50 m after an hour, 0.8 km after six, 3.5 km
after twelve (median) ([starlink-orbits.md](../../../docs/results/starlink-orbits.md)).

D. **Autonomy, from public descriptions:** SpaceX's report against eSE's capabilities, row by row; its "time-domain
deconfliction" (responsibility divided by time) is the design eSE's unsolved simultaneous escapes need
([starlink-autonomy.md](../../../docs/results/starlink-autonomy.md)).

All four comparisons of the plan are done (above). Further: more days of catalogue screening, and a full catalogue
(Space-Track) for the debris.

Cautions for publication: the catalogue's GP data is about a kilometre accurate, so screening on it is coarse; Starlink
satellites maneuver often, so long arcs mix physics and control; SpaceX's reports count maneuvers under its own
policy (its probability threshold is its own), not eSE's.

## What SpaceX reports (the reference for B)

SpaceX, *Gen 1 and Gen 2 Status Report, December 1, 2025 – May 31, 2026*, filed with the FCC on July 1, 2026
([FCC attachment](https://api-prod.fcc.gov/icfs-attachment/exp/api/v1/bff0244acfb947505791bf252f851ce6)):

- Starlink satellites maneuver "when the probability of collision is greater than 3e-7", with "additional
  miss-distance-based criteria" (the industry standard it names: 1e-4).
- Gen 1: 65,137 propulsive maneuvers in the period, about 36 per satellite per year; Gen 2: 142,015, about 46 per
  satellite per year.
- The objects most maneuvered for are other operators' active satellites (the top ten: 1,041 to 1,809 maneuvers
  each), not debris.
- SpaceX screens high-quality ephemerides with covariances (its own, and those other operators upload).

**What B can and cannot show.** eSE would screen on the public GP data, about a kilometre accurate, with an assumed
covariance, where SpaceX screens its own precise ephemerides and real covariances; and it would count conjunctions and
the maneuvers its rule would make over a sample of days, not SpaceX's actual decisions. The result is an order-of-
magnitude comparison of the decision load (maneuvers per satellite per year at the same threshold), not a
reproduction of SpaceX's operations.

