# Simulation throughput (Phase 0, step 3)

How fast the swarm moves through simulated time (specification §17.2, "simulation throughput"): the clock,
the partition steppers, every owner advancing through the physics, and the barrier at each step.

```
bench/simulation/run.sh                     # 1000 10000 100000
bench/simulation/run.sh 1000000
SSE_STEPS=20 bench/simulation/run.sh 100000
```

## What it does

- **The population:** satellites on circular orbits over the six reference shells (Appendix C), spread
  over 72 planes.
- **The clock:** event-driven, with 30-second steps.
- **Two phases**, `SSE_STEPS` clock steps each (default 10):
  - **coast:** no burns;
  - **burning:** a tenth of the satellites burn prograde for the whole phase. Their RK4 integration at
    1-second steps is 30 integration steps per satellite per clock step.
- **Once, before the populations:** the physics alone on one process. That is two-body propagations of 30 s
  per second, and burning 30 s windows per second.

## What it reports, per population and phase

| Field | What |
|---|---|
| `step_ms_p50`, `step_ms_max` | wall time of one clock step: every owner advanced and the barrier closed |
| `sim_s_per_wall_s` | simulated seconds per wall-clock second |
| `owner_advances_per_s` | owner steps committed per wall-clock second |
| `missing_answers` | owners that did not answer a step in time (must be 0) |

## Limits

- **Two-body physics with thrust:** no J2, drag, power or thermal model yet (§10.3, P1).
- **No Safety Validator yet:** burns are accepted by the owner's own checks. The validator is step 5.
- **One node.**
