# Phase 0: corrections after the external review, and the measurements repeated

**5 December 2026.** An external review of the repository found correctness problems. They are fixed, each
with a test (67 tests, all passing), and the measurements were repeated on the corrected code. Every run was
on host A beside the federation's models, under the benchmark memory guard. Raw reports: [data/](data/),
`light-owner-corrected-*.json` and `corrected-*.json`.

## What was wrong, and what changed

| Finding | Correction | Shown by |
|---|---|---|
| The step-2 command benchmark measured no-op burns | Benchmark burns are 60 s prograde burns, and their effect is verified: exact propellant use, duplicates without a second effect | `bench/light_owner` |
| The clock could advance while satellites had not | A step counts only owners that advanced. Dead or silent owners are retried three times, then quarantined; a physics failure is quarantined at once; a fenced clock stops. Owners repeat a step to the same time without effect. | `swarm_recovery_test`, `swarm_clock_test` |
| A burst of crashes could end a whole partition | Owners are temporary children behind a keeper per partition. The keeper restarts from the store with backoff and quarantines crash loops (recorded, releasable). An owner supervisor that ends loses no satellite. | `swarm_recovery_test` |
| Idempotency for 16 commands only, lost on restart | A store per partition: snapshot and command outcome written together before the answer, outcomes kept until the deadline. A restored owner catches up through the physics, within 1 m of a twin that never crashed. | `swarm_recovery_test` |
| The clock checkpoint lost events; a corrupt one restarted time at zero | Versioned checkpoint with events, step id and watermark under a SHA-256. A corrupt checkpoint, or another run's, refuses to start. A supervised clock restarts from it with the next epoch. | `swarm_clock_test` |
| Managers counted a child's summary twice; a repeated goal left its caller waiting; no goal timeout | Once per child per time. Partial aggregates with a `missing` count. Repeated goals add a waiter. Goal timeouts by level, counted in satellites. | `swarm_hierarchy_test` |
| Manager epoch unchanged after a restart | A restarted manager takes the next epoch and tells its satellites | `swarm_hierarchy_test` |
| Two owners for one id; late telemetry overwrote state; physics inputs unchecked; result's satellite and frame unchecked; provisioning without rollback | All fixed | `sat_owner_test`, `swarm_physics_test`, `swarm_hierarchy_test` |

**Two more bugs turned up while doing this:**
- **A telemetry sample could move an owner's simulation time,** so the next physics step skipped a gap.
  Telemetry no longer touches simulation time.
- **The keeper quarantined satellites** whose supervisor was restarting, instead of waiting for it.

## The measurements, before and after

**The light owner with real burns** (the step-2 command figures were withdrawn):

| Owners | Burns | All verified | p50 | p95 | p99 | Restart p50 | Memory per owner |
|---:|---:|---|---:|---:|---:|---:|---:|
| 1,000 | 1,000 | exact propellant, duplicate on repeat, no second effect | 95 µs | 550 µs | 927 µs | 1.0 ms | 4.0 KB |
| 10,000 | 10,000 | same | 89 µs | 686 µs | 1.4 ms | 1.0 ms | 4.4 KB |
| 100,000 | 20,000 | same | 77 µs | 438 µs | 870 µs | 1.0 ms | 4.3 KB |

At rest an owner now costs 4.3 KB, against 3.4 KB before. The difference is the fields for recovery,
faults and deferral, and its snapshot in the store.

**Simulation, hierarchy and Safety Validator, 100,000 satellites:**

| Measure | Before the corrections | After |
|---|---:|---:|
| Simulation, coasting step p50 | 109 ms (58 ms in the step-7 runs) | 78 ms |
| Simulation, burning step p50 | 176 ms | 127 ms |
| Simulation, quarantined owners | n/a | 0 |
| Provisioning with managers | 1.3 s | 2.3 s |
| Goal to every satellite and back | 73-158 ms | 127-210 ms |
| Clock step with summaries | 81-110 ms | 160-198 ms |
| Memory per satellite with managers | 4.2 KB | 4.7 KB |
| Validator, every satellite at once: burns/s | 287,000 | 245,000 |
| Validator, command latency p50 / p99 | 485 µs / 2.7 ms | 529 µs / 3.2 ms |
| Validator processing p50 | 54 µs | 62 µs |

- **The correct system costs more:**
  - provisioning starts each owner through its keeper and writes its first snapshot;
  - each command is written to the store before it is answered;
  - each step tracks every owner's answer.
- **The step with summaries is about twice as slow as before** (160-198 ms against 81-110 ms). The cost is
  not yet broken down. It is the largest change, and the first thing to look at.
- **The simulation-only step measured faster** than step 3 did. On this shared host, runs vary by 7-17%, so
  the comparison is within that noise.

## Still open, and why the milestone is 1,000 satellites

- **The store is on disk only with `store_dir`.** These runs used memory tables, which survive owner and
  keeper restarts but not a node restart.
- **Partition isolation under load** (REC-007), **manager failover with state** (HIE-006), and **multi-node
  execution** are not done.
- **The next milestone** is the Phase 0 acceptance run at 1,000 satellites (§20.2): every one of its tests on
  the corrected system. Then 10,000 and 100,000 again, before any larger population.
