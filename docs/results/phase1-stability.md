# Phase 1: the 10,000-satellite stability run (exit gate)

**Run 5 December 2026, 19:19-19:50 EET**, on host A beside the federation's models, under the memory guard (3 GB
cap, 4 GB reserve; peak 0.62 GB). Harness: [bench/stability](../../bench/stability). Run, with its manifest and
every second's metrics: [history/stability-20261205-191903](history/stability-20261205-191903/).

**Phase 1's exit gate (§21) passes:** 10,000 satellites stable for 30 minutes of wall time, with bounded
fan-out and observable latency.

## What ran

The run lasted 30 minutes of wall time, in 30-second clock steps: **103,700 steps, 36 simulated days.**

| Load, all at once | In total |
|---|---:|
| Telemetry from 1% of the satellites each step | about 10 million samples |
| A 30 s burn commanded to 0.2% each step, through the Safety Validator and the store | 2,074,000 commands: 2,071,922 accepted, 1,892 duplicates, 186 refused |
| A goal from the orchestrator to every satellite every 20 steps | 5,185 goals |
| A propulsion fault every 50 steps, the previous one cleared | about 2,070 |
| An owner killed every 100 steps | 1,037 |
| A cluster manager killed every 400 steps | 259 |

## Results

| Check | Result | Pass |
|---|---|---|
| No satellite quarantined | 0, after 1,037 owner and 259 manager kills | yes |
| Every goal answered by every satellite | 5,185 of 5,185; round trip p50 37 ms, p99 88 ms, max 179 ms | yes |
| Mailboxes bounded (≤ 10,000, §23.5) | largest sampled: 174 messages | yes |
| Memory stable (≤ 10% drift) | 302 MB after the first minute, 326 MB at the end: +7.9% | yes |
| Step time stable (last-quarter p99 ≤ 1.5 × first) | p99 30.5 ms in the first quarter, 27.7 ms in the last | yes |

**Step time over the whole run:** p50 11 ms, p95 19 ms, p99 36 ms, max 225 ms. The steps here carry the whole
load, against 14-18 ms for a bare hierarchy step at 10,000.

## Caveats

- **The host was shared,** as in every run here: host A served the federation's models throughout. For about 9
  seconds around 19:27 the project's own test suite also ran on it.
- **Memory grew 7.9%,** inside the 10% limit but not zero. Whether it levels off needs a longer run.
- **This is 10,000 on one node.** The next stage, 100,000 (§20.3), asks for 60 minutes with a node or manager
  recovery test; the manager recovery is in this run already.
