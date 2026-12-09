# eSE in Starlink's shape

8 December 2026, host A (shared, as every run here). Harness:
`bench/external_comparison/starlink/scale.sh` (comparison A of the Starlink plan). Runs
[history/starlink-scale-20261208-211933](history/starlink-scale-20261208-211933/) (600x, commit `691f34e`) and
[history/starlink-scale-20261208-212553](history/starlink-scale-20261208-212553/) (3,600x asked, `834ad24`).

eSE was given Starlink's structure as the public catalogue showed it on 8 December 2026
([starlink-baseline.md](starlink-baseline.md)): run parameter `layout` `starlink-2026-12-08`, nine shells at 43, 53,
70 and 97.5 degrees between 350 and 480 km, each with its share of the satellites, at Starlink's size, **10,495
satellites**. eSE's own layout (six shells, 29–99 degrees, 550–1,000 km, the satellites shared evenly) ran at the
same size for comparison. The constellation scenario: every satellite's owner, its physics (two-body, power,
thermal) in 30 s steps, the hierarchy of managers; no perturbations, no operations. Planes per shell are eSE's (72 at
most): the catalogue snapshot does not establish Starlink's plane counts.

| 10,495 satellites | eSE's own layout | Starlink's shape |
|---|---|---|
| shells, planes, clusters, managers | 6, 432, 1,296; 1,735 | 9, 630, 1,350; 1,990 |
| asked 600x, 3 minutes: rate held (median) | 601x | 600x |
| simulated in 3 minutes | 30.1 h | 30.1 h |
| memory (the node), per agent | 272 MB, 17.2 KB | 292 MB, 17.2 KB |
| processes | 12,647 | 12,902 |
| asked 3,600x, 2 minutes: rate reached (median) | **2,413x** | **2,456x** |
| simulated in 2 minutes | 79.9 h | 80.9 h |

(Per agent: the node's memory over the satellites, managers and services included.)

**What it shows.** eSE runs Starlink's size in Starlink's shape as it runs its own: 600 times faster than real time
with room to spare (an empty run queue), and at most about 2,400 times on this shared host. A simulated day of the
whole constellation takes about 36 s of wall time. The shape costs nothing extra beyond its extra planes and clusters.

**What it does not show.** That eSE operates like Starlink: Starlink's ground and on-board software are not public, so
this compares eSE only with itself in two shapes. No perturbations, collision screening or owner agents ran here; with
them the rate is lower (a screening pass at 10,000 satellites under J2 and drag takes about 11 s of wall time:
[phase5-perturbations.md](phase5-perturbations.md)). Next in the plan: collision avoidance beside SpaceX's reports
(comparison B), which needs the real orbits through SGP4.
