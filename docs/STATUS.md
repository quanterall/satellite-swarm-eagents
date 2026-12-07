# Implementation status

Against [SPECIFICATION.md](SPECIFICATION.md), edition 1.3. **Implemented** means the code does it and a test
shows it. **Partial** means part of the requirement is met, and the table says which part. **Not yet**
includes work the specification schedules for later phases. Updated with every change that moves a row.

Last updated: 6 December 2026, after collision avoidance in the engine, eagent owners up to 20,000 and the HTTP interface ([results/phase2-real-eagents.md](results/phase2-real-eagents.md), [results/phase3-collision-avoidance.md](results/phase3-collision-avoidance.md), [API.md](API.md)).

| Requirement | Status | Where, and what is missing |
|---|---|---|
| SYS-001 experiment run from a scenario | Partial | `swarm_runs` (the HTTP interface): a run from a scenario with its parameters, run id, configuration hash and versions; the run record is kept in memory only, lost when the engine restarts |
| SYS-003, SYS-004 provisioning and membership | Implemented | `swarm_provision`: refuses duplicate or running ids, rolls back on failure |
| SYS-006 deterministic scenario | Implemented | same scenario, same constellation (test) |
| SAT-001 identity and state version | Implemented | one live owner per id |
| SAT-004, SAT-005 health and alerts | Implemented | `sat_owner` |
| SAT-006, SAT-007 command validation and outcome | Implemented | outcomes in the partition's store until the deadline, across restarts; deadlines within `command_horizon_s` (1 h), so the ledger stays bounded |
| SAT-010 safe hold | Implemented | |
| SAT-011 bounded hot state | Implemented | measured 170-340 bytes against an 8,192-byte cap |
| HIE-001 to HIE-005 hierarchy, goals, aggregates, fan-out | Implemented | once per child per time, partial aggregates, goal waiters and timeouts |
| HIE-006, HIE-009 manager recovery and epoch fencing | Implemented | a restarted manager takes the next epoch, tells its satellites and resumes its goals in progress; aggregates rebuild from the next summaries; satellites can be transferred between clusters, and refuse their old manager |
| SIM-001, SIM-002 modes, simulation time | Implemented | `swarm_clock` |
| SIM-003 two-body propagation | Implemented | `swarm_orbit`, checked against period and energy |
| Perturbations: J2 and drag | Implemented (run parameter, default off) | `swarm_perturb`: the full J2 force (fourth-order splitting with the exact two-body motion; within 5 cm a day of PQCF's arbitrary-precision integration, [verification-pqcf](results/verification-pqcf.md); the first, secular model was 820 km off) and drag in an exponential atmosphere, per-satellite ballistic coefficient; tested against analytic rates; formations kept within 30 m and collision avoidance passing under both ([phase5-perturbations](results/phase5-perturbations.md)). Not yet: short-period and higher terms, a varying atmosphere, the avoidance planner's own prediction |
| SIM-004 low-thrust burns | Implemented | `swarm_physics`, checked against the rocket equation |
| SIM-005, SIM-006 power, thermal | Implemented | `swarm_power`: eclipse (cylindrical shadow), battery with solar, loads and burns (payload paused during burns), first-order lumped temperature; synthetic parameters |
| SIM-007, SIM-008 physics provenance, owner commit | Implemented | inputs validated; result checked for satellite, frame, version, time and model |
| CLK-001, CLK-002 clock authority, event order | Implemented | barrier on advanced or quarantined owners; fencing; versioned checkpoint with events; supervised clock |
| DET-001 deterministic replay | Partial | the acceptance scenario run twice is bit-identical for all 1,000 satellites, a crash and restore included; no event log to replay from |
| CON-001 to CON-007 conjunction screening | Partial | `swarm_conjunction`, `swarm_conj`: screening of every satellite against injected objects every 10 simulated minutes (radial-band filter, refined closest approaches), events with history, avoidance by the cluster; exact positions, no covariance or collision probability; objects are only injected ones |
| SAFE-001 to SAFE-003, SAFE-005 to SAFE-008 Safety Validator | Implemented | `swarm_safety`, `swarm_safety_shard` |
| SAFE-004 minimum separation | Partial | an avoidance plan is checked for the cluster's spacing and for new close approaches with the satellites near it; a formation's reshape is checked on its plan (closest approaches refined), and every member's burns are checked by the formation's manager before they are commanded (held when they would bring two within 100 m: a fast reshape kept 112 m instead of 24 m; [phase4-formation](results/phase4-formation.md)); separation measured continuously; the Safety Validator itself does not check separation |
| SAT-008 local procedures | Implemented | station-keeping runs as a managed, versioned procedure, model-free, through the Safety Validator |
| LRN-001 to LRN-003 procedure lifecycle | Partial | `swarm_procedures`: versions with purpose, trigger, preconditions, actions, parameters and evidence; candidate → shadow test → canary on a cohort → active; rollback; a safety violation disables a version at once. Procedures are written by people: none is learned automatically yet |
| MOD-001 to MOD-003 model budget | Implemented | `swarm_model`, the engine's own model gate: its backend is a fake model (the engine's managers have not called a real model). The real model (Qwen3-Coder-Next) was used by the **eagent owner agents**, outside this gate ([results/phase2-real-eagents.md](results/phase2-real-eagents.md), [results/phase3-collision-eagent.md](results/phase3-collision-eagent.md)) |
| DET-002 recorded model answers | Implemented | replay from the record, tested |
| HUM-001, HUM-002 human oversight | Partial | canary and promotion need the responsible shell owner's approval (or a scripted one, recorded as such); escalations reach cluster managers; no queue or dashboard for people yet |
| OBS-001, OBS-002, OBS-004 metrics | Implemented | `swarm_metrics` |
| OBS-005 metrics overhead | Partial | below what the shared host resolves; needs the dedicated host |
| REC-001 owner failure stays local | Implemented | temporary owners behind a keeper; crash loops quarantined |
| REC-002 recovery from snapshot and events | Partial | restored from its snapshot, caught up through the physics; durable across node restarts only with `store_dir`; no event log |
| REC-003 to REC-005 manager failover, node loss, migration | Not yet | |
| REC-006 clock recovery | Implemented | fails closed on a corrupt or foreign checkpoint |
| REC-007 partition isolation | Partial | 10,000 satellites for 30 minutes with 1,037 owner and 259 manager kills: nothing quarantined, steps stable; no overload test of one partition yet |
| VIS-001 read-only interface | Implemented | `apps/swarm_api` ([API.md](API.md)): runs, status, catalog, satellites, hierarchy, conjunctions, metrics, events, report; run control (start, pause, resume, stop) |
| Multi-node execution | Not yet | one node only |
| Physical formations | Partial | `swarm_relative`, `swarm_formation`: a formation independent of the management cluster; members on natural relative orbits (helices) around a reference satellite, measured in curvilinear coordinates and kept with along-track and normal burns through the Safety Validator ([results/phase4-formation.md](results/phase4-formation.md)). **In the offline harness** (`bench/formation`): ten satellites within ~1 m for 24 hours; a misfire of 2.5 cm/s corrected in 7 hours; reconfiguration line → ring (≥ 119 m kept); **leader failure** (a new reference, no burn needed). **In the engine** (scenario `formation`, through the interface): up to 100 formations of 10, the manager's work linear (~0.2 ms per formation per orbit); a misfire corrected; **relocation** (5 km along the track) and **reshaping** (line → ring) as run parameters; under the full J2 force and drag within 30 m (worst 28 m; a relocation under them ends 40 m off, not yet investigated) ([results/phase5-perturbations.md](results/phase5-perturbations.md)). With navigation errors (run parameter `navigation`): a fit with the simulation's own physics, formations within 30 m under J2 and drag with dgnss-like errors, not with gnss-like ones (131 m) ([phase6-navigation](results/phase6-navigation.md)); an uncommanded burn is detected poorly. With eagent owners: members' formation error as an owner metric (eagent alerts), and maneuvers of the whole formation only with every owner's consent, through eagent's approvals (stand-in model). Not yet: leader failure in the engine; the real model with formation owners |
| Runs kept across restarts, pass/fail reports | Implemented | `swarm_run_store`; each report's `result` from stated `criteria` ([API.md](API.md)) |
| Conjunction screening and collision avoidance | Partial | one or more debris objects against the whole constellation, screened every 10 simulated minutes; for every pass below the target, the threatened satellite's cluster moves (the threatened satellite first, the cluster following), burns through the Safety Validator, retries and escalation; after the pass the satellites return to their slots (measured 1.6–84 m); with eagent owners and approvals. **Coordinated between clusters:** the maneuver may not create a new close approach with other satellites (the cheapest escape that does not is taken; when every escape would, the satellites in the way join it) ([results/phase3-collision-avoidance.md](results/phase3-collision-avoidance.md)). **With uncertain orbits:** catalogued orbits with an error, the collision probability of every pass, and a decision by probability ([phase3-collision-probability](results/phase3-collision-probability.md)). Not yet: a covariance that grows with time to the encounter; the planner predicts in two-body motion while the screening can include J2 and drag; the return of satellites that joined is not measured |
| Real eagent owner agents | Partial | every satellite and cluster with a full eagent instance, up to 20,000 satellites in one node: eagent's monitor alerts, its agents act through its device API and approvals, the satellites execute; with the real model (Qwen3-Coder-Next through pearl) at 1,000: 10 / 10 faulty put in safe hold, 0 / 10 healthy controls acted on a false alert; at 10,000 and 20,000 a scripted stand-in ([results/phase2-real-eagents.md](results/phase2-real-eagents.md)) |

## The external review (5 December 2026)

A static review of an earlier snapshot of this repository found the problems corrected above (see
[results/phase0-corrections.md](results/phase0-corrections.md)). Two of its findings no longer applied when it was read: the Safety Validator and the model budget
were already built (steps 5 and 6). One finding was mistaken: the build passes with `warnings_as_errors`.

**The light-owner command benchmark of step 2 measured commands that did nothing.** Its burns had neither
direction nor duration, and the owner of that time accepted them without starting a burn. Its command
latency figures are withdrawn ([phase0-light-owner.md](results/phase0-light-owner.md)) and will be measured
again with real burns. Its memory and telemetry figures stand.
