# Phase 0, step 6: the model budget

**Measured 5 December 2026** on host A beside the federation's models, under the benchmark memory guard,
with a fake model (2 s per answer). **No real model was called.** Code: [apps/swarm](../../apps/swarm)
(`swarm_model`, `swarm_mgr`). Harness: [bench/model_budget](../../bench/model_budget). Raw report:
[data/model-budget-100000.json](data/model-budget-100000.json).

## What was built

| Requirement | How |
|---|---|
| MOD-001: a no-model path for every decision | Every caller hands the gate (`swarm_model`) the answer it will use without a model. The gate returns it, with the reason, whenever the model is not used: no budget at the level (satellites), budget spent, queue full, deadline passed, model failed. |
| MOD-002: a budget per level | Calls per simulated minute, a token bucket refilled by simulation time, so it means the same at any run speed. Calls at once. A bounded queue with wall-clock deadlines. Defaults per level: satellite 0, cluster 60/min and 4 at once, plane 10 and 1, shell 2 and 1, constellation 1 and 1. |
| MOD-003: one analysis per cluster incident | A satellite's summary carries its alert kinds. When a cluster first has degraded or held satellites, its manager opens one incident and asks once, with a rule-based analysis as the no-model path. The incident closes when the cluster is healthy again. |
| DET-002: recorded answers, replay without the model | Every outcome is recorded: the model's answers with model, version and request hash; the no-model ones with their reason. With `model_mode = replay` the gate answers from the record, by the request's key, and never calls the model. |

**Tests:** 5 new, 42 in all, passing:
- satellites never call;
- the budget runs out and refills with simulation time;
- concurrency, a full queue and a passed deadline;
- two clusters in trouble ask exactly twice, and a healed cluster closes its incident without asking again;
- **a replay gives identical analyses, with a backend that could not answer in time**, so any real call would
  have failed the test.

## Results at 100,000 satellites

Cluster budget: 60 calls per simulated minute, 4 at once, a queue of 200. Fake model: 2 s per answer.

| Anomaly | Satellites affected | Incidents = questions asked | Without the cluster rule | By the model | By the rules (budget spent) | Asked by satellites | All analysed after |
|---|---:|---:|---:|---:|---:|---:|---:|
| 1%, spread | 1,000 | 1,000 | 1,000 | 60 | 940 | 0 | 30 s |
| 1%, neighbours | 1,000 | **104** | 1,000 | 60 | 44 | 0 | 30 s |
| 10%, spread | 10,000 | 10,000 | 10,000 | 60 | 9,940 | 0 | 30 s |
| 10%, neighbours | 10,000 | **1,036** | 10,000 | 60 | 976 | 0 | 30 s |

- **Correlated anomalies cost ten times fewer questions.** Clusters hold 10 satellites, so neighbours that
  fail together ask about a tenth as many questions as satellites affected. A spread anomaly has one
  affected satellite per cluster, so there it saves nothing. A plane-level analysis would be the next
  saving.
- **The budget holds:** the model answered 60 incidents, the budget for one simulated minute. Every other
  incident got the rule-based analysis at once, instead of a queue of thousands of questions.
- **Every incident had an analysis within 30 s:** 60 model answers at 4 at a time, 2 s each.
- **The model was never on a satellite's path.** No satellite asked it, and nothing in the control loop
  waited for it.

## Not yet included

- **The real model:** a backend that calls the local model through pearl. Replay and the budget need nothing
  more. The fake backend is the only one now, so no test or benchmark can load host A's models.
- **Plane and shell levels asking about their clusters' incidents together** (§9.2), and people approving
  what is learned (HUM-001).
