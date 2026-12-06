# Phase 0, step 4: the hierarchy

**Measured 5 December 2026** on host A beside the federation's models, under the benchmark memory guard.
Code: [apps/swarm](../../apps/swarm) (`swarm_provision`, `swarm_mgr`). Harness:
[bench/hierarchy](../../bench/hierarchy). Raw reports: [data/](data/), `hierarchy-*.json`.

## What was built

- **Provisioning** (SYS-003, SYS-004, SYS-006): a constellation from the scenario profile (Appendix C).
  - Satellites are spread over the six shells, then over 72 planes per shell, then into clusters of 10.
  - Orbits are circular: a shell's altitude band is spread over its planes, the ascending nodes over 360°,
    the satellites along their plane.
  - The same scenario gives the same ids and orbits.
- **A manager per cluster, plane and shell, and the constellation orchestrator:** one process each, under
  partitioned supervisors.
  - **Goals down** (HIE-001, HIE-004, HIE-005): asynchronously, at most `fanout_limit` in flight per
    manager. Each command carries the manager's epoch, and a satellite refuses an epoch older than one it
    has seen (§9.5). Each child answers once. The counts go up level by level until the orchestrator
    knows how many satellites accepted, refused, or had already applied the goal.
  - **Summaries up** (HIE-002, HIE-003, HIE-007): after each clock step every satellite reports a compact
    summary to its cluster manager. Every manager passes one aggregate to its parent once all its
    children have reported for that time, and keeps only its latest aggregate. No manager talks to more
    than its own children and parent.
- **Goals and burns differ:** a goal changes no physical state and may come without a state version; a burn
  still needs one.

**Tests:** 6 new, 26 in all, passing:
- the tree is built as specified;
- the same scenario gives the same constellation;
- a goal reaches all 1,000 satellites once, and sent again is answered as a duplicate by every one;
- a fan-out limit of 2 still completes;
- an obsolete manager epoch is refused;
- after two clock steps the orchestrator holds the aggregate of all 1,000.

## Results

| Satellites | Managers (cluster / plane / shell / top) | Provisioning, all | Memory per satellite, with managers | Goal to every satellite and back | Clock step with summaries | Aggregate complete after the step | Peak memory |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10,000 | 1,735 (1,296 / 432 / 6 / 1) | 0.11 s | 4.7 KB | 7-16 ms | 7.5-10.5 ms | 0-3 ms | (run under 1 s) |
| 100,000 | 10,807 (10,368 / 432 / 6 / 1) | 1.3 s | 4.2 KB | 73-158 ms | 81-110 ms | 0.02 ms | 1.64 GB |

- **Every goal was acknowledged by every satellite:** 10,000 and 100,000 accepted, none refused, none
  duplicated.
- **The step does not slow down:** a clock step with every satellite also reporting upward takes 81-110 ms
  at 100,000. Step 3 measured 109 ms (p50) for the same step without the summaries.
- **The upward path finishes with the step:** each manager's aggregate is ready as soon as its last
  child's is. By the time the clock step returns, the orchestrator already holds the aggregate of all
  100,000 satellites.

## Not yet included

- **Manager failover** and membership changes (HIE-006, HIE-009, P1).
- **A manager that never hears from one child** holds that simulation time's aggregate back; only the
  next complete time is reported. Reporting partial aggregates after a deadline is still to come.
- **The comparison with managers multiplexed by worker processes** (§23.1).
- **eagent instances as managers** for the levels where people talk to them (§7.9, HUM-001).
