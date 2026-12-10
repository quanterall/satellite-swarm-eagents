# satellite-swarm-eagents

How far does the owner-agent idea, as implemented in [eagent](https://github.com/quanterall/eagent), scale? This
experiment gives every simulated satellite an owner of its own,
an agent that holds the satellite's state and decides about it, organises the owners in a hierarchy of managers,
and grows the swarm step by step towards 1,000,000. At each step it measures what an owner costs and what breaks
first. The owners are of two kinds: a light owner process per satellite, and, on top of it, a full
[eagent](https://github.com/quanterall/eagent) instance as the satellite's owner agent.

The engine is **eSE, the eagent Swarm Engine**: the swarm, its owners and managers, the physics and the operations,
with an HTTP interface. eSE itself, in its own repository
([eagent-swarm-engine](https://github.com/quanterall/eagent-swarm-engine), a dependency here), is for any kind of entity; the satellites are its first domain
(`apps/swarm`), and the HTTP interface is theirs (`apps/swarm_api`).

## Demo

### Satellite swarm simulation, seen through TechUPGRADE

Watch the 10-minute demonstration of the simulation engine and its integration with TechUPGRADE.

[![Watch the satellite-swarm demonstration](docs/assets/satellite-swarm-demo.jpg)](https://demo.quanterall.com/techupgrade-swarm.mp4?v=177149362)

**The demonstration shows:**
- 20,000 simulated satellites around the Earth, coloured by shell, health or cluster.
- The runs and their control: constellation, collision and formation scenarios.
- Collision screening and avoidance, with uncertain debris orbits: what the engine believed beside what really
  happened.
- Formation flying: formations around their reference satellites, relocation and reshaping.
- A satellite's inspection: its formation, propulsion, battery and last command.
- The engine's metrics, and the measured results.

[Watch the full demonstration (MP4)](https://demo.quanterall.com/techupgrade-swarm.mp4?v=177149362)

*TechUPGRADE provides the visualisation; satellite-swarm-eagents provides the simulation engine, eSE, and its
HTTP interface ([docs/API.md](docs/API.md)).* The 20,000-satellite view uses the light owner processes; the scalability
of full eagent owners is a separate experiment, documented below.

## What has been measured

The whole project in one document, with its mistakes and corrections: [docs/REPORT.md](docs/REPORT.md).

Every figure comes from a run archived with its configuration, raw report and console log
([docs/results/history](docs/results/history/HISTORY.md)); a scale is claimed only once it is measured. The runs ran on
**host A**, an NVIDIA DGX Spark (GB10, 20 Arm cores, 128 GB unified memory) that also served language models
during them, each run under a memory cap with a reserve for the host's other work; **host B** is a second DGX
Spark.

- **Phase 0, the single-node prototype:** all eight acceptance tests pass at 1,000 satellites
  ([acceptance](docs/results/phase0-acceptance.md)). A light owner costs 3.4 KB at rest; 100,000 owners take
  0.56 GB and the whole swarm steps 168–252 times faster than real time
  ([light owner](docs/results/phase0-light-owner.md), [simulation](docs/results/phase0-simulation.md)).
- **Phase 1:** 10,000 satellites stable for 30 minutes of wall time (36 simulated days) with every subsystem on and
  owners and managers killed under load ([stability](docs/results/phase1-stability.md)).
- **Phase 2:** power and thermal models; station-keeping as a managed procedure with a candidate → shadow →
  canary → active lifecycle; **a full eagent instance as the owner agent of every satellite and cluster, up to
  20,000 satellites in one node**: eagent's monitor alerts, its agents read metrics, consult the cluster's agent
  and act on the satellite through its API, every command held for a person's approval. With a real model
  (Qwen3-Coder-Next) at 1,000 satellites the agents put 10 / 10 faulty satellites in safe hold and acted on 0 / 10
  false alarms ([real eagents](docs/results/phase2-real-eagents.md)). What limited eagent at this scale, and
  what was changed in eagent for it, is listed there.
- **Phase 3, in part:** conjunction screening and collision avoidance for a cluster of 10, measured from the
  satellites' actual orbits: a 200 m pass becomes 2,000 m, every burn through the Safety Validator, failures
  (failed thruster, low battery, rejected or late approval) end escalated, not hidden
  ([avoidance](docs/results/phase3-collision-avoidance.md), with eagent owners and approvals:
  [collision-eagent](docs/results/phase3-collision-eagent.md)). The escape may not create a new close approach with
  other satellites: the cheapest that does not is taken, or the satellites in the way join it; if their manager
  refuses, the farthest close approach an escape allows is taken and reported. After the pass the satellites return
  to where they would have been, within 0.1 m (3 m under J2 and drag). With uncertain debris orbits each pass has a
  **collision probability**, and avoidance can decide by it
  ([probability](docs/results/phase3-collision-probability.md)). Not solved: satellites a few kilometres apart
  threatened by several objects at once (a train of five). A plan now keeps a satellite's other passes clear when it
  can. When it cannot, it takes the escape whose worst miss is farthest (a `compromised` pass). That roughly doubled
  the worst distance (451 m to 871 m), but 4–5 of 15 passes still end short of the 2 km target. With 4–6 hours of
  warning, after fixes to the returns to the slots and checks against neighbours until a drift can be stopped,
  the train is resolved: every pass clears, no two satellites come within 3 km, and each returns to within 440 m of
  its slot. Sideways escapes cannot reach 2 km with these thrusters
  ([train](docs/results/phase3-collision-avoidance.md#the-train-measured-again-when-and-why-9-december-2026)).

- **Formation flying:** a formation independent of the management cluster; members keep relative orbits (helices)
  around a reference satellite, every burn through the Safety Validator. Without perturbations ten satellites stay
  within about 1 m for 24 simulated hours; a thruster misfire on one is detected and corrected. In the engine (scenario
  `formation`) up to 100 formations of 10 at once, the manager's work growing linearly; a formation **relocates** along
  its orbit as one (5 km in 24 orbits) or **changes shape** (line → ring in 36 orbits); the manager holds any burn
  that would bring two members within 100 m; a reference whose propulsion fails is replaced by the member nearest
  the centre, with no burn. With eagent owners each member's owner watches its place in the
  formation, and a move of the whole formation needs every owner's consent, through eagent's approvals
  ([formation](docs/results/phase4-formation.md)).
- **Navigation uncertainty:** the managers can plan from measured states with GNSS-like errors; each member's relative
  orbit is estimated with the simulation's own physics (least squares by QR, with a covariance); under J2 and drag
  formations stay near 30 m (worst 30–34 m) with dgnss-like and gnss-like errors in repeatable runs (an earlier
  130 m with gnss came from the managers' wall-time tick) ([navigation](docs/results/phase6-navigation.md)).
- **Perturbations:** the Earth's flattening (the full J2 force) and atmospheric drag, a run parameter (default off),
  checked against an independent arbitrary-precision integration with PQCF, a regression gate of eight checks over
  12 orbits: two-body within 0.1 mm a day, J2 within 11 cm, a formation's relative motion within 0.05 mm, drag (also
  across the density table's bands, 12 cm) and burns too
  ([verification](docs/results/verification-pqcf.md)); and against two external references with the same figures,
  Orekit ([Orekit](docs/results/verification-orekit.md)) and Basilisk ([Basilisk](docs/results/verification-basilisk.md)). As a model of reality the physics is simplified:
  against Orekit's full force model a low orbit is 15–18 km off after a day, mostly the gravity field's terms that
  depend on longitude ([fidelity](docs/results/fidelity-orekit.md)); J2–J4 about the pole of date are a run option
  (`zonal`), closing 0.6–1.5 km of it. The field to degree and order 8 with the Earth's rotation, from PQCF, is a run option
  (`geopotential`, `geopotential_drag`): within 2 m a day of Orekit's same field and 235–477 m of its fullest model,
  at about nine times the cost of J2 and drag for now ([fidelity](docs/results/fidelity-orekit.md)). (The first J2 model, in 0.2.0 and 0.3.0, was 820 km off after a
  day; its results were measured again.) Under both, formations stay within 30 m (worst 28 m). Collision screening,
  the avoidance planner and the debris objects move on the same physics as the satellites: six debris objects at once
  are resolved at 2.2 km, and the planned miss is within 0.3% of the one flown 3–6 h ahead
  ([perturbations](docs/results/phase5-perturbations.md)).
- **Repeatable runs** (default): the formation and conjunction managers act at the clock's steps, so the same
  parameters give the same run, on an idle or a loaded host ([repeatability](docs/results/repeatability.md)).
- **Compared with Starlink, from public data** (method, sources and cautions:
  [bench/external_comparison/starlink](bench/external_comparison/starlink/README.md)); each part reproducible from
  its harness and CelesTrak's public data:
  - eSE in Starlink's shape (nine shells from the public catalogue, 10,495 satellites): 600x held, about 2,400x at
    most ([scale](docs/results/starlink-scale.md));
  - Starlink's real orbits screened against the other catalogued objects for a day at SpaceX's own threshold (3e-7):
    about 25 maneuvers per satellite per year with an assumed covariance (3 to 106 across the assumptions), against
    the 36–46 SpaceX reports to the FCC; 97% for active satellites, as in SpaceX's report
    ([avoidance](docs/results/starlink-avoidance.md));
  - eSE's physics against SpaceX-quality trajectories of 300 Starlink satellites: about 50 m after an hour, 3.5 km
    after twelve (median) ([orbits](docs/results/starlink-orbits.md));
  - collision-avoidance decisions as SpaceX's report describes them, beside eSE's ([autonomy](docs/results/starlink-autonomy.md)).

**Not demonstrated:** one million fully operational satellite agents; more than one node; 100,000 satellites with
every Phase 2 subsystem (the gate has not run); real eagent owners beyond 20,000; the real model with formation
owners (a scripted stand-in so far); coordinated escapes for satellites threatened at once a few kilometres apart;
a covariance from orbit determination (an along-track uncertainty growing with the time to the encounter is modelled); the gravity field beyond
degree 8, a time-varying atmosphere and more detailed environmental models. [docs/STATUS.md](docs/STATUS.md) lists every requirement as implemented, partial or not yet.

## Running it

Erlang/OTP 27 and rebar3.

```sh
rebar3 compile
tools/test.sh                         # the test suite; every run recorded in docs/results/history/tests.jsonl
bench/acceptance/run.sh 1000 24       # a benchmark: 1,000 satellites, 24 simulated hours
```

Every benchmark runs under `bench/guard.sh`: a memory cap, a reserve left free for the host's other work, and a
watchdog. The eagent benchmarks (`bench/eagent_owners`, `bench/eagent_ops`, `bench/collision_eagent`) need eagent's
source compiled in `EAGENT_DIR` (default `~/eagent`); their model is a scripted stand-in unless `SSE_MODEL=pearl`
names a real one.

**The engine with its HTTP interface** (`apps/swarm_api`, [docs/API.md](docs/API.md)) runs scenarios on request,
for a visualisation client: runs and their control, the catalog, satellites, hierarchy, conjunctions, metrics,
events and reports.

```sh
SWARM_API_AUTH=off SWARM_API_PORT=18610 erl -pa _build/default/lib/*/ebin \
    -eval 'application:ensure_all_started(swarm_api)'                                 # local, no token
ENGINE_NETWORK=<docker network> deploy/engine.sh                                       # the container, with eagent
```

## What the code is

- **eSE**, the engine, for any kind of entity: the dependency `ese`, from
  [eagent-swarm-engine](https://github.com/quanterall/eagent-swarm-engine) v0.2.0 ([docs/ese.md](docs/ese.md)):
  - `ese_owner`: one process per entity: its state and version, telemetry and alerts, commands at the current
    version, deadline and manager epoch, safe hold; the entity itself is a domain module (`ese_entity`).
  - `ese_mgr`: managers from the top down to the cluster; goals go down with a fan-out limit, aggregates come up;
    no process talks to every entity.
  - `ese_clock`, `ese_stepper`: integer-nanosecond simulation time, a barrier per partition, ordered events,
    checkpoints.
  - `ese_safety`: the Safety Validator; every actuation passes it, judged by the domain's rules (`ese_rules`).
  - `ese_model`: every model call passes it, within a budget, with a path that needs no model.
  - `ese_procedures`: procedures with a lifecycle and approvals.
- **`apps/swarm`**, the satellites as eSE's domain:
  - `sat_entity`, `sat_rules`, `sat_owner`: the satellite, its burns' safety rules, and the satellite owner's API.
  - `swarm_orbit`, `swarm_physics`, `swarm_perturb`, `swarm_geopotential`, `swarm_power`: orbits, low-thrust burns
    (RK4), J2–J4, the gravity field to degree 8 and drag, power and thermal, as pure, versioned calculations the owner
    checks before committing.
  - **Their math is moving to PQCF** ([quanterall/pqcf](https://github.com/quanterall/pqcf), implemented there and
    certified with Lean 4), so that it is written once and verified:
    - **already moved:** the vectors, two-body motion, zonal terms, integrators, the gravity field, the Earth's
      orientation and time scales;
    - **listed and on their way:** relative motion, screening, estimation, collision probability and the atmosphere.

    The engine keeps its constants and the wiring ([inventory](docs/requests/PQCF-math-inventory.md)).
  - `swarm_conjunction`, `swarm_screen`, `swarm_avoid`: screening and the cluster's avoidance maneuver.
  - `swarm_eagent`: a full eagent instance as each satellite's owner agent.
- **`apps/swarm_api`**: the HTTP interface, the run control, and conjunctions and avoidance inside a run.
- **`bench/`**: the harnesses behind every result; **`docs/results`**: the write-ups; **`tools/`**: tests and the
  run archive.

## Licence

Apache-2.0, Copyright 2026 Quanterall. See [LICENSE](LICENSE) and [NOTICE](NOTICE).
