# The interface of eSE, the eagent Swarm Engine

`apps/swarm_api`: the interface a visualisation client reads (written to its contract, v0.1, as reviewed on
6 December 2026). HTTP/1.1 and JSON; every answer carries `schema_version` (1). A value the
engine does not produce is omitted, never zero-filled.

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
| `GET /health` | `engine` (the project's identifier, `satellite-swarm-eagents`), `name` (`eagent Swarm Engine (eSE)`), build, status |
| `GET /scenarios` | the scenarios and their parameters with defaults and limits |
| `GET /runs` | this host's runs, newest first (the last 20 in memory; an older one is still read from the files by its id), each with `stored`, `perturbations` and `navigation` |
| `POST /runs` | start one: `{"scenario_id", "params", "seed"}`. One run at a time: `409 run_active`; `owners: eagent` above 10,000 satellites: `400` |
| `POST /runs/{id}/pause`, `/resume`, `/stop` | control; stop frees the constellation's memory, its data stays readable |
| `POST /runs/{id}/scale` | `403 control_disabled` (a running constellation cannot grow yet) |
| `GET /runs/{id}/status` | state, simulation time, measured rate, population by lifecycle and shell, versions |
| `GET /runs/{id}/catalog?offset=&limit=&shell=` | columnar: ids, shell, plane, cluster (a formation's satellites: the formation), formation (or null), osculating elements, lifecycle and health codes, each satellite's epoch |
| `GET /runs/{id}/satellites/{sat}` | one satellite's state groups (live while the run runs) |
| `GET /runs/{id}/hierarchy?level=&parent=` | aggregates per constellation, shell (`s-S1`), plane (`p-S1-00`) or cluster (`c-S1-00-0000`) |
| `GET /runs/{id}/formations` | the formations (scenario `formation`) |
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

Besides the run's own figures, the series carries what the engine measures (`ese_metrics`): `scheduler_util`,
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
  burn, tried again later: not final), `resolved` (final unless it falls 5% short again), `compromised` (short of the target as planned: no escape kept the
  satellite's other passes clear, so the one whose worst miss is farthest was taken; the plan's `compromise_m`; it
  counts as not resolved), `escalated` (final). A plan also says `kept_passes`: how many of the satellite's other
  passes its escape kept clear. The
  closest approach behind it: `passed: true`. The return to the slot after it: `return_status` (`returning`,
  `returned`) and `slot_offset_m`; every step is in `history`. A satellite returns once, after the last of its
  planned passes: an event whose satellites were returned by another has `return_merged_into` (that event's id). A
  satellite whose return burn was refused for good is in `return_failed` (with the reasons).

- **`formation`**: the constellation and `formations` formations of a reference satellite and `members` members
  (`shape` `line` or `ring`), each in a plane of its own at 600 km, independent of the management clusters, on helices.
  Once an orbit the formation's manager (`swarm_formations`) corrects every member with along-track and normal burns
  through the Safety Validator; `disturbance` misfires one member's thruster two orbits in. `GET /runs/{id}/formations`:
  each formation's reference, members (target, error, propellant), error, least separation, members off (> 30 m),
  burns and history, and the manager's own work; a satellite's `formation` group; events `formation_created`,
  `formation_disturbance`, `formation_member_off`, `formation_member_back`; report criteria `formations_kept` (every
  member within 30 m at the end) and `separation_kept` (never below 100 m).

### Formations that move (`relocate_*`, `reshape_*`)

- **Relocation** (`relocate_at_s` > 0, `relocate_km`, `relocate_orbits`, default 24): at that time every formation
  moves along its orbit. Its place is held relative to its **slot**, a point moving round the orbit as the reference did
  at the start (with J2, not drag: holding the slot also holds the formation against drag, from then on). The slot's
  target moves smoothly from 0 to the distance; the reference follows by drifting, and every member makes the
  reference's burns at the same moments, so the formation keeps its shape. Events `formation_relocation_started`
  (`distance_m`, `planned_s`) and `formation_relocation_done` (`slot_offset_m`, `took_s`, `max_error_m`,
  `propellant_g`; when the formation is within 30 m of its new place after the planned time).
- **Reshaping** (`reshape_at_s` > 0, `reshape_to` `line` | `ring`, `reshape_orbits`, default 36): the targets change
  gradually (along-track places and ellipse sizes; each member keeps its phases), after a check that no two targets come
  within 100 m on the way (`formation_reshape_refused` if they would). Events `formation_reshape_started`
  (`min_separation_planned_m`, `planned_s`) and `formation_reshape_done` (when every member is within 30 m after the
  planned time; `shape` changes then).
- In `/formations`: `slot_offset_m` (the reference's distance from its original slot along the track, + ahead),
  `maneuver` (`kind` `relocation` | `reshape`, `started_ns`, `planned_end_ns`, and `distance_m` or `to_shape`) while
  one is under way, else null; each member's target as it is at that moment.

### A reference lost (`chief_failure_at_s`)

At `chief_failure_at_s` (> 0) the first formation's reference loses its propulsion (event `formation_disturbance`,
`kind` `propulsion_failure`). The manager is not told: it finds the fault in the satellite's telemetry (a
`propulsion_fault` alert, or a lifecycle `failed`, `retiring` or `disposed`; any formation, any cause) and makes the
member nearest the formation's centre the reference. Every target is re-expressed relative to it, with no burn. Event
`formation_reference_changed` (`new_reference`, `lost`, `reason`). In `/formations` the formation's `reference` is the
new one and `lost` lists the old; the old reference's `/satellites/{id}` shows `formation.role` `lost`. It is no
longer controlled, but stays in the separation checks.

### Formations with eagent owners (`owners: eagent`)

Every formation satellite has an eagent owner, each formation an eagent instance of its own. A member's
`formation_error_m` is one of its owner's metrics (eagent alerts above 30 m). A relocation or reshape waits for every
owner's consent (the owner agent sends `{"type": "formation_consent", "formation": id, "maneuver": kind}` through the
satellite's API, approved by its human owner): events `formation_consent_requested`, `formation_consent_given`,
`formation_consent_complete`, or `formation_maneuver_refused` after two orbits without; `/formations` shows `consent`.

### Drawing a formation at one moment

Each member in `/formations` carries `position_rtn_m` and `target_rtn_m`, `[x, y, z]` relative to its reference in the
curvilinear frame (`x` radial, `y` along-track, `z` cross-track, metres), both at the formation's `sample_ns`, the time
its `error_m` was measured (the distance between the two): a client can draw the formation as the manager measured
it, with no propagation of its own. `?formation=<id>` answers that formation only. `formation_reshape_refused`
carries `min_separation_planned_m`, `closest` (the two members, or `reference`, that would come closest) and
`at_fraction` (how far through the change, 0–1).

### A member's target (`yc`, `rho`, `alpha`, `beta`, `rho_z`)

In the reference satellite's frame, curvilinear: `x` radial (the difference of the two orbit radii), `y` along-track
(the arc along the reference's orbit, positive ahead), `z` cross-track (the arc out of its plane, positive along the
orbit normal r × v), in metres. With `n` the reference's mean motion (2π / `period_s`) and `t` the seconds since the
formation was placed (the time of its `formation_created` event):

    x(t) = rho/2 · cos(n t + alpha)
    y(t) = yc − rho · sin(n t + alpha)
    z(t) = rho_z · cos(n t + beta)          rho_z defaults to rho

An ellipse in the orbit's plane (rho/2 radially, rho along-track) around the along-track place `yc`, and a cross-track
oscillation of its own; `beta = alpha + π/2` is a helix, whose radial and cross-track offsets are never zero together.
Angles in radians. `error_m` is the member's distance from this point.

### Navigation (`navigation`, every scenario)

`exact` (default: the managers read the true states, as before), `dgnss` or `gnss`: measured states with errors
(synthetic; relative 0.1 m and 0.1 mm/s, or 1 m and 1 mm/s), from which a formation's manager estimates each member's
relative orbit. The report measures the true states. `/formations` `manager` gains `nav_pos_rms_m`,
`nav_vel_rms_mmps`, `nav_pos_max_m`, `nav_vel_max_mmps` (the estimates against the truth), `nav_estimates`,
`nav_fit_used`, `nav_fit_rejected`, `nav_fit_short`. Details: [results/phase6-navigation.md](results/phase6-navigation.md).

### Uncertain orbits and collision probability (collision scenario)

`object_sigma_m` (default 0: exact) gives each object a catalogued orbit with that 1-sigma along-track error (0.2 of it
radially, 0.4 across) at the encounter; the engine screens and plans with it. `decision`: `miss` (default) or
`probability` (maneuver when the collision probability is above `pc_threshold`, default 1e-4; combined radius
`hard_body_m`, default 10). Each conjunction event gains `pc`, `pc_at_detection`, `required_miss_m` (the miss that
brings it under the threshold) and `true_miss_m` (with the object's true orbit); the report gains `no_collision`.
`object_sigma_growth_mps` (default 0, at most 1) makes the along-track uncertainty grow with the time to the
encounter: predicted t seconds ahead, 1-sigma sqrt(sigma² + (g t)²). The catalogued orbit's error shrinks as the
encounter nears, so decisions by probability come later. Each event gains `object_sigma_along_m` (the uncertainty its
last assessment used) and `pc_max` (the largest probability seen).
Details: [results/phase3-collision-probability.md](results/phase3-collision-probability.md).

### Coordination between clusters (collision scenario)

A maneuver may not bring the cluster close to other satellites. Of the escapes that clear the object, the cheapest
that creates no new conjunction is taken; when every escape would create one, the satellites in the way join it
(event `conjunction_coordinated`). The plan in `/conjunctions` has `neighbours_screened`, `rejected`, `joined`,
`new_conjunctions`. Parameters `neighbours` (`none` | `behind` | `ahead` | `both`) and `neighbour_km` (default 3.5)
place satellites (shell `N`) on each threatened satellite's own orbit, to test it.
`object_layout` (`spread` | `train`, default `spread`): `train` puts the threatened satellite and four more on its
orbit 3.5 and 7 km ahead and behind, each managed alone and threatened by its own object (`objects` of them, passes two
minutes apart); `/conjunctions` then has `train`. It gives `min_m`, and for each pair its least distance so far,
`at_sim_ns` (when) and `phase` (for both satellites: each of its conjunctions' status then, `{return,running}` or
`{return,done}` while returning, and `burning`). And at each sample, as `/formations` gives its members:
`reference` (the middle, threatened satellite), `sample_ns`, and `relative`: `satellites` and `objects`, each id's
position `[x, y, z]` relative to the reference in its curvilinear frame (`x` radial, `y` along-track, `z`
cross-track, metres). The reference is `[0, 0, 0]`; the objects are where the engine believes them (their
catalogued orbits). A stored run keeps its train as at the stop, the last sample included, so a close-up works after the
stop too (runs stored before 10 December 2026 have none).

`neighbour_join` (`agree` | `refuse`, default `agree`): what the manager of a satellite in the way answers when asked
to join. On a refusal the cluster plans again without it and may have to accept a close approach to it, the farthest
an escape allows: in the plan `refused_by`, `new_conjunctions`, `new_conjunction_min_m`; events
`conjunction_coordinated` with `refused` or `accepted_new_conjunctions`.

### Perturbations (`perturbations`, every scenario)

`none` (default: two-body motion, as before), `j2` (the Earth's flattening, the full force, about the J2000 axis),
`zonal` (J2, J3 and J4 about the Earth's pole of the run's epoch), and `j2_drag`, `zonal_drag` (the same with
atmospheric drag; each satellite's ballistic coefficient within ±10%). The run's `versions.physics_model` names the
model and `perturbations`; its `model_version` is 4 with `j2`, 5 with `zonal`. Details and measurements:
[results/phase5-perturbations.md](results/phase5-perturbations.md).

### Starlink's shape (`layout`, every scenario)

`layout`: `default` (the engine's own six shells) or `starlink-2026-12-08`. The latter gives Starlink's nine groups as
the public catalogue showed them on 8 December 2026, scaled to `population`. Groups by inclination and mean altitude:

| shell | inclination | altitude | share |
|---|---|---|---|
| `L43A`, `L43B` | 43° | 480, 350 km | 3,147, 328 |
| `L53A`, `L53B` | 53° | 460, 470 km | 3,472, 288 |
| `L53R` | 53° | 350–430 km (raising or lowering) | 989 |
| `L70A`, `L70B`, `L70C` | 70° | 470, 480, 360 km | 655, 129, 54 |
| `L97` | 97.5° | 470 km | 1,433 |

The shares are of the catalogue's 10,495. A run of 2,000 gives L43A 600, L53A 662, L97 274 and so on. The shell names
appear in `/catalog` (`shell`), `/status` (population by shell) and `/hierarchy` (`s-L53A`, …). Details:
[results/starlink-scale.md](results/starlink-scale.md).

### Repeatable runs (`repeatable`, every scenario)

`true` (default since 8 December 2026): the formation and conjunction managers act after each simulation step, at its
time, while the clock waits, and the same parameters give the same run (with owner agents, only as far as the agents
repeat). While a collision maneuver is planned under perturbations the run slows (about 280x instead of 600x over
the six-object case); `sim_rate` in `/status` shows it. `false`: the managers act every half second of wall time and
the clock never waits for them, as before; runs then differ with the host's load. Details:
[results/repeatability.md](results/repeatability.md).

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
