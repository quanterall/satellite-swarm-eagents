# The hierarchy (Phase 0, step 4)

The managers of [apps/swarm](../../apps/swarm): `swarm_provision` builds a constellation from the scenario
profile, and `swarm_mgr` runs one process per cluster, plane and shell manager, plus the constellation
orchestrator.

```
bench/hierarchy/run.sh                       # 10000 100000
SSE_FANOUT=100 bench/hierarchy/run.sh 10000
```

The harness runs under [bench/guard.sh](../guard.sh): a memory cap (`SSE_MEM_MAX_GB`, default 4) and a reserve
the host keeps (`SSE_RESERVE_GB`, default 4).

## What it measures, per population

| Field | What |
|---|---|
| `provision` | satellites and managers started from the scenario, and the time it took |
| `memory_per_satellite_bytes` | growth of node memory per satellite, managers included, after a full GC |
| `goal_round_ms` | one goal from the orchestrator to every satellite and back, acknowledged; three runs |
| `goal_counts` | accepted, rejected and duplicate answers, which must add up to the population |
| `step_ms` | a 30 s clock step, every satellite advancing and reporting its summary upward |
| `aggregate_after_step_ms` | how long after the step the orchestrator holds the aggregate of every satellite |
