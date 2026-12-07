# The Safety Validator under load (Phase 0, step 5)

Every burn goes through the Safety Validator. This harness sends burn bursts through the whole path: the
owner's own checks, the validator shard (`swarm_safety_shard`), the decision (`swarm_safety`) and the
audit record.

```
bench/safety/run.sh                     # 10000 100000
```

It runs under [bench/guard.sh](../guard.sh). The audit logs are written to the run directory.

## What it measures, per population

| Field | What |
|---|---|
| `burst_10pct` | a tenth of the satellites command a 30 s burn at once, from 64 clients |
| `burst_100pct` | then every satellite at once, from 256 clients. The tenth still burning from the first burst is refused (`conflicting_burn`), as it should be. |
| `latency_us` | command latency, the owner's call through the validator and back |
| `validator` | the shards' own figures: requests, decisions, queue wait, processing time (audit write included), deferrals and escalations |
