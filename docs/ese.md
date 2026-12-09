# eSE, the eagent Swarm Engine: what is generic and what is a domain

eSE owns many simulated entities, one light owner process each, under a hierarchy of managers, on one simulation
clock. Its first domain is a satellite. This page says which parts are eSE's for any kind of entity and which are
the satellite's, and how a domain plugs in. eSE is the OTP application `ese`, in its own repository,
[eagent-swarm-engine](https://github.com/quanterall/eagent-swarm-engine) (its guide for domain authors:
`docs/guide.md` there); this repository uses its tag v0.2.0 as a rebar3 dependency.

## How a domain uses eSE

`ese` is a library application. A domain's application sets eSE's `entity` and `safety_rules` and starts eSE's tree
under its own, as the satellites' does (`swarm_app`):

```erlang
start(_Type, _Args) ->
    application:set_env(ese, entity, sat_entity),
    application:set_env(ese, safety_rules, sat_rules),
    ese_sup:start_link().
```

An entity's owner is then started with `ese:start_entity(Spec)` (the satellites: `sat_owner:start_link/1` through
it). Without a domain eSE fails with `{ese_not_configured, entity}` instead of assuming one. eSE's settings are its
own app env (`ese`): `partitions`, `store_dir`, `snapshot_interval_s`, `step_timeout_ms`, `limits`,
`safety_policy`, `model_*`, `metrics*`, `goal_timeout_ms`, `command_horizon_s` and the others in its modules.

## The two plug-in points

**`ese_entity`: what an entity is.** ese_owner is the generic owner; a domain module gives it the entity's state
and behaviour:

| Callback | What the domain decides |
|---|---|
| `init(Spec)` | its state from its spec |
| `telemetry(Sample, D)` | a sensor sample applied (its time already checked by the owner) |
| `fault(Fault, D)` | a fault injected, for tests and scenarios |
| `limits(D)`, `severity(Key)` | which alerts its limits raise now, and how severe each is |
| `valid(D)` | whether its critical state is valid; not valid means safe hold |
| `actions()` | the command types that actuate; each passes the Safety Validator |
| `validator_state(D)` | what the Safety Validator decides on |
| `start_action(Verdict, Type, Payload, Ctx, D)` | the one place an approved actuation starts |
| `hold(D)` | what safe hold stops |
| `advance(Ctx, ToNs, D)` | its state at the next step, or `{failed, Why}` (nothing is committed) |
| `step_actions(Ctx, D)` | after a step, the actions its procedures propose |
| `report(Ctx, D)`, `summary(D)`, `physics_state(D)` | its part of the manager's aggregate and of the views |
| `limit_defaults()` | its limits' defaults (eSE adds `max_active_alerts`) |
| `aggregate0()`, `aggregate_merge(A, B)` | its fields in the managers' aggregates |
| `cluster_goal(Goal, Latest)` | a goal as a cluster passes it on (a satellite's formation becomes station-keeping) |
| `procedures()` | the procedures installed active at start |
| `plural()` | what its entities are called, in texts |

**`ese_rules`: what the Safety Validator checks.** ese_safety is the generic validator; a domain module gives the
rules for its actuations (`default_policy/0`, `schema/2`, `checks/4`, and `violations/0`: the reasons a procedure's
action must never be rejected for), chosen by eSE's `safety_rules`.

## What every entity gets from eSE

- **ese_owner:**
  - a state version that every committed change increments;
  - commands accepted only at the current version, before their deadline, from the current manager epoch;
  - idempotency: a repeated command has no second effect, even after a restart;
  - alerts, the lifecycle (active, degraded, safe hold) and essential commands in safe hold;
  - clock fencing: steps from an older clock epoch are refused;
  - every actuation through the Safety Validator, with deferral and expiry;
  - snapshots and recovery after a crash, and procedures with a lifecycle.
- **ese_safety:** expiry, safe hold, stale version and epoch, deferral on stale telemetry, the order of the decision.
- **The rest of the engine:**
  - the clock and the steppers (integer nanoseconds, a barrier per partition, repeatable runs, checkpoints);
  - managers and provisioning;
  - the store, the events and the metrics;
  - the model budget;
  - eagent owner agents (`swarm_eagent`).

## The satellite domain

`sat_entity` (orbit, burns, power, thermal, station-keeping) and `sat_rules` (Δv, burn length, propellant, power,
thermal envelope, burn overlap, thruster). `sat_owner` keeps the satellite owner's API and starts ese_owner with
sat_entity. The orbital modules are the satellite's too: `swarm_orbit`, `swarm_physics`, `swarm_perturb`,
`swarm_power`, collision screening and avoidance, formations, navigation.

## Measured after the split

- All 138 tests and the PQCF gate (9 checks) pass, archived on the split's commits.
- **The light owner at 100,000** ([light-owner-20261209-043819](results/history/light-owner-20261209-043819/)):
  - 3,146 bytes of process memory per owner and 4,235 with its ETS share, against 3,206 and 4,313 before
    ([light-owner-20261205-183111](results/history/light-owner-20261205-183111/)), within the runs' own spread;
  - command latency 82 / 986 µs at p50 / p99, against 77 / 870 µs.

Not yet: a second domain (none is planned now). Known leftovers: the
Safety Validator's request and verdict still name the entity `sat_id`, as the HTTP interface shows it.
