# Collision-avoidance decisions: what SpaceX describes, and what eSE has (comparison D)

8 December 2026. A functional comparison, from public descriptions only: SpaceX, *Gen 1 and Gen 2 Status Report,
December 1, 2025 – May 31, 2026*, filed with the FCC on July 1, 2026
([FCC attachment](https://api-prod.fcc.gov/icfs-attachment/exp/api/v1/bff0244acfb947505791bf252f851ce6)), pages 2–4.
Nothing here measures Starlink; the left column is what the report says, the right what eSE does in simulation.

| | SpaceX's report | eSE |
|---|---|---|
| Decision rule | maneuver when the probability of collision exceeds 3e-7, "along with additional miss-distance-based criteria" | a miss target (default) or a probability threshold (`decision probability`, `pc_threshold`); at 3e-7 on the public catalogue: [starlink-avoidance](starlink-avoidance.md) |
| What is screened | "high quality ephemerides", the operator's own and those other operators upload, with covariance; screening by the 19th Space Defense Squadron, cycles "every eight hours" | every satellite against the objects every 10 simulated minutes; covariance a constant model, growing with the time to the encounter if set ([phase3-collision-probability](phase3-collision-probability.md)); the satellites' own covariance not modelled |
| Who maneuvers, with another operator | "time-domain deconfliction": "the transiting satellite taking maneuver responsibility on long time horizons and SpaceX retaining maneuver responsibility closer to the Time of Closest Approach"; SpaceX "retains the ability to further maneuver" if the other party could not mitigate or only partly | the satellites in the way join an escape, or their manager refuses and the escape is planned without them ([phase3-collision-avoidance](phase3-collision-avoidance.md)); **no division of responsibility by time** |
| Coordination volume | "coordinated with other satellite operators hundreds of times" in six months; outside such agreements, other satellites maneuvered fewer than 20 times for SpaceX | not modelled as operators; clusters of one constellation coordinate |
| Newly launched satellites | injected around 300 km, "sparsely populated", screened before orbit raising; temporary catalogue numbers arranged before launch, ephemerides uploaded within hours | not modelled |
| Data quality from others | ephemeris outages, implausible trajectories, optimistic covariances named as difficulties | catalogue errors modelled as an along-track error with a stated sigma; no bad data from others |
| People in the loop | not described in the report | with eagent owners, every command is held for a person's approval ([phase3-collision-eagent](phase3-collision-eagent.md)) |

## A lesson for eSE

SpaceX's time-domain deconfliction is a way out of the problem eSE has not solved: satellites a few kilometres apart,
each threatened, planning escapes at the same moment that drift into one another (a train of five came within 393 m:
[phase3-collision-avoidance](phase3-collision-avoidance.md)). Dividing the responsibility by time (one party acts on the
long horizon and the other only near the closest approach, after seeing what the first did) removes the simultaneity
that made the train fail. It is the next design to try for coordinated escapes; not built yet.
