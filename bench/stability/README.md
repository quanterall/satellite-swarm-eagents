# Stability (Phase 1's exit gate)

```
bench/stability/run.sh                 # 10,000 satellites, 30 minutes of wall time
bench/stability/run.sh 2000 2          # a quick trial
```

**What runs.** The swarm runs with everything at once, for a fixed wall time: 30-second clock steps,
event-driven, and on top of them:

| Every | What |
|---|---|
| step | telemetry from 1% of the satellites; a 30 s burn commanded to 0.2% of them, through the Safety Validator and the store |
| 20 steps | a goal from the orchestrator to every satellite, its round trip timed |
| 50 steps | a propulsion fault on one satellite; the previous one cleared |
| 100 steps | an owner killed |
| 400 steps | a cluster manager killed |

The metrics write a snapshot every second (`metrics.jsonl`). It runs under [bench/guard.sh](../guard.sh), and
the run directory holds `manifest.json`, `report.json` and `metrics.jsonl`.

**It passes when all of these hold:**
- no satellite was quarantined;
- every goal was answered for every satellite: accepted + duplicate + rejected equals the population, and
  none timed out;
- no sampled mailbox exceeded 10,000 messages (§23.5);
- node memory at the end is within 10% of the memory after the first minute;
- the step time's p99 in the last quarter is at most 1.5 times that of the first quarter.

**What it found the first time:** the command ledger grew without bound, because goals had one-year
deadlines and the per-step prune scanned the growing ledger. That led to the command horizon
(`command_horizon_s`) and pruning every 10 steps.
