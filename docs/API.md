# The engine's HTTP interface

`apps/swarm_api`: the interface a visualisation client reads (written to its contract, v0.1, as reviewed on
6 December 2026). HTTP/1.1 and JSON; every answer carries `schema_version` (1). A value the
engine does not produce is omitted, never zero-filled. **Simulation only:** nothing here reaches a real spacecraft
or ground system.

## Running it

- Locally: `SWARM_API_AUTH=off SWARM_API_PORT=18610 erl -pa _build/default/lib/*/ebin -eval 'application:ensure_all_started(swarm_api)'`
  (no token: local development only).
- Deployed: `ENGINE_NETWORK=<docker network> deploy/engine.sh` builds the image (with eagent from `EAGENT_DIR`)
  and starts the container `swarm-engine` on that network: `http://swarm-engine:8600/v1`, capped at 4 GB,
  populations up to 20,000, and `127.0.0.1:18600` on the host for checks.
- Settings (environment): `SWARM_API_PORT` (8600), `SWARM_API_BIND` (127.0.0.1; 0.0.0.0 in the container),
  `SWARM_API_TOKEN_FILE` (the bearer token; only its SHA-256 is kept), `SWARM_API_AUTH` (on), `SWARM_API_CONTROL`
  (true; false refuses every control call), `SWARM_API_MAX_POPULATION` (20000), `SWARM_API_SAMPLE_MS` (2000).

## Endpoints (all under `/v1`, `Authorization: Bearer <token>`)

| Method and path | What |
|---|---|
| `GET /health` | engine, build, status |
| `GET /scenarios` | the scenarios and their parameters with defaults and limits |
| `GET /runs` | this host's runs, newest first |
| `POST /runs` | start one: `{"scenario_id", "params", "seed"}`. One run at a time: `409 run_active`; `owners: eagent` above 10,000 satellites: `400` |
| `POST /runs/{id}/pause`, `/resume`, `/stop` | control; stop frees the constellation's memory, its data stays readable |
| `POST /runs/{id}/scale` | `403 control_disabled` (a running constellation cannot grow yet) |
| `GET /runs/{id}/status` | state, simulation time, measured rate, population by lifecycle and shell, versions |
| `GET /runs/{id}/catalog?offset=&limit=&shell=` | columnar: ids, shell, plane, cluster, osculating elements, lifecycle and health codes, each satellite's epoch |
| `GET /runs/{id}/satellites/{sat}` | one satellite's state groups (live while the run runs) |
| `GET /runs/{id}/hierarchy?level=&parent=` | aggregates per constellation, shell (`s-S1`), plane (`p-S1-00`) or cluster (`c-S1-00-0000`) |
| `GET /runs/{id}/conjunctions?since_sim_ns=&status=` | events with history, screening passes, the objects (scenario `collision`): their state and elements at their epoch and, while the run goes, their state `now` |
| `GET /runs/{id}/metrics?from_ns=&to_ns=&step_s=` | time series, one array per metric |
| `GET /runs/{id}/events?after_seq=&since_sim_ns=&types=&limit=` | structured events; `next_after_seq` continues |
| `GET /runs/{id}/report` | the run's report: `result` (`pass`, `fail`, `incomplete`) from its `criteria`, and how to reproduce it |

## Runs kept across restarts

With `SWARM_API_DATA_DIR` (the container: `/data/engine`, a volume) every run is written there when it stops, and
when the engine stops while a run goes (state `interrupted`): its record, report, series, last snapshot, events and
conjunctions. At start the engine lists them again, and every read endpoint serves them from their files.

## Report criteria

Every run: `population_kept` (no satellite lost) and `rate_held` (at least 90% of the requested rate). Scenario
`collision` also: `conjunctions_found`, `conjunctions_resolved` (every pass found below `target_m` resolved, none
escalated) and `misses_kept` (each, once passed, at least 95% of `target_m`).

## Metrics from the engine itself

Besides the run's own figures, the series carries what the engine measures (`swarm_metrics`): `scheduler_util`,
`reductions_per_s`, `msgs_per_s.<type>`, the owners' `mailbox_len_p50|p95|p99|max`, `physics_ms_p95` (an owner's
step, physics included) and `latency_accept_ms_p50|p95|p99` (a command's handling, once there are commands).
Latency to completion and stale results are not measured and so not served.

## Scenarios

- **`constellation`**: the shells, planes and clusters of 10, one owner per satellite, the clock at `rate` times wall
  time. Parameters: `population`, `rate`, `planes_per_shell`, `alt_jitter_km`.
- **`collision`**: the constellation and `objects` debris objects, each placed to pass `miss0_m` from a chosen
  satellite `warning_h` ahead on an elliptical orbit of another period. Every 10 simulated minutes the engine screens
  every satellite against every object (`swarm_conjunction`); for a pass below `target_m` the satellite's cluster
  manager plans one maneuver for the cluster (`swarm_avoid`, 10% margin) and commands the burns, each through the
  Safety Validator; replanned when 5% short; refusals that cannot change and unresolved passes are escalated.
  The threatened satellite moves first; the rest of the cluster follows once its burn is accepted (a follower refused
  for now is commanded again later). With eagent owners the plan allows for the agent's run and `approve_after_s`.
  After the pass every satellite that burned is brought back to its slot (three burns) and the event carries
  `slot_offset_m`: the distance from where it would have been without any maneuver (a satellite that also kept its
  altitude is listed under `other_maneuvers`, not compared). Option `station_keeping`: each plane holds its
  provisioned altitude.
  Positions are exact (two-body, no covariance): `risk_class` comes from the miss distance alone.
  An event's `response_status` is its outcome: `screened`, `planned`, `asked`, `commanded`, `rejected` (a refused
  burn, tried again later: not final), `resolved` (final unless it falls 5% short again), `escalated` (final). The
  closest approach behind it: `passed: true`. The return to the slot after it: `return_status` (`returning`,
  `returned`) and `slot_offset_m`; every step is in `history`.

## Owner agents (`owners`)

Both scenarios take `owners`: `light` (the satellites' own processes only) or `eagent` (every satellite and cluster
also has a full eagent instance in the engine's node, at most 10,000 satellites). With `eagent` in a `collision` run
the cluster manager does not command the burns: it asks each satellite's eagent, whose agent checks the satellite
and sends the burn through the satellite's API; eagent holds it for the owner, and a scripted operator decides it
`approve_after_s` simulated seconds later. `status.owner_agents` says which model drives the agents: in the deployed
engine a **scripted stand-in, not a model** (`swarm_standin_model`), which shows eagent's path, not a model's
judgement. A satellite's state has an `owner_agent` group: its instance, model, open alerts, pending approvals and
last runs.
Hierarchy items then also carry `approvals: {pending, approved, rejected}` and `agent_runs`; the metrics series
`agent_runs`, `approvals.requested`, `approvals.approved`, `approvals.rejected` (cumulative) and `approvals.pending`.

## Events

`run_started`, `run_stopped`; from the satellites `alert_raised`, `alert_cleared`, `lifecycle_changed`,
`command_decided` (burns, safe hold, resume; goals are not events); from the screening `object_injected`,
`conjunction_detected`, `conjunction_planned`, `conjunction_commanded`, `conjunction_rejected`,
`conjunction_escalated`, `conjunction_resolved`, `conjunction_passed`, `conjunction_followers_asked`,
`conjunction_returning`, `conjunction_returned`; from station keeping `procedure_burn`; with eagent owners `agent_run` (the agent's
answer and the tools it used), `approval_requested`, `approval_decided`.
