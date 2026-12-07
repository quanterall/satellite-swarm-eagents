# Phase 0 acceptance at 1,000 satellites

**Run 5 December 2026** on host A beside the federation's models, under the benchmark memory guard (2 GB cap,
peak 0.17 GB). Scenario: [apps/swarm/test/swarm_acceptance.erl](../../apps/swarm/test/swarm_acceptance.erl).
Runner: [bench/acceptance](../../bench/acceptance). Raw report: [data/acceptance-1000.json](data/acceptance-1000.json).

**All eight acceptance tests of §20.2 pass:** nine checks, with station-keeping and formation counted
separately.

## The scenario

**Setup:**
- 1,000 satellites over six shells with 12 planes each, 223 managers.
- Each satellite starts up to ±1.5 km off its plane's altitude.
- A synthetic 0.2 N thruster (Isp 1,500 s).
- 12 simulated hours in 30 s steps.

**During the run:**
- Shell S1 gets a station-keeping goal: 560 km ± 0.5 km.
- Shell S2 gets a formation goal.
- At 1 h, one satellite of S3 has its thruster fail.
- A satellite of S4 is killed mid-run.
- Stale, expired and repeated commands are sent to another satellite.

The whole scenario then runs a second time from scratch, for the replay comparison.

## Results

| # | Test (§20.2) | Result | Evidence |
|---|---|---|---|
| 1 | Create and stop | pass | 1,000 satellites and 223 managers provisioned in 20 ms; after stopping, 42 processes left of 367 before the run (none of the swarm's) |
| 2 | Unique ids, state versions, membership | pass | 1,000 unique ids; every satellite a child of its existing cluster manager at epoch 1 |
| 3 | Station-keeping | pass | all 167 satellites of S1 between 559.51 and 560.49 km (mean altitude); maximum eccentricity 0.00012 |
| 3 | Formation | pass | all 24 clusters of S2 within 0.55 km (mean 0.22 km) |
| 4 | Propulsion fault | pass | alert `propulsion_fault`; satellite degraded; its cluster manager opened an incident with an analysis (fake model); a later burn refused (`propulsion_fault`); not burning at the end |
| 5 | Stale, expired, duplicate commands | pass | `stale_state_version`; `command_expired`; a repeat answered `duplicate` before and after clock steps; propellant unchanged by it |
| 6 | Killed owner | pass | back from its snapshot, caught up with the clock, no other owner changed |
| 7 | Metrics | pass | every process class sampled; owner memory p50 1.7 KB (max 7.7 KB); command handling p50 8 µs, p99 256 µs; advance p50 4 µs, p99 512 µs |
| 8 | Replay | pass | **all 1,000 final states bit-identical between the two runs**, the killed and restored satellite included |

**12 simulated hours, run twice, took 6.3 s of wall time.**

## What the scenario needed that was built for it

- **Station-keeping, the first local procedure** (SAT-008):
  - **What it does:** with a station-keeping goal, a satellite checks its *mean* altitude after each step: the
    semi-major axis minus the Earth's radius. Outside the tolerance, it proposes its own burn, prograde or
    retrograde, sized from the Δa it needs, and the burn goes through the Safety Validator. No model is
    involved.
  - **Why mean altitude:** the first version acted on the instantaneous altitude |r|. That rises and falls
    around a slightly eccentric orbit, so its burns pumped the eccentricity up: clusters that started 3 km
    apart ended 12 km apart.
- **The formation is radial:** a cluster manager turns a formation goal into station-keeping at its cluster's
  mean altitude, known from its satellites' summaries, which now carry altitude. Along-track spacing is not
  modelled.

## Phase 0 exit criteria (§20.3, 1k stage)

| Criterion | Met |
|---|---|
| All Phase 0 acceptance tests pass | yes, at 1,000 satellites |
| Baseline cost per agent recorded | yes: owner memory 1.7 KB (p50); 4.3-4.7 KB per satellite with managers and the store at 10,000-100,000 ([corrections](phase0-corrections.md)) |
| Command latency recorded | yes: handling p50 8 µs here; end to end through the Safety Validator and the store, p50 77-95 µs and p99 0.9-1.4 ms at 1,000-100,000 ([corrections](phase0-corrections.md)) |

## Limits

- **One node, synthetic spacecraft parameters, two-body physics, a fake model backend.**
- **The procedure is fixed code, not learned:** the learned-procedure lifecycle (LRN-001 to LRN-003) is not
  built.
- **The store ran in memory tables,** which survive owner and keeper restarts but not a node restart.
