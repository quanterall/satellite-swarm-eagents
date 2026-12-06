# Phase 0, step 3: the simulation

**Measured 5 December 2026** on host A (DGX Spark, Erlang/OTP 27), beside the federation's models, under the
benchmark memory guard ([bench/guard.sh](../../bench/guard.sh)). Code: [apps/swarm](../../apps/swarm).
Harness: [bench/simulation](../../bench/simulation). Raw reports: [data/](data/), `simulation-*.json`.

## What was built

| Part | What it does | Specification |
|---|---|---|
| `swarm_orbit` | Two-body motion: the universal-variable Kepler solution, exact on any orbit. Cartesian state in a named inertial frame; elements derived for reporting. | §10.3, §10.4, SIM-003 |
| `swarm_physics` | The physics contract: a versioned, pure calculation from (state, version, window, burn) to a result with model version, input version, result epoch, consumed propellant and diagnostics. Burns are RK4 at 1 s, with mass flow T/(Isp·g0). | §10.5, §10.8, SIM-004, SIM-007 |
| `sat_owner` | Commits a physics result only after checking it: its own version, the step's time, the model version. Refuses steps from an older clock epoch. A burn command schedules a burn; the propellant used is what the physics says. Hibernates between steps. | SIM-008, §8.3, CLK-001 |
| `swarm_clock` | The run's only time authority, in integer nanoseconds. Registered once per run in the cluster; each start gets the next `clock_epoch`; a checkpoint per step. Event-driven, accelerated and real-time modes. Steps stay on the step grid; events stop it in between and run in the order (sim_ns, priority, partition, event id), after every partition has reached their time. | §10.1, §10.2, §23.4, SIM-001, SIM-002, CLK-001, CLK-002 |
| `swarm_stepper` | One per partition: sends its owners the step, counts their answers and tells the clock its partition has reached the time. An owner that does not answer in 30 s is reported missing; it does not stop the run. | §23.2, REC-007 |

## Tests (20, all passing)

- **Physics against physics:**
  - one orbital period returns to within 1 cm;
  - a quarter period moves 90°;
  - energy is conserved to 1e-12;
  - 200 steps of 30 s agree with one step of 6,000 s within 1 cm;
  - a burn's mass flow matches T/(Isp·g0) to 1e-9, and its energy gain matches the rocket equation within 1%;
  - a burn that outlasts its propellant stops;
  - identical requests give identical results.
- **The clock:**
  - steps move every owner;
  - events run in key order at their own times;
  - **the same scenario run twice ends in bit-identical states (DET-001)**;
  - a second clock for the same run is refused;
  - a restarted clock resumes from its checkpoint with the next epoch, and owners refuse the old one;
  - the accelerated mode never runs ahead of wall time × rate.

## Results

| Satellites | Coast: wall time per 30 s step (p50) | Simulated s per wall s | Burning 10%: step (p50) | Simulated s per wall s | Owner steps per s | Peak memory | Missing answers |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10,000 | 5.6 ms | 5,400 | 9.6 ms | 3,100 | 1.8 million | 0.13 GB | 0 |
| 100,000 | 109 ms | 252 | 176 ms | 168 | 0.84 million | 0.56 GB | 0 |

**Physics alone, one process:** 1.87 million two-body steps of 30 s per second; 30,000 burning steps of 30 s
per second (0.9 million RK4 integration steps).

**At 100,000 satellites the whole swarm runs 168-252 times faster than real time** on one node that is also
serving the models.

## The crash, and what changed

**A first run at 1,000,000 froze host A.** The first version of the owner left each step's physics garbage in
its heap. In the simulation an owner grew to about 32 KB, against 3.4 KB at rest: at 1,000,000 satellites
that is about 32 GB. host A had about 18 GB free beside its models.

Two changes:

1. **Owners hibernate after each step**, which compacts the heap. Memory per satellite in the simulation is
   back to about 4 KB, and steps got faster (5.6 ms instead of 14 ms at 10,000).
2. **Every benchmark now runs under bench/guard.sh:**
   - a hard memory cap in a systemd scope, so the kernel kills the benchmark and nothing else;
   - a reserve the host must keep for its services, or the run does not start;
   - a watchdog that stops the run if the host falls below the reserve.

   Defaults: cap 4 GB, reserve 4 GB.

**On host A runs stay at or below about 300,000 satellites.** It has 8-13 GB free beside the full federation
stack. 1,000,000 needs about 5-6 GB at peak, by the 100,000 measurement, and runs on the dedicated host.

## Not yet included

- **More physics:** J2, drag, power and thermal (§10.3, §10.6, P1).
- **More of the system:** the Safety Validator (step 5), durable events and replay from them (step 5),
  managers (Phase 1).
