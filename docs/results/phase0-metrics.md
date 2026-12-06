# Phase 0, step 7: the metrics

**Measured 5 December 2026** on host A beside the federation's models, under the benchmark memory guard.
Code: [apps/swarm](../../apps/swarm) (`swarm_metrics`). Raw data: [data/](data/), `metrics-pair-*.json`
(the paired runs) and `metrics-snapshots-100000.jsonl` (snapshots from a 100,000-satellite run).

## What was built

`swarm_metrics` measures the running swarm itself (OBS-001, OBS-004, §17.2, §18).

**Counters on the hot paths:** each message class (telemetry, clock advance, command, summary, goal) counts
into an atomic `counters` array. Command and advance handling times go into log₂ histograms in the same
kind of array. That is one atomic add per message; when the metrics are off, nothing.

**A sampler**, every `metrics_interval_ms` (default 1 s). Each snapshot holds:

| Part | Contents |
|---|---|
| `run` | simulation time, clock epoch, satellites |
| `node` | memory (total, processes, ETS, binary), process count, run queue, scheduler utilization (average and busiest), reductions per second |
| `rates` | messages per second of each class since the last snapshot |
| `latency_us` | p50/p95/p99/max of the advance and command handling times |
| `classes` | for owners, cluster/plane/shell managers, the orchestrator, steppers, validator shards, the model gate and the clock: memory, mailbox length and reductions, p50/p95/p99/max |

- **Processes are sampled, not walked** (OBS-002): at most `metrics_sample` processes per class (default
  1,000), so the cost of measuring does not grow with the swarm.
- **Output:** snapshots are kept in memory (the last 600) and, with `metrics_log` set, appended as JSON lines
  with wall time and simulation time (§18.2).

**Tests:** 3 new, 45 in all, passing:
- a snapshot of a running swarm has every part, with exact advance counts (3 steps × 600 owners = 1,800);
- the JSON lines decode;
- the histogram percentiles land in the right buckets.

## Overhead (OBS-005)

Paired runs of the step-3 simulation at 100,000 satellites, 20 steps per phase, alternating metrics off and
on. Same build, same host.

| Run | Coasting step p50 | Burning step p50 |
|---|---:|---:|
| off | 58.4 ms | 94.3 ms |
| on | 57.0 ms | 94.4 ms |
| off | 65.2 ms | 110.6 ms |
| on | 59.2 ms | 111.6 ms |

**The overhead is below what this host can resolve.** Two runs with the metrics off differ by 7-17%, because
the host also serves the federation's models. No run with the metrics on is slower than its pair beyond
that. The specification's ceiling is 5% (OBS-005). A precise figure needs the dedicated host.

**The steps here are faster than step 3 measured** (58 ms coasting at p50, against 109 ms). The cause is not
established; it is not the metrics, since the "off" runs are as fast.

## A snapshot at 100,000 satellites, during a step

| Measure | Value |
|---|---:|
| Owner advances per second | 1.6 million |
| Advance handling p50 / p99 | 2 / 8 µs |
| Command handling p50 / p99 | 16 / 64 µs |
| Owner memory p50 / max (sampled 1,000, hibernated between steps) | 1.6 / 5.8 KB |
| Owner mailboxes, max | 0 |
| Scheduler utilization, average / busiest | 46% / 92% |
| Reductions per second | 293 million |
| Node memory | 0.40 GB |

## Not yet included

- **An HTTP endpoint** for the snapshots: VIS-001, the read-only interface for the visualization.
- **The dashboards of §18.1:** the visualization tenant, built last.
