# Phase 1: the sizing table

**5 December 2026.** Specification §23.1 and Appendix F ask for the manager counts and the logical process
count at each scale stage.

- **Counts:** computed by `swarm_provision:plan/1` with the default scenario: six shells, 72 planes per
  shell, clusters of at most 10. A test checks the plan against a real provisioning.
- **Projections:** the last three columns are linear projections from measurements at 100,000, not
  measurements. They are marked as such.

| Satellites | Cluster managers | Plane managers | Shell managers | Orchestrator | Logical processes (minimum) | Memory, projected | Step CPU, projected | Step on 20 cores, projected |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 432 | 432 | 6 | 1 | 1,871 | 5 MB | 0.02 s | 1.4 ms |
| 10,000 | 1,296 | 432 | 6 | 1 | 11,735 | 47 MB | 0.24 s | 13 ms |
| 100,000 | 10,368 | 432 | 6 | 1 | 110,807 | 0.47 GB | 2.4 s | 135 ms |
| 500,000 | 50,112 | 432 | 6 | 1 | 550,551 | 2.3 GB | 12 s | 0.67 s |
| 1,000,000 | 100,224 | 432 | 6 | 1 | 1,100,663 | 4.7 GB | 24 s | 1.35 s |

## How to read it

- **At 1,000, clusters are not full.** 72 planes per shell leave 2-3 satellites per plane, so a cluster holds
  2-3 satellites, not 10. From 10,000 on they are full.
- **Plane and shell counts stop growing:** 432 planes and 6 shells at every size from 1,000 up. Growth is
  all in the satellites and their cluster managers, about one manager per ten satellites.
- **Memory, projected:** 4.7 KB per satellite, managers and the store included, as measured at 100,000
  ([corrections](phase0-corrections.md)). The node's own base, about 0.1 GB, is not included.
- **Step CPU, projected:** 24 µs of CPU per satellite per 30-second clock step, all work included, as
  measured at 100,000 ([step cost](phase1-step-cost.md)).
- **Step on 20 cores, projected:** that CPU over 20 schedulers that are 89% busy, as measured. For
  comparison, 10,000 measured 14-18 ms and 100,000 measured 153-194 ms; the projection is a little
  optimistic.
- **Physical processes** are the logical count plus the infrastructure: 64 partitions, each with an owner
  supervisor, a manager supervisor, a keeper, a stepper and a validator shard; the clock, the model gate,
  the metrics. That is about 330 more.
