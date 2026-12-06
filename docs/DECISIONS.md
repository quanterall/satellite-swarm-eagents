# Decisions and open questions

## Decided (5 December 2026)

- **Name:** satellite-swarm-eagents. The specification's earlier working name referred to another
  company's project; that name stays only where the public concept that inspired the experiment is
  cited.
- **Where it is built:** here, together with eagent. eagent is changed where the experiment needs it,
  in eagent's own repository, and released from there.
- **Hosting:** a separate DGX Spark will host the experiment at the end. Until then, the development
  runs at 1k and 10k fit beside the models on the federation's DGX Sparks.
- **Visualization:** a separate tenant of an existing platform, built last. It reads the experiment's
  metrics and events; no code of that platform lives in this repository.
- **Licence:** Apache-2.0, Copyright Quanterall.

The specification (edition 1.3) now carries these findings and open points as requirements: §7.9 (model budget, human
oversight, recorded model answers, visualization API), §22.4 (eagent 0.3.1) and Appendix E.2.

## Findings from reviewing eagent 0.3.1 against the specification

The specification's first open decision, what one eagent instance costs at runtime (22.2), can be
partly answered from the code:

| Part of eagent | Today | What 1M would need |
|---|---|---|
| An instance (profile) | a JSON file each, all of them held by one process, `device_profiles` | instances partitioned over processes and nodes |
| The monitor | every 30 s it lists every instance through that process and starts a check for each one due | checks driven by each owner's own schedule and the simulation clock |
| The agent process | `agent_instance`, started on first use; it selects a model when it starts | a light owner process; the model selected per cluster, when needed |
| Metrics, alerts, procedures | one node-wide table each, saved whole as a snapshot | partitioned tables; events appended, snapshots incremental |
| A request | the eight-phase pipeline, built for a person's question | a short control path for routine work |

**Measured since (5 December 2026, [results/phase0-eagent-baseline.md](results/phase0-eagent-baseline.md)):**
the resident cost was overestimated above. An instance costs 3–9 KB in memory, so 1M fits on one DGX Spark.
The limits are four O(N) algorithms in single processes: creating an instance, starting an agent, the
monitor's tick that wakes every instance at once, and its full scan per tick. They are fixed in eagent.

So Phase 0 measures two things:

1. **The full eagent instance as it is**, as the baseline (specification 21.1, step 1).
2. **A light satellite owner** built from eagent's parts: owner state, procedures, alerts, the safety
   gate.

The difference between the two is a result in itself. It also says what eagent should change.

## Benchmark memory (5 December 2026)

A 1,000,000-satellite simulation run froze host A: it took the memory the federation's services needed.
Every benchmark now runs under bench/guard.sh: a hard cap (systemd scope, MemoryMax), a reserve the host
keeps for its services, and a watchdog. On host A, beside the full stack, runs stay at about 300,000
satellites or fewer; 1,000,000-scale runs wait for the dedicated hosting DGX.

## Open

- **The model budget.** A DGX Spark answers a few model requests per second. An anomaly burst of 1%
  of 1M satellites would be 10,000 requests. The experiment needs a model-call budget per manager
  level, a path for every decision that works with no model, and incidents raised once per cluster,
  not once per satellite.
- **Where people stay in the loop.** eagent's rule is that nothing acts until the responsible person
  approves. At this scale the safety gate takes that role per satellite. A person, an owner per shell
  or plane, should approve procedure promotion (candidate → canary → active) and handle escalations.
- **Replay with a model.** A replay cannot call a model again and expect the same answer. Model
  answers must be recorded in the event log and replayed from it.
- **Reference hardware.** DGX Spark: 20 Arm cores and 128 GB of unified memory, shared with the
  models. At about 10 KB per agent, 1M agents need about 10 GB. At about 100 KB per agent they do
  not fit beside the models.
- **The references** in the specification: the FCC order is linked from a non-FCC host, and Orekit
  from its test site. Both should be replaced with stable links before the repository is public.
