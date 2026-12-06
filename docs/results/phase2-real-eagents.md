# Real eagent instances as the satellites' owners

5–6 December 2026, host A, every run under `bench/guard.sh` (memory cap, 4 GB reserve for the host's
other services, watchdog). Raw reports: [history](history/HISTORY.md), runs `eagent-owners-*` and
`eagent-ops-*`.

Until now every satellite's owner was the light owner (`sat_owner`, one gen_server). Here each
satellite and each cluster also has a **full eagent instance** ([eagent](https://github.com/quanterall/eagent)),
in the same Erlang node, used the way eagent is meant to be used:

- the satellite process stays the device: its state, the physics (`swarm_physics`, `swarm_power`),
  commands and the Safety Validator;
- its eagent instance is the owner agent: a profile with the satellite's metrics and their limits,
  the satellite's own HTTP API with write access, a human owner ("operator") who approves writes, and a
  dependency on its cluster's eagent instance (`swarm_eagent`);
- after every clock step the satellite records its readings into eagent's metric store.

Except in the section "With the real model", the model behind eagent is **not a real model**: a scripted stand-in (`bench/eagent_ops/eo_model.erl`)
answers after 200 ms and drives eagent's tools the way an operator's model would, deciding from what
the tools return. The runs show that eagent's whole path works at this scale and what it costs; they
say nothing about the quality of a real model's answers.

## What a run does (`bench/eagent_ops`)

With the simulation running at 60× real time throughout (a 30 s step every 0.5 s of wall time):

1. provision every satellite and cluster with its eagent instance;
2. 1% of the satellites get failed battery cells (capacity 200 Wh, below the 400 Wh limit: a lasting fault);
3. eagent's own monitor checks every satellite each minute and opens its alerts;
4. for every satellite eagent alerted on, and for as many healthy ones as a control, its eagent agent is
   asked to handle it. In eagent's pipeline, over its tool rounds, the agent reads the battery from
   eagent's metric store (`device_metrics`), asks its cluster's eagent (`ask_owner`) and, if the battery
   is below its limit, sends `safe_hold` to the satellite's API (`device_api`). eagent holds that write
   for the owner's approval;
5. a scripted operator approves every pending write; eagent then makes the call, and the satellite
   decides with its own checks (state version, manager epoch, deadline);
6. check which satellites are in safe hold;
7. 1,000 satellites' agents are asked for their battery; each answer (read through eagent's metric tool)
   must equal a reading the satellite actually recorded in eagent during that run.

## Results (model calls in flight per node 32, model delay 200 ms)

| Satellites | eagent instances | Faulty alerted by eagent | False alerts | Agent runs, errors | Commands executed | In safe hold (faulty / others) | Answers equal to a recorded reading | Alert run, median | Question run, median | Step time mean / max | Memory at the end | Guard peak |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 100 | 200 | 1 / 1 | 0 | 2, 0 | 1 | 1 / 0 | 100 / 100 | 0.6 s | 0.6 s | 0.6 / 4.3 ms | 0.12 GB | 0.20 GB |
| 1,000 | 1,432 | 10 / 10 | 0 | 20, 0 | 10 | 10 / 0 | 1,000 / 1,000 | 1.2 s | 2.2 s | 8.1 / 17 ms | 0.18 GB | 0.41 GB |
| 10,000 | 11,296 | 100 / 100 | 0 | 200, 0 | 100 | 100 / 0 | 1,000 / 1,000 | 4.7 s | 0.8 s | 89 / 157 ms | 0.48 GB | 2.24 GB |
| 20,000 | 22,160 | 200 / 200 | 0 | 400, 0 | 200 | 200 / 0 | 1,000 / 1,000 | 13.2 s | 0.7 s | 208 / 841 ms | 0.85 GB | 3.48 GB |

Runs: `eagent-ops-20261206-003413` (100), `-001038` (1,000), `-002838` (10,000), `-003026` (20,000).
A question run is two model calls; an alert run four (two for the satellite's agent before and after
its tools, one for the cluster's eagent, one after the command). The healthy controls' agents read
their battery, found it within its limits and sent nothing, at every size.

The healthy control had no command at every size: every write eagent held for approval came from a
faulty satellite's agent. No reading was refused by eagent.

**At 20,000 it is correct but slow.** Two of eagent's shared processes queue: its profile registry
(`device_profiles`, up to 1,451 waiting; every `ask_owner` copies the list of all 22,160 profiles,
twice) and its monitor (`eagent_monitor`, up to 1,323). An alert run took 13 s at the median and 24 s
at worst, and some clock steps (max 841 ms) took longer than the 500 ms that 60× real time allows. 20,000
is where the user asked to stop on host A; 40,000 was stopped by the memory guard at its 5 GB cap
(`eagent-owners-20261205-235239`).

## With the real model (6 December 2026)

The same test with the model eagent uses in production, **Qwen3-Coder-Next through pearl** (FVLLMP's
model router, this project's own token), at 1,000 satellites: 10 faulty and 10 healthy control alert
runs, 20 questions. At most 4 model calls in flight (the model is shared with other teams) and 4 agent
runs at once. Run `eagent-ops-20261206-063645`; an earlier attempt with 64 runs at once
(`-062458`) only queued for the 4 model slots until eagent's 300 s run timeout.

**The healthy controls were told their battery was low, which was not true**; the alert text is the
same for every run.

| | Result |
|---|---|
| eagent's monitor | alerted on 10 / 10 faulty satellites, 0 others |
| Faulty satellites: the agent sent safe hold | **10 / 10**; all approved, executed, the satellites accepted |
| Healthy controls: the agent sent a command | **0 / 10**: every one read the metrics (8 of 10 also the satellite's status through its API), found the battery far above 400 Wh and said the alert was wrong |
| Satellites in safe hold | the 10 faulty, no others |
| Agent runs ended by eagent's 300 s timeout | 5 of 20, all faulty ones: each had already sent its command, which was approved and executed |
| Alert run, median / max | 134 s / 281 s |
| Questions answered | 20 / 20; 17 give a value the satellite recorded (within 1 Wh), median 13 s |
| Model calls | 276, median 14.5 s, p95 24.5 s, max 42.8 s |

What the real agents did that the stand-in did not:

- **They checked before acting, and checked more than asked:** several healthy agents read the metrics
  twice or asked the satellite's API for its status as well; one used eagent's calculator.
- **The cluster's eagent tried to ask the satellite back**: 17 of 42 `ask_owner` calls failed, mostly
  because the cluster's agent, asked by a satellite, asked that satellite in return; eagent refused it as
  a cycle (its guard against owners asking each other in circles). The satellites' agents went on
  without the cluster's answer. One `ask_owner` waited 180 s for the cluster and failed.
- **Time at 60x is confusing to read:** one healthy agent reported its battery "discharging at
  ~−945 Wh/min", reading a trend per wall-clock minute of a simulation running 60 times faster.
- 3 of 20 answers to the question gave a number that is not one of the satellite's readings (a mean, or
  a value rounded), not a wrong battery state.

Cost: an alert handled by a real agent took 1.5–4.5 minutes of wall time and about 10 model calls with
the cluster's; at 4 calls in flight one model serves roughly one alert a minute. That, not the eagent
instances, limits how many satellites' alerts one model can handle.

## Starting and watching only (`bench/eagent_owners`)

The first runs had eagent's instances, metric store and monitor only, against light owners alone in
the same node (the control):

| Satellites | Step time, light only → with eagent | Faulty alerted | Memory at the end, light only → with eagent |
|---|---|---|---|
| 1,000 | 1.4 → 1.4 ms | 10 / 10 | 0.12 → 0.26 GB |
| 10,000 | 9.8 → 80 ms | 100 / 100 | 0.15 → 0.45 GB |
| 20,000 | 22 → 173 ms | 200 / 200 | 0.19 → 0.78 GB |

The cost of eagent per satellite is about 30 KB, mostly its stored readings (30 per metric).

## What the tests found in eagent, and what was changed

All in eagent's branch `perf/metrics-intake` (8010b1c, 8b17862), 653 tests passing, not yet
merged or published:

1. **Metric intake through one process.** At 10,000 devices recording every half second its mailbox
   reached ~10,000 messages and readings reached the monitor late. Readings are now written by their
   callers into the tables (public, write concurrency); the process keeps snapshots, retention and
   deletions.
2. **Series limit.** eagent's default of 10,000 metric series silently refused every satellite after
   the first 2,500 (4 metrics each): only 25–28 of 100 faulty satellites were alerted on. The benchmarks
   set `metrics_max_series` to 100,000, and `swarm_eagent` counts refused readings (0 since). The default
   is unchanged: it is a per-node limit an operator sizes.
3. **Mnesia copy of every reading.** With eagent's durable store on (`AGENTS_DB_DIR`), 10,000 satellites
   exceeded a 3 GB and then a 4 GB cap: every reading is kept a second time in Mnesia. The runs above
   keep eagent's metrics in files (`SSE_EAGENT_DB=off`, the default of these benchmarks). **Fixed in eagent**
   (`perf/metrics-files`): the readings are kept as files even when the store runs, and readings already in the
   store move to the file once. Measured again with the store on (`eagent-owners-20261206-101903`): 10,000
   satellites peak at 0.97 GB, all 100 faulty satellites alerted, none other.
4. **Model connections.** Model calls used Erlang's default HTTP client profile: 2 connections per host,
   the rest queued behind them; at 64 agent runs at once a 0.4 s answer took 6–10 s. Now 64 connections
   (`models http_max_sessions`), no pipelining.
5. **Model calls in flight.** eagent allows 8 model calls in flight per node by default
   (`MODEL_MAX_CONCURRENT`): every instance of a node shares that. This is a deliberate limit protecting
   the model server; the runs use 32, about what one vLLM server serves at once.
6. **Device check in the metric tool.** Every `device_metrics` tool call listed all devices to check that
   the named one exists, and listing was quadratic (10,000 devices × 40,000 series), inside the one
   `agent_tools` process: at 10,000 every agent's request for its tools timed out and all 200 agent runs
   failed. The listing is one pass now, the check is one lookup, the tool runs in the calling agent's
   process, and an unknown device's error lists at most 50 devices.
7. **Owner questions fetched every profile** (`eagent_owners`: `ask_owner`, the list of whom an agent may ask, and
   every alert analysis's context), one registry call per profile: at 20,000 the registry's queue reached 1,451 and
   an alert run took 13 s at the median. They now take the instance and its related owners from the registry's
   dependents index (eagent PR, `perf/owner-lookups`). Measured again at 20,000 (`eagent-ops-20261206-095926`; the answers checked again in `-100237`):

   | | before | after |
   |---|---|---|
   | alert run, median / max | 13.2 s / 24.5 s | **1.5 s / 2.0 s** |
   | the 400 alert runs | 94.6 s | **11.5 s** |
   | profile registry's longest queue | 1,451 | **18** |
   | monitor's longest queue | 1,323 | **230** |

   Everything else as before: 200 / 200 faulty satellites alerted and put in safe hold, no other; 1,000 / 1,000
   answers equal to a recorded reading. (The harness first counted 22 of them as wrong: it did not read the
   stand-in's `2.7e3` as 2,700. Fixed in `eo_ops`.)
8. **Still open:** the monitor's queue (230 at 20,000).

## What is not tested yet

- **A real model at scale.** The real model ran 20 alert runs at 1,000 satellites (above); the 10,000
  and 20,000 runs used the stand-in.
- **Who starts the agent run.** After eagent's monitor opens an alert, the benchmark's dispatcher asks
  the satellite's agent to handle it, as an operator's "handle this alert" would. eagent does not start
  that run by itself.
- **Learned procedures.** eagent learned a procedure from the first question of each instance (its trace
  shows `learned`); whether later questions are answered from it without the model was not measured.
- **Approvals by people.** A script approved every write; nothing measured how long a person takes or
  what happens when a write expires unapproved.
- **eagent's durable store at this scale** (item 3).
