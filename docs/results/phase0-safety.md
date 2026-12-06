# Phase 0, step 5: the Safety Validator

**Measured 5 December 2026** on host A beside the federation's models, under the benchmark memory guard.
Code: [apps/swarm](../../apps/swarm) (`swarm_safety`, `swarm_safety_shard`, `sat_owner`). Harness:
[bench/safety](../../bench/safety). Raw reports: [data/](data/), `safety-*.json`.

## What was built

| Requirement | How |
|---|---|
| SAFE-001, SAFE-005, SAFE-INV-01: every burn through the validator, no bypass | `sat_owner:start_burn/3` is the only code that starts a burn, and it takes the validator's approved decision as its argument. A validator that cannot be reached rejects the burn (`validator_unavailable`); it is never skipped. |
| SAFE-002: the checks | expiry, state version, manager epoch, Δv bound, burn length, propellant reserve, electrical energy against the battery's minimum, thermal envelope, overlapping burns |
| SAFE-003: machine-readable reasons | every failed check is named (`delta_v_exceeds_limit`, `propellant_reserve`, ...), all of them when several fail, with the figures checked: Δv, propellant, power, energy |
| §12.3: outcomes | approved, rejected, cancelled (expired), safe_hold, deferred (telemetry older than the policy allows) |
| SAFE-006: decision record | every decision is appended to its shard's audit log (OTP `disk_log`), with the policy version |
| SAFE-007: a stateless pool | 64 shards, routed by the satellite's cluster. A shard holds no satellite state; the decision is a pure function of the command, a state snapshot and a versioned policy. |
| SAFE-008: bounded deferral | at most `deferred_max_pending` per shard; past that, rejected (`deferral_overflow`) and escalated. A deferred burn is decided again when fresh telemetry arrives. On each clock step the shards end deferrals older than `deferred_max_age_s`: the owner records the rejection, and the cluster manager receives the escalation. The simulation never waits for a deferral. |

**Electrical power** is the kinetic jet power estimate of §10.5, P = T·Isp·g0 / (2η), labelled as such in
the policy (η = 0.5, synthetic).

**Tests:** 11 new, 37 in all, passing:
- every check and outcome;
- the figures against hand calculations;
- a rejected burn leaves no burn behind;
- a deferred burn is approved on fresh telemetry, and its idempotency key then answers with the final outcome;
- a deferral that waits too long ends, is recorded and is escalated to its cluster manager;
- deferral overflow is rejected;
- a stopped validator shard means rejection, not bypass;
- every decision is in the audit log.

## Results

| Satellites | Burst | Burns | Burns per second | Command latency p50 / p95 / p99 / max | Outcome |
|---:|---|---:|---:|---:|---|
| 10,000 | 10% | 1,000 | 219,000 | 116 / 476 / 620 µs / 1.3 ms | all approved |
| 10,000 | 100% | 10,000 | 305,000 | 384 µs / 1.5 / 2.3 / 4.0 ms | 9,000 approved; 1,000 refused (still burning) |
| 100,000 | 10% | 10,000 | 297,000 | 108 / 429 / 728 µs / 1.9 ms | all approved |
| 100,000 | 100% | 100,000 | 287,000 | 485 µs / 1.8 / 2.7 / 11 ms | 90,000 approved; 10,000 refused (still burning) |

**The validator's own time at 100,000:**
- processing p50 54 µs, p95 488 µs, p99 964 µs, audit write included;
- queue wait p50 92 µs, p99 1.9 ms;
- no deferrals, no escalations.

**The audit log:** 33 MB for 110,000 decisions, about 300 bytes each. Peak memory at 100,000 was 1.32 GB,
under a 3 GB cap, with 8 GB left free for the host's services.

**In the 100% burst every satellite asked at once.** The tenth whose burn from the first burst was still
running was refused for a conflicting burn. That is the validator working, not a failure.

## Not yet included

- **The minimum-separation check** (SAFE-004, P1): it needs conjunction screening (Phase 3).
- **A real power model** (SIM-005, P1): the check uses the battery state the owner holds.
- **Procedures** proposing burns: they will go through the same `start_burn/3` path (SAFE-005).
