# Comparison with other systems

satellite-swarm-eagents is compared with public systems only where their capabilities genuinely overlap, under
the same conditions, and results are reported in three kinds:

- **Independently validated:** the engine against an independent reference computing the same problem (same
  initial states, frames, constants, force models and duration).
- **Directly benchmarked:** both systems run the same workload on the same hardware, several times, medians and
  percentiles reported.
- **Functionally comparable, not benchmarked:** a capability set side by side with published results, each system's
  figures as its own publications give them.

The method of each comparison is written down before its results are published, and every run is archived with its
configuration and raw output ([docs/results/history](../../docs/results/history/HISTORY.md)).

## Done

| Reference | Kind | What | Result |
|---|---|---|---|
| PQCF (Quanterall, arbitrary precision) | independently validated | orbital physics: two-body, J2, drag (also across bands), burns, a formation's relative motion; a regression gate | [verification-pqcf.md](../../docs/results/verification-pqcf.md) |
| [Basilisk](https://github.com/AVSLab/basilisk) 2.12.2 | independently validated | two-body, J2, J2 and drag, a formation's relative motion ([basilisk/](basilisk/)) | [verification-basilisk.md](../../docs/results/verification-basilisk.md): with a 1 s task step the same figures as Orekit and PQCF |
| [Orekit](https://www.orekit.org/) 13.1.10 | independently validated | two-body, J2, J2 and drag in one band, a burn under J2, a formation's relative motion ([orekit/](orekit/)) | [verification-orekit.md](../../docs/results/verification-orekit.md): within 57 µm / 10.8 cm / 6.9 cm / 8.4 mm / 0.05 mm a day, as against PQCF |

Besides, a different question: how far the engine's simplified physics is from a full force model (Orekit's 70x70
field, the Sun and Moon, radiation pressure, NRLMSISE-00): 15–18 km after a day in low orbit, mostly the gravity field
beyond J2 ([fidelity-orekit.md](../../docs/results/fidelity-orekit.md), `orekit/fidelity.sh`).

## Planned, in this order

| Reference | Kind | What it would compare |
|---|---|---|
| Basilisk, further | independently validated | a burn (with an attitude controller), formation control on the same initial states |
| [GMAT](https://gmat.gsfc.nasa.gov/) | independently validated | propagation and maneuvers, a third reference |
| Starlink (public data) | see [starlink/](starlink/README.md) | the constellation's structure (done: [baseline](../../docs/results/starlink-baseline.md)); eSE in its shape; collision avoidance beside SpaceX's reports; physics against SpaceX's ephemerides |
| NASA Starling | functionally comparable | autonomy and coordination of a swarm, against the mission's published results (four spacecraft in orbit; the engine simulates, it does not fly) |
| xeoverse, UltraStar | directly benchmarked, a network workload | large-constellation simulation performance; needs an inter-satellite network the engine does not have yet |

Claims to keep apart when publishing: the engine's 1,000,000 light owners ran without physics (100,000 with
physics); its procedures are written by people, not learned; it runs on one node.
