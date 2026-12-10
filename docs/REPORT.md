# satellite-swarm-eagents: technical report

Version 0.10.0, 10 December 2026. Quanterall. Apache-2.0.

Every figure here comes from a run archived with its configuration, raw report and console log
([results/history](results/history/HISTORY.md)), or from a test in the repository. The detailed write-ups are in
[results/](results/); this report summarises them, and links each claim to its source. Where a result was later found
wrong, the report says so and gives the corrected one.

## Abstract

The experiment asks how far the owner-agent idea of [eagent](https://github.com/quanterall/eagent) scales: every
simulated satellite has an owner of its own that holds its state and decides about it, owners are organised under a
hierarchy of managers, and the swarm grows towards 1,000,000. Two kinds of owner were measured. A light owner, one
Erlang process per satellite, costs 3.4 KB at rest; 1,000,000 of them fit in 3.7 GB, and 100,000 satellites with
physics run 168–252 times faster than real time on one node. A full eagent instance as each satellite's and cluster's
owner agent ran correctly up to 20,000 satellites in one node; with a real language model at 1,000 satellites the
agents put 10 of 10 faulty satellites in safe hold and acted on none of 10 false alarms.

On top of the swarm the engine models orbital physics (two-body, the full J2 force, drag, low-thrust burns), checked
against an independent arbitrary-precision integration (PQCF) to centimetres a day; conjunction screening and
collision avoidance by clusters, with collision probability from uncertain orbits; formation flying with navigation
errors; and repeatable runs. The independent check found the project's first J2 model 820 km off after a day, and
several later measurements exposed errors of the same kind: each is listed with its correction (section 6).

What is not demonstrated: one million fully operational agents, more than one node, and coordinated collision
avoidance for satellites threatened at once a few kilometres apart.

## 1. The question and the approach

eagent gives a device an owner agent: a profile with the device's metrics and limits, a monitor that alerts on them,
agents that read the metrics and act through the device's own API, and a person who approves every write. The
question here is what that costs per device and what breaks first as the number of devices grows, with satellites
as the devices because their state, their physics and their failure modes are well defined.

The approach is staged, as the specification ([SPECIFICATION.md](SPECIFICATION.md)) lays out: a single-node
prototype at 1,000 (Phase 0), stability at 10,000 (Phase 1), real subsystems and real eagent owners (Phase 2), and
the operations on top (collision avoidance, formations). A scale is claimed only once a run has measured it.
[STATUS.md](STATUS.md) tracks every requirement as implemented, partial or not yet.

## 2. The system

The engine is eSE, the eagent Swarm Engine. Since 0.8.0 it is a repository of its own,
[eagent-swarm-engine](https://github.com/quanterall/eagent-swarm-engine) (v0.2.0, a rebar3 dependency here), for any kind
of entity: the owners (light processes and full eagents), the Safety Validator's generic checks, the clock, the
managers, recovery and procedures. This repository is its first domain, the satellites (`apps/swarm`: `sat_entity`,
`sat_rules` and the orbital modules), with their HTTP interface (`apps/swarm_api`). Every result in this report was
measured before the split, with the same code in one repository; the tests and the PQCF gate pass after it
([ese.md](ese.md)).

- **The satellite's owner** (eSE's `ese_owner` with `sat_entity`; `sat_owner` is its API): one process per satellite, holding its state and version, telemetry and
  alerts. It accepts a command only at the current state version, before its deadline and from its current manager's
  epoch, answers a repeated command from its record, and goes into safe hold on invalid critical state.
- **The hierarchy** (`ese_mgr`): constellation, shell, plane and cluster managers; goals go down with a fan-out
  limit and aggregates come up, so no process talks to every satellite. A restarted manager takes the next epoch, and
  its satellites refuse the old one.
- **The physics** (`swarm_orbit`, `swarm_perturb`, `swarm_geopotential`, `swarm_physics`, `swarm_power`): pure,
  versioned calculations the owner checks before committing:
  - exact Kepler motion;
  - the full J2 force, J2–J4 about the pole of date, and the gravity field to degree and order 8 in the Earth-fixed
    frame;
  - exponential-atmosphere drag (fourth-order splitting, 30 s substeps);
  - burns by RK4, power and thermal.

  Since 10 December 2026 their math is PQCF's, implemented and certified with Lean 4 there at this project's request:
  the vectors, Kepler's motion, the zonal terms, the integrators, the gravity field, the Earth's orientation, time
  scales. The engine keeps its constants and the wiring. Before each swap PQCF's functions were checked against the
  engine's own at reference points, to 1e-13; the rest of the inventory follows
  ([requests/PQCF-math-inventory.md](requests/PQCF-math-inventory.md)).
- **The clock** (`ese_clock`): integer-nanosecond simulation time, a barrier per partition, ordered events,
  checkpoints, and step hooks for managers that must act at exact times (section 4.8).
- **The Safety Validator** (eSE's `ese_safety`, with a satellite's rules `sat_rules`): every burn passes it.
- **Operations:** conjunction screening and avoidance (`swarm_conjunction`, `swarm_avoid`, `swarm_conj`), collision
  probability (`swarm_pc`), formations (`swarm_relative`, `swarm_formation`, `swarm_formations`), navigation
  (`swarm_nav`, `swarm_navfilter`).
- **eagent owners** (eSE's `ese_eagent`, with the satellite's part in `sat_entity`): a full eagent instance for every
  satellite and cluster, in the same node.
- **The HTTP interface** (`apps/swarm_api`, [API.md](API.md)): runs and their control, for a visualisation client.
  TechUPGRADE's views use it ([the demonstration](https://demo.quanterall.com/techupgrade-swarm.mp4?v=177149362)).

## 3. How it was measured

- **Hosts.** Host A, an NVIDIA DGX Spark (GB10, 20 Arm cores, 128 GB memory unified with the GPU), which also served
  language models for other work throughout. Every run shared it. Host B, a second DGX Spark, was not free for this
  project, so nothing here ran on two nodes.
- **The guard** (`bench/guard.sh`): every benchmark runs under a memory cap, with a reserve left for the host's other
  services and a watchdog (written after a run froze host A, section 6).
- **The archive** (`tools/archive_runs.py`, [history](results/history/HISTORY.md)): every run, passed or failed,
  with its commit, whether the tree was clean, its configuration and its raw output. Failures and withdrawn results
  are in [INCIDENTS.md](results/history/INCIDENTS.md).
- **Tests** (`tools/test.sh`): 133 at the time of writing, every run recorded.
- **The physics gate** (`bench/pqcf_reference`): the engine against PQCF, Quanterall's arbitrary-precision Taylor
  integrator, as an independent reference; eight checks with limits, failing the run when one is exceeded
  ([verification-pqcf.md](results/verification-pqcf.md)).
- **Repeatable runs** (since 0.4.0, the default): the managers act at the clock's steps, so the same parameters give
  the same run whatever the host's load (section 4.8).
- **How the code was written.** The engine, the benchmarks and these documents were written by an AI coding agent
  (Claude Code) working for the project's owner. Every change went through a pull request that a person reviewed and
  merged; publication to GitHub and deployments needed the owner's word each time. Two external reviews of the
  repository were also taken into account (section 6).

## 4. Results

### 4.1 The light owner and the swarm (Phase 0, Phase 1)

| | Result | Source |
|---|---|---|
| A light owner at rest | 3.4 KB; hot state 170–340 bytes (cap 8,192) | [phase0-light-owner](results/phase0-light-owner.md) |
| 1,000,000 owners, no physics | 3.7 GB; one telemetry sample to all in 1.26 s | same |
| 100,000 satellites with physics | 0.56 GB; 168–252 times faster than real time (coasting / 10% burning) | [phase0-simulation](results/phase0-simulation.md) |
| Phase 0 acceptance, 1,000 satellites | all eight tests pass; the scenario run twice ends bit-identical | [phase0-acceptance](results/phase0-acceptance.md) |
| Phase 1 exit gate, 10,000 satellites | 30 minutes of wall time (36 simulated days), 1,037 owner and 259 manager kills, nothing quarantined, memory +7.9%, step p99 stable | [phase1-stability](results/phase1-stability.md) |

In Starlink's shape (nine shells from the public catalogue of 8 December 2026, 10,495 satellites, the constellation
scenario) eSE held 600x and reached about 2,400x at most, as in its own layout
([starlink-scale](results/starlink-scale.md)). Screening the real Starlink orbits against the other catalogued objects
for a day, at SpaceX's own threshold, eSE's rule would maneuver each Starlink satellite about 25 times a year with an
assumed covariance (3 to 106 across the assumptions), against the 36–46 SpaceX reports; 97% for active satellites, as
in SpaceX's report ([starlink-avoidance](results/starlink-avoidance.md)). Against SpaceX-quality trajectories of 300 real
Starlink satellites, eSE's physics with J2 and drag predicts a position to about 50 m after an hour and 3.5 km after
twelve (median; [starlink-orbits](results/starlink-orbits.md)).

