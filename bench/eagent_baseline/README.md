# eagent baseline (Phase 0, step 1)

What does a full eagent instance cost, as released? This harness starts a fresh eagent node and grows it
to each population. After every step it measures what the specification asks for in §22.3 and §21.1.

```
bench/eagent_baseline/run.sh                 # 100 1000 10000
bench/eagent_baseline/run.sh 10000 100000    # any populations, in increasing order
```

It needs eagent's source, compiled (`rebar3 compile`), in `EAGENT_DIR` (default `~/eagent`), and Erlang/OTP 27.

## What it does

- **A node of its own.** It runs from eagent's compiled code with an empty data directory under
  `runs/eagent-baseline-<time>/` (gitignored). It listens on a loopback port, `SSE_PORT`, default 18480.
  Nothing of an installed eagent is touched.
- **No model.** The model and memory URLs point at a closed port, so this measures eagent's own cost.
- **Satellite-like instances**, `sat-0000001` and on, all with the same profile:
  - six ranged metrics: altitude, propellant, battery, panel temperature, bus power and thrust;
  - one in-range sample of each;
  - the monitor running every minute, with analysis off.

## What it measures, per population

| Field | What |
|---|---|
| `create_ms_per_instance` | time to create one instance (`device_profiles:put_profile/1`) |
| `per_instance_bytes` | growth of memory (total, processes, ETS, binary) and process count, divided by the instances; after a full garbage collection |
| `profiles_disk_bytes` | the instances' profile files |
| `profile_scan_ms` | one full list of the instances plus a fetch of each, which the monitor does on every 30-second tick |
| `monitor_window` | over `SSE_WINDOW_S` seconds: checks the monitor completed, when the last one completed, peak process count, peak mailboxes of `device_profiles` and `eagent_monitor`, scheduler utilization |
| `agent_processes` | the first `SSE_AGENT_SAMPLE` instances' agents started: start time, processes added, process memory |

The report is `runs/eagent-baseline-<time>/report.json`, with the eagent commit, OTP release and scheduler count.

## Limits of this measurement

- **It is the quiet case:** every reading is in range, so no alert opens and no model is asked.
  Alerts, procedures and model calls are measured separately.
- **One node.** Clustering is not measured here.
- **Memory is the BEAM's view** (`erlang:memory/0`), not the operating system's resident size.
