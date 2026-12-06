# Implementation status

Against [SPECIFICATION.md](SPECIFICATION.md), edition 1.3. **Implemented** means the code does it and a test
shows it. **Partial** means part of the requirement is met, and the table says which part. **Not yet**
includes work the specification schedules for later phases. Updated with every change that moves a row.

Last updated: 5 December 2026, after Phase 1's stability run ([results/phase1-stability.md](results/phase1-stability.md)).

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
| SIM-004 low-thrust burns | Implemented | `swarm_physics`, checked against the rocket equation |
| SIM-005, SIM-006 power, thermal | Implemented | `swarm_power`: eclipse (cylindrical shadow), battery with solar, loads and burns (payload paused during burns), first-order lumped temperature; synthetic parameters |
| SIM-007, SIM-008 physics provenance, owner commit | Implemented | inputs validated; result checked for satellite, frame, version, time and model |
| CLK-001, CLK-002 clock authority, event order | Implemented | barrier on advanced or quarantined owners; fencing; versioned checkpoint with events; supervised clock |
| DET-001 deterministic replay | Partial | the acceptance scenario run twice is bit-identical for all 1,000 satellites, a crash and restore included; no event log to replay from |
| CON-001 to CON-007 conjunction screening | Partial | `swarm_conjunction`, `swarm_conj`: screening of every satellite against injected objects every 10 simulated minutes (radial-band filter, refined closest approaches), events with history, avoidance by the cluster; exact positions, no covariance or collision probability; objects are only injected ones |
| SAFE-001 to SAFE-003, SAFE-005 to SAFE-008 Safety Validator | Implemented | `swarm_safety`, `swarm_safety_shard` |
| SAFE-004 minimum separation | Partial | an avoidance plan is checked for the cluster's spacing and for new close approaches with the plane's other satellites; the Safety Validator itself does not check separation |
| SAT-008 local procedures | Implemented | station-keeping runs as a managed, versioned procedure, model-free, through the Safety Validator |
| LRN-001 to LRN-003 procedure lifecycle | Partial | `swarm_procedures`: versions with purpose, trigger, preconditions, actions, parameters and evidence; candidate → shadow test → canary on a cohort → active; rollback; a safety violation disables a version at once. Procedures are written by people: none is learned automatically yet |
| MOD-001 to MOD-003 model budget | Implemented | `swarm_model`; fake model backend only |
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
| Conjunction screening and collision avoidance | Partial | one debris object against the whole constellation; a cluster of 10 moved together, burns through the Safety Validator, retries and escalation; 200 m → 2,000 m measured from the actual orbits, at 1,000 and 10,000 satellites; exact positions, no covariance; only the target's cluster acts ([results/phase3-collision-avoidance.md](results/phase3-collision-avoidance.md)) |
| Real eagent owner agents | Partial | every satellite and cluster with a full eagent instance, up to 20,000 satellites in one node: eagent's monitor alerts, its agents act through its device API and approvals, the satellites execute; with the real model (Qwen3-Coder-Next through pearl) at 1,000: 10 / 10 faulty put in safe hold, 0 / 10 healthy controls acted on a false alert; at 10,000 and 20,000 a scripted stand-in ([results/phase2-real-eagents.md](results/phase2-real-eagents.md)) |

## The external review (5 December 2026)

A static review of an earlier snapshot of this repository found the problems corrected above (see
[results/phase0-corrections.md](results/phase0-corrections.md)). Two of its findings no longer applied when it was read: the Safety Validator and the model budget
were already built (steps 5 and 6). One finding was mistaken: the build passes with `warnings_as_errors`.

**The light-owner command benchmark of step 2 measured commands that did nothing.** Its burns had neither
direction nor duration, and the owner of that time accepted them without starting a burn. Its command
latency figures are withdrawn ([phase0-light-owner.md](results/phase0-light-owner.md)) and will be measured
again with real burns. Its memory and telemetry figures stand.