The command latencies first published for the light owner were withdrawn: they measured commands that did nothing
(section 6). 1,000,000 satellites *with physics* froze host A once and wait for a dedicated host.

### 4.2 eagent instances as owners (Phase 2)

- **eagent alone, at 1,000,000 instances in one node,** after four fixes in eagent made for this scale (creation no
  longer depending on the population, the monitor's checks spread over time): creating an instance takes 0.33 ms at
  1,000,000 (8.9 ms at 100,000 before the fixes), 5.2–5.4 KB each; with 20,000 checks started per tick its monitor
  checked all 1,000,000 within a 120 s window, in 10.8 GB
  ([phase0-eagent-baseline](results/phase0-eagent-baseline.md)). Without physics or agents running: an instance
  idle under its monitor.
- **eagent as the owner agent of every satellite and cluster,** with the simulation running, a scripted stand-in for
  the model: correct at 100, 1,000, 10,000 and 20,000 satellites (every faulty satellite alerted and put in safe hold,
  no false alerts, every answer equal to a recorded reading). At 20,000 it is slow: two shared eagent processes queue
  and an alert run takes 13 s at the median ([phase2-real-eagents](results/phase2-real-eagents.md)).
- **With a real model** (Qwen3-Coder-Next through FVLLMP's router), 1,000 satellites: 10 of 10 faulty satellites put
  in safe hold, 0 of 10 healthy controls acted on, although they were told their battery was low (same source).

### 4.3 Orbital physics

Checked against PQCF over a simulated day, the engine stepping 30 s as the satellites do
([verification-pqcf](results/verification-pqcf.md)):

| Check | Worst error | Limit |
|---|---|---|
| two-body, 12 orbits (400–1,200 km, equatorial to retrograde) | 52 µm | 0.1 mm |
| the full J2 force, the same orbits | 10.8 cm | 25 cm |
| a formation member's position relative to its reference, J2 | 0.046 mm | 1 mm |
| convergence in the step (10 / 30 / 60 / 300 s) | 0.7 mm / 5.9 cm (fourth order) | 25 cm |
| J2's energy kept | 9e-11 relative | 1e-9 |
| J2 and drag across the density table's bands (380–620 km) | 11.9 cm | 25 cm |
| J2 and drag within one band, 30 / 300 s steps | 6.9 cm | 25 cm |
| a 600 s burn under J2, then a day | 8 µm after the burn, 8 mm after a day | 5 cm |

A second, external reference, Orekit 13.1.10 set to the same force models, gives the same picture: two-body within
57 µm, J2 within 10.79 cm, J2 and drag 6.88 cm, a burn 8.4 mm and a formation's relative motion 0.05 mm after a
day. Case by case the engine's distance from Orekit and from
PQCF differ by at most 34 µm: the two independent references agree with each other far more closely than with the
engine ([verification-orekit](results/verification-orekit.md)). A third, Basilisk 2.12.2, run finely enough (a 1 s
task step), converges on the same: about 50 µm, 10.79 cm and 6.5 cm, a formation within 0.1 mm
([verification-basilisk](results/verification-basilisk.md)).

The engine integrates its model accurately; the model itself is simplified. Against Orekit's full force model (a 70x70
gravity field in the Earth-fixed frame, the Sun and Moon, radiation pressure, NRLMSISE-00 with recorded space weather)
a satellite in low orbit is 15–18 km away after a day. Most of that comes from the gravity field beyond J2 (degrees 3–4
alone about 10 km, nearly all of it the terms that depend on longitude: J3 and J4 are half a kilometre), then J2's
axis (the J2000 one, not the Earth's real pole: about 1 km) and the atmosphere (about 1 km at 400 km); the Sun, Moon
and radiation pressure are tens of metres. The engine now offers J2–J4 about the pole of date (`zonal`, within about
50 m of Orekit's own zonal model after a day); it closes 0.6–1.5 km of the gap. The rest needs the Earth's rotation
in the engine ([fidelity-orekit](results/fidelity-orekit.md)). Further comparisons with other systems are planned
([bench/external_comparison](../bench/external_comparison/README.md)).

### 4.4 Collision avoidance (Phase 3)

- **A cluster's escape:** a debris object passing 200 m from a satellite; the satellite's cluster of ten burns
  (the threatened satellite first), every burn through the Safety Validator, and the pass becomes 2,000 m. Failures
  (a failed thruster, a low battery, a rejected or late approval) end escalated, not hidden
  ([phase3-collision-avoidance](results/phase3-collision-avoidance.md)). With eagent owners and approvals, the miss
  is the target's when approvals come quickly; the time an agent or a person takes is part of the maneuver
  ([phase3-collision-eagent](results/phase3-collision-eagent.md)).
- **On the satellites' own physics:** under J2 and drag, six objects at once resolved at 2,200–2,208 m; the planned
  miss within 0.3% of the one the satellite's physics flies 3–6 h ahead (24 h ahead: 3.7% wider)
  ([phase5-perturbations](results/phase5-perturbations.md)).
- **Between clusters:** an escape may not create a new close approach with other satellites. The cheapest that does
  not is taken; if every escape would, the satellites in the way join it; if their manager refuses, the farthest close
  approach an escape allows is taken and reported (measured: about 1.0 km from a controlled neighbour, against 200 m
  from debris).
- **Back to the slot:** after the pass every satellite, a joined one included, is within 0.1 m of where it would have
  been without any maneuver (2–3 m under J2 and drag; six clusters at once within 3–19 m).
- **Collision probability** ([phase3-collision-probability](results/phase3-collision-probability.md)): each pass's
  probability from the catalogued orbit's uncertainty; deciding by it maneuvers fewer passes than deciding by the
  miss. With an uncertainty growing with the time to the encounter, decisions start diluted and come later
  (measured: two of three maneuvers planned 0.7 and 1.4 h later). Passes whose probability stays below the threshold
  are not maneuvered even at 200 m: a property of the rule at that threshold.
- **Not solved: escapes planned side by side.** Five satellites 3.5 km apart on one orbit, each threatened by its own
  object. On 8 December two satellites came within 393 m of each other. A common escape cannot clear them all:
  shifting the train along its orbit moves one away from its object's crossing and the next towards its own. Two
  further designs were measured and not kept (one came to 6 m). Measured again on 9 December, after later changes to
  avoidance, the satellites stay more than 1.3 km apart. What remains is escapes that undo each other: each plan
  handles one object, so a satellite threatened by several (its own, or through an escape it joins) gets burns that
  work against each other. 4 of 15 passes ended short of the target, the worst at 451 m. A plan now keeps a
  satellite's other passes clear when it can, and otherwise takes the escape whose worst miss is farthest. That
  roughly doubled the worst distance, to 871 m, but 4–5 passes still end short. With 4–6 hours of warning every
  pass clears. After fixes to the returns to the slots (per satellite, in pieces, the right slot) and to the escapes
  (neighbours checked until a drift can be stopped), the train with four hours' warning is resolved: no two
  satellites come within 3 km, and each returns to within 440 m of its slot.
  Sideways escapes move a satellite at most about 600 m with these thrusters, too little to help
  ([phase3](results/phase3-collision-avoidance.md#one-escape-for-all-of-a-satellites-passes-9-december-2026)).

### 4.5 Formation flying

- **Offline** (`bench/formation`): ten satellites on helices within about 1 m for 24 hours; a misfire of 2.5 cm/s
  corrected in 7 hours; a line reshaped into a ring with at least 119 m kept; the reference lost and replaced with no
  burn ([phase4-formation](results/phase4-formation.md)).
- **In the engine:** up to 100 formations of ten, the manager's work linear (~0.2 ms per formation per orbit);
  relocation along the orbit (5 km in 24 orbits), reshaping, a separation guard holding burns that would bring two
  members within 100 m; a reference whose propulsion fails is found from its telemetry and replaced by the member
  nearest the centre. Under the full J2 force and drag the members stay within 30 m (worst 28 m)
  ([phase5-perturbations](results/phase5-perturbations.md)).
- **With eagent owners:** each member's owner watches its formation error; a move of the whole formation needs every
  owner's consent, through eagent's approvals (stand-in model).

### 4.6 Navigation

The managers can plan from measured states (synthetic dgnss-like and gnss-like errors, correlated between nearby
satellites). Each member's relative orbit is fitted with the simulation's own physics, by QR least squares, with a
covariance. Under J2 and drag in repeatable runs the formations stay near 30 m with either kind of error (worst
30–34 m). The covariance is honest against white noise (NEES 2.67, 3 expected) and somewhat optimistic against the
engine's time-correlated errors (NEES 3.6–4.0) ([phase6-navigation](results/phase6-navigation.md)). A thruster
misfire under gnss is recovered from as with exact states (peak 684 m in both, under 30 m again 5.6 h later).

### 4.7 Scale of the operations

At 1,000 satellites and six objects a screening pass under J2 and drag takes 1.2 s of wall time; at 10,000, 11 s
(offline, 20 cores), which at 600x spaces the passes about 1.8 simulated hours apart: not measured in the engine at
that size.

### 4.8 Repeatable runs

The formation and conjunction managers first acted on a half-second wall-time timer, at whatever simulated time had
been reached; runs with the same settings differed (misfire peaks of 353 m and 654 m), and more on a loaded host.
They now act at the clock's steps, the clock waiting for them. Measured: two runs of a misfire case identical in 180
of 180 samples, idle or with the host loaded; six conjunctions resolved at the same misses to the millimetre. The
price: a collision run slows while it plans (about 280x instead of 600x)
([repeatability](results/repeatability.md)).

## 5. What is not demonstrated

- One million fully operational satellite agents; the 100,000-satellite Phase 2 gate (it did not fit beside the
  host's other services); real eagent owners beyond 20,000.
- More than one node: partition placement, node loss, cross-node fencing (no second node was available).
- The real model with formation owners (a scripted stand-in so far); the engine's own managers calling a model.
- Coordinated escapes for satellites threatened at once a few kilometres apart (section 4.4).
- A covariance from orbit determination; the satellites' own covariance; a validation of the probabilities against
  an independent reference or a Monte Carlo.
- The gravity field beyond degree 8, a time-varying atmosphere, the atmosphere's rotation.

## 6. Mistakes, and how they were found

The project's own errors, in the order found. Most were found by a measurement that disagreed with the expectation,
or by an independent check; two by external reviews.

| What was wrong | How it was found | Correction |
|---|---|---|
| Published light-owner command latencies measured commands that did nothing (burns without direction or duration) | external review | withdrawn; benchmark burns verified by their effect ([phase0-corrections](results/phase0-corrections.md)) |
| A 1,000,000-satellite simulation froze host A: each owner kept a physics step's garbage (32 KB, against 3.4 KB at rest) | the host stalled; the measurement at 10,000 explained it | owners hibernate after each step; every benchmark under a memory guard |
| The command ledger grew without bound (one-year deadlines in a trial) | a stability trial failed | a command horizon of one hour |
| The first J2 model (secular rates on the osculating orbit) was **820 km off after a day**, published in 0.2.0 and 0.3.0 | the PQCF check | the full J2 force, fourth order; every result measured again (0.3.1) |
| Drag depended on the step length (16 m a day between 30 s and 300 s steps) | a navigation filter disagreed with the satellites | drag applied kick-drift-kick |
| Formations planned at the first tick after each orbit read the oscillation of the real J2 as a drift (353 m) | formations failed under the full force | planning at whole orbits, ahead of the instant |
| Screening, planner and debris placement used two-body motion while the satellites moved under J2 and drag: passes predicted at 3 km were 17–361 km apart | a run with six objects | everything on the satellites' own physics |
| Avoidance burns started when the command arrived, not when planned: at 600x a plan takes up to an hour of simulated time, and burns fell short (1.3–1.7 km of 2.2 km) | the plans' predictions against the passes | burns start at a time fixed in the plan |
| The return to the slot left every satellite 114 m off: burns quantised to the 10-minute passes, oscillations adding up, the drift back one burn too long | measured for the first time with a satellite that joined | 0.1 m |
| A conclusion that formations "need dgnss-grade navigation" (gnss: 131 m) | repeatable runs: the 130 m came from the wall-time timer | corrected in the documentation; gnss now near 30 m |
| A real-model eagent agent reported an approval it had not requested, 36 times, and eagent learned those runs as successes | the manager checked the orbits, not the answers | in eagent: no learning from answers citing approvals their tools did not produce; one conversation per request |
| An empty release on GitHub for about two minutes (0.3.2): inline publishing commands went on after the export refused a dirty tree | the check after the push | a guarded publishing script |
| A manager retried busy followers in a loop that never ended within a tick, freezing repeatable collision runs | the first run of the train scenario | tried once a tick; a test |
| The formation history's separation check (after the physics change) re-propagated satellites for every pair and minute: 4.1 s a sample of 100 formations | repeatable runs ran at 130x | trajectories once per sample: 0.37 s, identical results |

One lesson recurs: a model or a measurement consistent with itself is not therefore correct. The physics was wrong
until an independent reference was used; the navigation conclusion was wrong until the runs were repeatable; the
return error was invisible until a case that had not been measured was.

## 7. Reproducing

Erlang/OTP 27 and rebar3. `rebar3 compile` (it fetches eSE from GitHub at the tag in `rebar.config`); `tools/test.sh` (with `PQCF_DIR` set to a PQCF checkout, the physics gate
too); each result's harness is in `bench/`, and each write-up names its runs. The engine with its interface:
`SWARM_API_AUTH=off SWARM_API_PORT=18610 erl -pa _build/default/lib/*/ebin -eval
'application:ensure_all_started(swarm_api)'`, then the scenarios through [API.md](API.md).
