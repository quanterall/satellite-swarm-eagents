# Light satellite owner (Phase 0, step 2)

The light owner of [apps/swarm](../../apps/swarm) is one process per satellite. It holds the satellite's hot
state and decides about it: its health and alerts, `safe_hold`, and which commands it accepts. This harness
measures it the way [eagent_baseline](../eagent_baseline) measures the full eagent instance, and adds what
only a process of its own can do.

```
bench/light_owner/run.sh                    # 1000 10000 100000
bench/light_owner/run.sh 1000000
SSE_ERL_ARGS="-swarm partitions 128" bench/light_owner/run.sh 100000
```

It needs Erlang/OTP 27 and rebar3. The node runs only the `swarm` application: no eagent, no model, no
network.

## What it measures, per population

| Field | What |
|---|---|
| `start_us_per_owner` | time to start one owner under its partition's supervisor |
| `per_owner_bytes` | growth of memory and process count, divided by the owners, after a full garbage collection |
| `hot_state_bytes` | a sample's serialized hot state (`term_to_binary`), against the 8,192-byte cap (SAT-011) |
| `telemetry_round` | one sample to every owner, waited for, from one worker per partition: time, updates per second, peak owner mailbox |
| `commands` | up to 20,000 burns from 64 concurrent clients, each at the owner's current version: latency p50/p95/p99/max, outcomes; each is then sent again and must come back as a duplicate with no second effect |
| `recovery` | 20 owners killed one by one: time until each is found again under a new pid, and how many of 500 unrelated owners changed (must be 0) |

The report is `runs/light-owner-<time>/report.json`.

## Limits of this measurement

- **No Safety Validator, physics, durable events or manager yet.** A burn is accepted and recorded with the
  effect it declares. Those parts are steps 3-5 of Phase 0, and their cost will be added to these figures.
- **A restarted owner starts from its spec**, not from a snapshot (REC-002 comes with durable events).
- **One node.**
