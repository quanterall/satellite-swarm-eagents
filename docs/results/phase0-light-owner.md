# Phase 0, step 2: the light satellite owner

> **Correction (5 December 2026).** The command figures below (latency, "all accepted", the duplicate check)
> measured burn commands without a direction or duration. The owner of that time accepted them without
> starting a burn, so these were no-op commands, not burns. They are withdrawn, and will be measured again
> with real burns after the corrections in [../STATUS.md](../STATUS.md). The memory, start, telemetry and
> restart figures are not affected.

**Measured 5 December 2026**, on the same host and Erlang/OTP 27 as step 1
([phase0-eagent-baseline.md](phase0-eagent-baseline.md)). Code: [apps/swarm](../../apps/swarm). Harness:
[bench/light_owner](../../bench/light_owner). Raw reports: [data/](data/), `light-owner-*.json`.

**What a light owner is.** One process per satellite (`sat_owner`), started under one of 64 partition
supervisors.
- **It holds:** the satellite's hot state from Appendix A (identity, orbit, propulsion, power, thermal),
  its `state_version`, at most 8 alerts and its last 16 commands.
- **It decides:** it checks each telemetry update against the limits, raising and clearing alerts. It
  enters `safe_hold` on invalid critical state. It accepts a command only at the current version, before
  its deadline and from a current manager epoch, and it answers a repeated idempotency key from its record.
- **Not yet included:** the Safety Validator, physics, durable events and managers. They are steps 3-5,
  and their cost comes on top of these figures.

The 1,000 and 10,000 run kept a 1 ms sleep in the restart timing, removed before the 100,000 and 1,000,000
run. So its restart times read about 1 ms high.

## Results

| Owners | Start, µs each | Memory per owner | Hot state (cap 8,192 B) | One telemetry sample to every owner | Updates per second | Command latency p50 / p95 / p99 | Restart p50 / max | Unrelated owners changed | Node memory |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1,000 | 10.7 | 3.2 KB | 167 B | 1.5 ms | 649,000 | 20 / 107 / 187 µs | (2.0 / 5.6 ms) | 0 of 500 | |
| 10,000 | 7.6 | 3.7 KB | 182 B (max 326) | 12 ms | 803,000 | 27 / 106 / 317 µs | (2.0 / 2.0 ms) | 0 of 500 | |
| 100,000 | 6.9 | 3.4 KB | 170 B | 125 ms | 798,000 | 28 / 159 / 458 µs | 65 µs / 3.0 ms | 0 of 500 | 0.56 GB |
| 1,000,000 | 8.0 | 3.4 KB | 183 B (max 341) | 1.26 s | 793,000 | 27 / 189 / 466 µs | 71 / 199 µs | 0 of 500 | 3.7 GB |

- **Telemetry** is sent from 64 workers, one per partition, and each update is waited for. No owner's mailbox
  grew: the peak was 0 at every population.
- **Commands** were burns from 64 concurrent clients: 20,000 at each population (1,000 and 10,000 at the
  smaller ones). All were accepted. Each was sent a second time and came back as a duplicate, with no second
  effect.
- **The state is small:** 170-340 bytes serialized, 2-4% of the specification's cap.

## Compared with the full eagent instance (after the eagent fixes)

| At 1,000,000 | Full eagent instance | Light owner |
|---|---:|---:|
| Memory per satellite | 5.2 KB | 3.4 KB |
| Creating all | 5.4 min | 8 s |
| Processes | none per instance; checks run as short processes | one per satellite, always |
| Checking every satellite once | 1,000,000 checks in about 60 s, 20,000-message bursts at the monitor | one telemetry round of 1.26 s, no queue |
| Reacting to one satellite | at its next scheduled check (default every 5 minutes) | in its own process, in microseconds |
| A command, with version, deadline and idempotency | not part of an eagent instance | p99 under 0.5 ms |

**Both fit 1,000,000 satellites on one DGX Spark.** Memory decides neither. The difference is in what each
does:
- **An eagent instance is a record.** A central monitor visits it on a schedule. That suits an owner that
  answers people about a device and looks at it every few minutes.
- **A light owner is a process.** It reacts to its satellite's telemetry and commands itself, in microseconds,
  and its failure touches no other satellite. That is what a control loop with a 10-second cycle (Appendix C)
  needs. One telemetry round for all 1,000,000 takes 1.26 s, about an eighth of such a cycle on one node.

**For the experiment:** the satellite agent is the light owner. It keeps what makes an eagent owner: its own
state, its alerts, its decisions, and people approving what is learned. eagent's own instances are kept for
what they are good at: owners that people talk to, at the cluster, plane and shell levels, and the model
analysis an incident needs (specification §7.9). Which of eagent's parts the light owner then uses (learned
procedures, the event log) is decided in the next steps, each measured with this harness.
