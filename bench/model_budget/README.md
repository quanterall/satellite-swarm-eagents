# The model budget under an anomaly burst (Phase 0, step 6)

```
bench/model_budget/run.sh                         # 100000 0.01 0.1
SSE_MODEL_DELAY_MS=500 bench/model_budget/run.sh 10000 0.05
```

**The run:** the swarm is provisioned and one clock step runs. Then a fraction of the satellites are put
below their battery limit at once, in two patterns:
- **spread:** every 1/fraction-th satellite, so each is in a different cluster;
- **neighbours:** a contiguous block, whole clusters of one region, as a correlated anomaly would hit them.

The clock then keeps stepping until every incident has an analysis, or 180 s of wall time pass.

**The model is a fake with a fixed answer time** (`SSE_MODEL_DELAY_MS`, default 2000 ms, about a local
model's). No real model is called. It runs under [bench/guard.sh](../guard.sh).

| Field | What |
|---|---|
| `satellites_affected`, `incidents` | satellites put out of limits; incidents opened, one per affected cluster |
| `questions_asked` | requests to the model gate (cluster level) |
| `satellite_level_calls` | requests from satellites themselves (must be 0) |
| `analyses` | how each incident was analysed: by the model, or by the rules and why |
| `wall_ms_until_all_analysed` | wall time until the last incident had its analysis |
