# SATELLITE-SWARM-EAGENTS

Functional & System  
Specification

eagent-based satellite constellation control and scalability experiment

**Table 1. Document control and system boundary**

| **Document ID**       | **SSE-FS-001**                                                                                              |
|-----------------------|-------------------------------------------------------------------------------------------------------------|
| **Version**           | 1.3 - Repository edition of 1.2, with the project's review (see 1.3 and Appendix E.2) |
| **Date**              | 5 December 2026                                                                                             |
| **Status**            | Draft; pending Phase 0 measurements and engineering approval                                  |
| **Intended audience** | eagent / Erlang engineering, simulation engineering, architecture, test and operations                      |
| **System boundary**   | Simulation and scalability experiment only; no real spacecraft command capability or live TT&C integration. |

**Important qualification**

This is an independent engineering specification for the open-source project satellite-swarm-eagents, inspired by the public Starmind constellation concept. It does not describe or claim to reproduce SpaceX proprietary systems. Public authorization facts are separated from experiment assumptions. All spacecraft parameters not confirmed by public source material remain configurable.

# 1. Purpose and document conventions

This document defines the proposed functional, architectural, data, interface, operational and verification requirements for satellite-swarm-eagents (also called eagent-1M): a simulation and scalability experiment in which each simulated satellite is represented by an eagent owner-agent instance running in an Erlang/OTP distributed system.

The specification is intended to guide Phase 0 implementation while keeping uncertain spacecraft design parameters configurable. Requirements use “shall” for mandatory behaviour, “should” for recommended behaviour and “may” for optional capability. Section 7 is the authoritative catalogue of uniquely identified, testable system requirements. Other sections explain architecture and verification; any additional mandatory behaviour introduced there is cross-referenced to a Section 7 requirement.

## 1.1 Requirement priorities

**Table 2. Requirement priority definitions**

| **Priority**    | **Meaning**                                                                                                                                                     |
|-----------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **P0 - Must**   | Required for the first usable end-to-end Phase 0 system and its acceptance tests.                                                                               |
| **P1 - Should** | Required for the credible 10k-100k demonstration; may follow the initial single-node prototype.                                                                 |
| **P2 - Later**  | Stretch capability for 500k-1M scale objectives; not a Phase 0 or primary 100k gate.                                                                            |
| Token rule      | P0-P2 are requirement priorities. S0-S4 are population scale stages. Phase 0-5 are delivery phases. These namespaces are distinct and must not be interchanged. |

## 1.2 Normative and design notes

- A requirement is normative only where it uses “shall” and has a unique requirement ID in Section 7. Explanatory design text elsewhere is not an independent acceptance gate unless it is explicitly cross-referenced to a Section 7 requirement.

- All numeric test parameters that depend on hardware or on unknown spacecraft design data shall be stored in versioned scenario configuration, not hard-coded into agent logic.

- For a fixed build, input dataset, scenario configuration and random seed, the simulator shall provide deterministic partition-local replay and deterministic cross-partition outcomes at explicitly synchronized boundaries, subject to the tolerances in §23.2.

## 1.3 Revision history and review disposition

Version 1.2 incorporated the technical review of v1.0 and the supplied redline change inventory. Version 1.3 is the repository edition: it adds the project's own review of 1.2, recorded in Appendix E.2, and is maintained as Markdown in the repository from now on. The review findings and their dispositions are recorded in Appendix E. Numeric values marked “proposed” remain provisional until measured and ratified.

**Table 3. Revision history**

| **Version** | **Date**        | **Change summary**                                                                         | **Status**                                   |
|-------------|-----------------|--------------------------------------------------------------------------------------------|----------------------------------------------|
| 1.0         | 4 December 2026 | Initial proposed functional and system specification.                                      | Superseded by v1.2 review draft.             |
| 1.1         | 5 December 2026 | Review proposal: 42 tracked edits at 41 locations and 30 anchored comments.                | Review proposal.                             |
| 1.2         | 5 December 2026 | Incorporates accepted review fixes; flags unresolved decisions and provisional thresholds. | Superseded by 1.3.                           |
| 1.3         | 5 December 2026 | Repository edition: project named satellite-swarm-eagents; model budget, human oversight, recorded model answers and a read-only visualization API added (7.9); eagent 0.3.1 findings (22.4); two Phase 0 baselines; reference hardware; Charter (19); Markdown conversion. | Draft; approval pending.                     |

# 2. Executive summary

The primary objective is to measure how far the eagent architecture can scale when each agent represents a stateful, autonomous satellite-like entity and a hierarchical OTP control system coordinates the population. The staged targets are S0=1,000, S1=10,000, S2=100,000, S3=500,000 and S4=1,000,000 logical satellite agents. S2 (100k) is the primary scale-success gate; S3 and S4 are stretch objectives dependent on measured per-agent memory, scheduler, mailbox, networking, manager topology and declared hardware limits.

The experiment is not primarily an astrodynamics research project. Orbital and spacecraft models exist to create meaningful agent workloads and to exercise formation coordination, propulsion management, anomaly handling and conjunction response. Physics is deliberately separated from agent decision-making so that a lightweight model can later be replaced by a higher-fidelity library without redesigning eagent.

**Table 4. Core design principle**

| **Core design principle: One satellite = one logical eagent owner. The agent owns the satellite’s operational state and decision history; dedicated simulation services calculate state transitions; the deterministic Safety Validator validates proposed actions before they affect the simulated vehicle.** |
|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|

## 2.1 Key design decisions proposed by this specification

- Use one eagent instance per simulated satellite. Treat the process-per-agent memory and scheduler footprint as a hypothesis to measure, not a guaranteed capacity claim.

- Measure two satellite-agent implementations side by side: the full eagent instance as released (the baseline) and a light satellite owner built from eagent's components (owner state, alerts, learned procedures, the Safety Validator). The difference is a result of the experiment and guides changes to eagent (§22.4).

- Use a language model only where it adds value, within a budget, and never on the per-cycle control path (§7.9).

- Use pure OTP processes for hierarchy managers in the first implementation. Make eagent-based managers an experiment variant only where adaptive behaviour has a measurable benefit.

- Use asynchronous, versioned messages for hierarchy and cross-node coordination. Avoid global synchronous fan-out and avoid direct top-level calls to every satellite.

- Separate the orbital / spacecraft simulation plane from the intelligence and orchestration plane.

- Use a hybrid simulation clock: event-driven decision logic with configurable batched physics advancement at multiple rates.

- Place the deterministic Safety Validator service between an agent’s proposed action and the propulsion / physics command path; implement it as a stateless, partitioned worker pool rather than a single process.

- Implement conjunction screening as a dedicated service with broad-phase filtering. Do not perform all-pairs comparison across the whole constellation.

- Keep the first propulsion implementation generic and parameterized. Hall-effect electric propulsion is a plausible baseline assumption, not a confirmed hardware specification of any operator.

# 3. Goals, scope and exclusions

## 3.1 Primary goal

Demonstrate and quantify the ability of a clustered Erlang/OTP system using eagent to create, supervise, coordinate, observe, recover and operate a large population of independent satellite agents.

## 3.2 Secondary goals

- Demonstrate a reusable hierarchical control pattern for very large populations of agents.

- Demonstrate procedure learning and fast-path execution for repetitive station-keeping, formation and anomaly-response situations.

- Measure memory per agent, process count, reductions, scheduler utilization, mailbox lengths, message rate, command latency, recovery time and telemetry overhead.

- Exercise local coordination, cross-cluster aggregation, node failure, manager failover and deterministic scenario replay.

- Provide an adapter boundary for a later high-fidelity orbital propagation library and/or external telemetry feeds.

## 3.3 In scope

- Simulation of satellite lifecycle, orbit state, electric propulsion, power, thermal state, compute-payload load and health.

- One eagent instance per simulated satellite, including state ownership, monitoring, alerts, learned procedures and local decision-making.

- Cluster, plane and shell management, plus constellation-level experiment orchestration.

- Formation establishment and maintenance, station-keeping, conjunction notifications and simulated collision-avoidance manoeuvres.

- Fault injection, agent and node recovery, observability and progressive scalability testing.

- A deterministic simulation clock and replayable scenario definitions.

## 3.4 Out of scope for versions 0.1-1.2

- Any command path, credentials, network route, adapter or connection capable of controlling a real spacecraft, ground station, TT&C network or operational satellite constellation.

- Flight-qualified flight software, safety certification, regulatory approval, mission assurance or production cyber-security accreditation.

- Full-fidelity Earth gravity, atmospheric, radiation, thermal, attitude, optical-link or radio-frequency models.

- Exact reproduction of SpaceX or any other operator’s proprietary hardware, software, constellation geometry or operating procedures.

- Building a production-grade global debris catalogue or an authoritative operational conjunction assessment service.

# 4. Public context and explicit assumptions

The simulator is inspired by the public Starmind orbital-data-center concept. Publicly available regulatory information is useful for selecting initial orbital bands and for framing operational scenarios; it is not a full spacecraft engineering specification.

## 4.1 Publicly documented context used as initial configuration

The FCC Space Bureau’s Memorandum Opinion and Order and Authorization DA 26-1273, adopted and released on 25 November 2026, describes an authorized non-geostationary constellation of up to 1,000,000 satellites in six nominal orbital bands between 500 km and 1,002 km. The order identifies the following nominal altitude and inclination ranges \[1\].

**Table 5. Publicly documented nominal orbital shells**

| **Shell ID** | **Nominal altitude band** | **Inclination** | **Simulator use**             |
|--------------|---------------------------|-----------------|-------------------------------|
| **S1**       | 550-568 km                | 26-32°          | Initial nominal shell profile |
| **S2**       | 565-585 km                | 97.7°           | Initial nominal shell profile |
| **S3**       | 686-718 km                | 30°             | Initial nominal shell profile |
| **S4**       | 707-744 km                | 97.2°           | Initial nominal shell profile |
| **S5**       | 946-978 km                | 30°             | Initial nominal shell profile |
| **S6**       | 967-1,002 km              | 99.4°           | Initial nominal shell profile |

The authorization covers backup and emergency telemetry, tracking and command (TT&C) communications in the ranges 18.8-19.3 GHz space-to-Earth and 28.6-29.1 GHz Earth-to-space. The order states that optical inter-satellite links are intended for primary communications; the authorized radio-frequency use is limited to backup/emergency operations and subject to conditions \[1\]. The requested alternative-disposal waiver was deferred. Before deploying and operating satellites that will not be disposed of by atmospheric re-entry, the operator must file a modification application with supporting information \[1\].

The authorization’s deployment milestones are: at least one satellite deployed, placed in its assigned orbit and operated by 25 November 2033; 10% of the authorized maximum by 25 November 2035; 50% by 25 November 2038; and the remaining satellites needed to complete the authorized constellation by 25 November 2040 \[1\]. These are regulatory milestones, not a forecast or a commitment that the full constellation will be deployed.

The six nominal orbital bands are listed in Table 5. The authorization does not establish satellite count per shell, exact plane distribution, thruster type, propellant, mass, power budget, compute rating, formation size or internal control architecture. The simulation treats those as configurable scenario assumptions. The order also defers the requested alternative-disposal waiver; do not model alternative disposal as an approved operational method.

## 4.2 What is not established by the public authorization

**Table 6. Public-information limitations**

| **Do not hard-code as facts: The FCC authorization does not establish a specific thruster type, propellant, spacecraft mass, electrical power budget, computing payload rating, exact formation size or internal control architecture. These remain configuration inputs or explicitly labelled scenario assumptions.** |
|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|

## 4.3 Experiment assumptions

**Table 7. Experiment assumptions**

| **ID**   | **Assumption**                                                                                      | **Treatment**                                                                                                          |
|----------|-----------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------|
| **A-01** | One eagent instance represents one satellite.                                                       | Core architecture assumption; validate eagent lifecycle and memory footprint in Phase 0.                               |
| **A-02** | Cluster formation groups begin at 10 satellites.                                                    | Initial test default only; fully configurable and not asserted as a confirmed Starmind design.                         |
| **A-03** | Generic electric propulsion is available to each simulated satellite.                               | Model parameters are configurable; no specific propulsion architecture is attributed to Starmind.                      |
| **A-04** | Hall-effect thruster behaviour may be used as the first representative electric-propulsion model.   | A simulation assumption only. NASA documents Hall-effect propulsion and flown xenon, krypton and argon examples \[2\]. |
| **A-05** | Satellite state is held by the eagent; expensive or shared numerical calculations may be delegated. | Physics service returns proposed state deltas; the agent validates and commits its own updated state.                  |
| **A-06** | All scenarios are simulation-only.                                                                  | No live TT&C or hardware control adapters are included in this specification.                                          |
| **A-07** | The target maximum is one million agents, not a pre-claimed demonstrated capacity.                  | Each scale stage requires measured resource and performance evidence.                                                  |

## 4.4 Propulsion model assumption

The first propulsion model shall be technology-neutral and parameterized by thrust, specific impulse, efficiency, electrical power limit, duty cycle, propellant inventory and health. A Hall-effect thruster model may be selected for an initial representative case. NASA describes Hall-effect thrusters as electric propulsion devices that ionize and electrostatically accelerate propellant; it documents xenon, krypton and argon as propellants used in flown Hall systems, including Starlink examples \[2\]. The model shall not assume that Starmind uses a particular propellant.

# 5. System context and architecture

## 5.1 Logical architecture

The architecture is divided into a control/intelligence plane and a simulation/physics plane. Cross-plane communication uses explicit, versioned messages. The satellite agent is the authority for its own operational state; physics services are calculation providers and do not silently mutate agent state. Figure 1 provides the logical overview.

```mermaid
flowchart TB
  api["Experiment API / CLI<br/>scenario control, scale, fault injection"] --> orch["Constellation Orchestrator<br/>global goals, experiment lifecycle, coarse risk view"]
  orch --> shell["Shell Managers<br/>one or more shards per shell"]
  shell --> plane["Plane Managers<br/>cluster allocation, plane summaries"]
  plane --> cluster["Cluster Managers<br/>formation goals, local coordination"]
  cluster --> sats["Satellite eagents × N<br/>state, health, procedures, local decisions"]
  sats -- proposed actions --> gate["Safety Validator<br/>preconditions, bounds, expiry, idempotency"]
  gate -- approved commands --> phys["Partitioned Physics Services<br/>orbit, propulsion, power / thermal"]
  phys -- state delta / result --> sats
  clock["Simulation Clock & Scenario Scheduler<br/>deterministic time, multi-rate events"] --> phys
  phys --> conj["Conjunction Screening Service<br/>broad-phase index, candidate pairs, close-approach analysis"]
  conj -- risk notifications --> cluster
  sats -- telemetry / alerts --> store["Telemetry / Event Pipeline & Stores<br/>metrics, event history, snapshots, replay"]
  cluster -- aggregates --> store
  phys -- simulation metrics --> store
  orch -- experiment events --> store
  store -- global summaries --> orch
  store -. read-only API .-> viz["External visualization tenant"]
```

Figure 1. Proposed logical architecture. The drawing is conceptual; deployment may split or co-locate boxes according to measured load.

## 5.2 Architectural layers

**Table 8. Architectural layers**

| **Layer**                         | **Components**                                                 | **Primary responsibility**                                                                                   |
|-----------------------------------|----------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------|
| **Experiment control**            | CLI / API, scenario manager, constellation orchestrator        | Create and stop runs, load configuration, scale population, inject faults, collect global experiment status. |
| **Hierarchy control**             | Shell, plane and cluster managers                              | Aggregate summaries, decompose goals, limit fan-out, coordinate local groups.                                |
| **Agent intelligence**            | Satellite eagents                                              | Own local state, monitor health, evaluate goals, execute procedures, raise alerts and propose actions.       |
| **Safety and command governance** | Safety validator, command gate                                 | Validate proposed actions, enforce limits and idempotency, record approval or rejection.                     |
| **Simulation services**           | Clock, orbit, propulsion, power/thermal, conjunction screening | Advance simulated time, calculate state transitions and identify possible close approaches.                  |
| **Data and observability**        | Event log, snapshot store, metrics pipeline, dashboards        | Store replayable events and state snapshots; aggregate domain and infrastructure metrics.                    |

## 5.3 Deployment topology

- One or more Erlang/OTP nodes form a trusted experiment cluster. Satellite agents are partitioned across nodes by a stable partition function over sat_id.

- Each node hosts no more than the configured max_agents_per_node satellite agents, together with local manager shards and optionally a node-local physics worker. max_agents_per_node is mandatory benchmark metadata and shall be selected from Phase 0 measurement; it must not remain an unquantified “bounded” statement. Co-location of tightly coupled cluster members is preferred but not mandatory.

- No single node or process shall own global mutable state for all satellites. Global summaries are aggregated hierarchically or through partitioned stream processing.

- Long-running calculations shall not block ordinary Erlang schedulers. Native-code or external propagation work shall run through an appropriate port/service or a carefully isolated NIF strategy.

- Cross-node calls shall be asynchronous for normal operation. Synchronous RPC may be used for bounded administrative queries, never for a one-to-many global control loop.

## 5.4 Scaling and partitioning model

The design shall support horizontal partitioning by satellite ID and manager responsibility. max_agents_per_node, managers per node, manager worker/shard capacity, manager fan-out and cluster membership are versioned configuration values. Manager shards shall be sized from measurements rather than fixed assumptions. Every benchmark shall record placement, ownership epoch, node assignment, configured node cap and the derived logical topology.

# 6. Roles and component responsibilities

**Table 9. Component responsibilities and boundaries**

| **Component**                            | **Owns / maintains**                                                                                                                                       | **Must not become responsible for**                                                                |
|------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------|
| **Satellite eagent**                     | One satellite’s authoritative operational state, alerts, procedure references, state version and local decisions.                                          | Global constellation state, all-neighbour lists, all historical telemetry, full orbital catalogue. |
| **Cluster Manager**                      | Bounded member set, formation objective, aggregate status, active coordination episode and command acknowledgements.                                       | High-fidelity physics propagation for all satellites or unlimited telemetry history.               |
| **Plane Manager**                        | Cluster inventory, plane-level goals, aggregate health, capacity and escalations.                                                                          | Direct high-frequency control of every satellite.                                                  |
| **Shell Manager**                        | Plane inventory, shell-level targets and shell-wide health/risk summaries.                                                                                 | Per-satellite synchronous polling.                                                                 |
| **Constellation Orchestrator**           | Experiment lifecycle, global goals, shell summaries, population target and run metadata.                                                                   | One-to-one control loop with every satellite.                                                      |
| **Simulation Clock**                     | Simulation epoch, rate, deterministic event ordering, pause/resume and scenario-time triggers.                                                             | Owning satellite state.                                                                            |
| **Orbital / Spacecraft Physics Service** | Versioned physics model configuration and calculations for requested time windows.                                                                         | Mutating eagent state without an agent-accepted result.                                            |
| **Conjunction Screening Service**        | Candidate encounter index, screening jobs, risk records and close-approach events.                                                                         | Being the final authority to execute a manoeuvre.                                                  |
| **Safety Validator**                     | Versioned policy bundle, deterministic validation outcomes and command decision records; implemented as a stateless worker pool partitioned by cluster_id. | Learning, changing policy during a run without a version transition, or executing a manoeuvre.     |
| **Telemetry / Event Store**              | Append-only scenario events, selected snapshots, metrics and replay metadata.                                                                              | Being the authoritative live owner of satellite state.                                             |

# 7. Functional requirements

The following requirements define the minimum externally observable behaviour. Verification methods are: T = test, I = inspection, A = analysis, D = demonstration.

## 7.1 Experiment lifecycle and population management

**Table 10. Experiment lifecycle requirements**

| **ID**      | **Requirement (shall statement)**                                                                                    | **Priority** | **Verification** |
|-------------|----------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **SYS-001** | The system shall create an experiment run from a versioned scenario configuration and record a unique run_id.        | P0           | T                |
| **SYS-002** | The system shall support starting, pausing, resuming, stopping and safely terminating an experiment.                 | P0           | T                |
| **SYS-003** | The system shall provision and retire satellite agents up to a configured target population.                         | P0           | T                |
| **SYS-004** | The system shall create manager membership and partition assignments for every active satellite.                     | P0           | T                |
| **SYS-005** | The system shall expose the population counts by lifecycle state, shell, plane, cluster and node.                    | P0           | T                |
| **SYS-006** | The system shall allow a scenario to define deterministic initial satellite IDs, state, random seed and start epoch. | P0           | T                |
| **SYS-007** | The system shall record build, configuration, model, data-set and procedure versions for every run.                  | P0           | I/T              |

## 7.2 Satellite state, monitoring and autonomy

**Table 11. Satellite agent requirements**

| **ID**      | **Requirement (shall statement)**                                                                                       | **Priority** | **Verification** |
|-------------|-------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **SAT-001** | Each satellite eagent shall own one unique sat_id and one authoritative state_version.                                  | P0           | T                |
| **SAT-002** | Each agent shall maintain the current orbital state, propulsion state, power state, thermal state and health state.     | P0           | T                |
| **SAT-003** | Each agent shall know its current shell_id, plane_id, cluster_id and manager route.                                     | P0           | T                |
| **SAT-004** | Each agent shall evaluate configured health metrics and raise an alert when a threshold or rule is violated.            | P0           | T                |
| **SAT-005** | Each agent shall report alert severity, diagnostic context, first_seen, last_seen and lifecycle status.                 | P0           | T                |
| **SAT-006** | Each agent shall accept commands only when the target state_version, command expiry and safety preconditions are valid. | P0           | T                |
| **SAT-007** | Each agent shall record command outcome and resulting state_version.                                                    | P0           | T                |
| **SAT-008** | Each agent shall execute a bounded set of learned procedures and report procedure version and outcome statistics.       | P1           | T                |
| **SAT-009** | Each agent shall be able to request bounded information from its cluster manager or an explicitly configured neighbour. | P1           | T                |
| **SAT-010** | An agent with invalid or stale critical state shall enter safe_hold and reject non-essential manoeuvre commands.        | P0           | T                |

## 7.3 Hierarchical control

**Table 12. Hierarchy requirements**

| **ID**      | **Requirement (shall statement)**                                                                                          | **Priority** | **Verification** |
|-------------|----------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **HIE-001** | The hierarchy shall implement Constellation → Shell → Plane → Cluster → Satellite command decomposition.                   | P0           | T                |
| **HIE-002** | Each manager shall maintain a bounded child set and aggregated summaries only; it shall not maintain full child histories. | P0           | I/T              |
| **HIE-003** | Managers shall aggregate health, resource and alert summaries from child components.                                       | P0           | T                |
| **HIE-004** | Managers shall propagate goals downward and status/escalations upward using asynchronous messages.                         | P0           | T                |
| **HIE-005** | Managers shall enforce configurable fan-out rate limits and back-pressure.                                                 | P0           | T                |
| **HIE-006** | A manager restart shall restore its membership and active goals from a checkpoint or its parent/children.                  | P1           | T                |
| **HIE-007** | The top-level orchestrator shall not synchronously poll every satellite during normal operation.                           | P0           | A/T              |

## 7.4 Simulation and physics

**Table 13. Simulation and physics requirements**

| **ID**      | **Requirement (shall statement)**                                                                               | **Priority** | **Verification** |
|-------------|-----------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **SIM-001** | The system shall support real-time, accelerated and event-driven simulation modes.                              | P0           | T                |
| **SIM-002** | The system shall distinguish simulation time from wall-clock time in all telemetry and event records.           | P0           | T                |
| **SIM-003** | The initial orbit model shall support deterministic two-body propagation or a documented simplified equivalent. | P0           | T                |
| **SIM-004** | The initial propulsion model shall support finite-duration low-thrust manoeuvres with mass-flow accounting.     | P0           | T                |
| **SIM-005** | The spacecraft power model shall account for configured solar generation, payload load and propulsion load.     | P1           | T                |
| **SIM-006** | The thermal model shall support a parameterized simplified thermal state and configurable alert thresholds.     | P1           | T                |
| **SIM-007** | Physics services shall return model version, input state version, result epoch and computation status.          | P0           | T                |
| **SIM-008** | Physics calculation results shall be committed to agent state only after validation by the owning agent.        | P0           | T                |
| **SIM-009** | The simulator shall support deterministic sensor noise and deterministic fault injection based on the run seed. | P1           | T                |
| **SIM-010** | The physics interface shall allow later replacement with a higher-fidelity propagation implementation.          | P1           | I/T              |

## 7.5 Conjunction screening and avoidance

**Table 14. Conjunction screening requirements**

| **ID**      | **Requirement (shall statement)**                                                                                                            | **Priority** | **Verification** |
|-------------|----------------------------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **CON-001** | The system shall maintain an ephemeris window or equivalent prediction input for each active satellite.                                      | P0           | T                |
| **CON-002** | The screening service shall use broad-phase filtering before detailed candidate-pair calculations.                                           | P0           | A/T              |
| **CON-003** | The screening service shall support candidate objects outside the simulated population.                                             | P1           | T                |
| **CON-004** | A conjunction event shall include the two object IDs, screening window, predicted closest-approach time, miss distance and model provenance. | P1           | T                |
| **CON-005** | The service shall notify only the relevant managers and affected agents, not broadcast every event globally.                                 | P0           | T                |
| **CON-006** | The system shall support a coordinated avoidance workflow, post-manoeuvre re-screen and formation re-acquisition.                            | P1           | D                |
| **CON-007** | The system shall preserve screening results and manoeuvre outcomes for experiment reporting.                                                 | P1           | T                |

## 7.6 Safety, command and learning governance

**Table 15. Safety and learning requirements**

| **ID**       | **Requirement (shall statement)**                                                                                                | **Priority** | **Verification** |
|--------------|----------------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **SAFE-001** | Every simulated propulsion or orbit-changing command shall pass through a deterministic Safety Validator.                        | P0           | T                |
| **SAFE-002** | The validator shall check command expiry, state version, manoeuvre bounds, available propellant, power and thermal constraints.  | P0           | T                |
| **SAFE-003** | The validator shall reject malformed, stale, duplicate or out-of-policy commands with a machine-readable reason.                 | P0           | T                |
| **SAFE-004** | The validator shall apply a configurable minimum-separation policy when conjunction data are available.                          | P1           | T                |
| **SAFE-005** | Learned procedures shall not bypass the Safety Validator.                                                                        | P0           | I/T              |
| **SAFE-006** | Every accepted or rejected command shall have an auditable decision record.                                                      | P0           | T                |
| **LRN-001**  | A learned procedure shall have an identifier, version, trigger, preconditions, allowed actions, constraints and outcome metrics. | P1           | I/T              |
| **LRN-002**  | Procedure promotion shall require configured evidence of successful execution and no safety-rule violation.                      | P1           | T                |
| **LRN-003**  | Procedure rollout shall support canary, rollback and disable controls.                                                           | P1           | T                |

## 7.7 Data, observability and recovery

**Table 16. Observability and recovery requirements**

| **ID**      | **Requirement (shall statement)**                                                                           | **Priority** | **Verification** |
|-------------|-------------------------------------------------------------------------------------------------------------|--------------|------------------|
| **OBS-001** | The system shall expose per-node, per-manager, per-agent and per-run operational metrics.                   | P0           | T                |
| **OBS-002** | Telemetry collection shall be rate-limited, sampled or aggregated to avoid becoming the dominant workload.  | P0           | T                |
| **OBS-003** | The system shall support agent snapshots and deterministic scenario replay.                                 | P1           | T                |
| **OBS-004** | The system shall expose mailbox length, process memory, reductions and scheduler utilization.               | P0           | T                |
| **REC-001** | Individual agent failure shall not cascade to unrelated agents.                                             | P0           | T                |
| **REC-002** | A recovered agent shall restore the latest valid snapshot and replay later durable events where applicable. | P1           | T                |
| **REC-003** | Manager failover shall restore or reconstruct membership and outstanding goal state.                        | P1           | T                |
| **REC-004** | Node loss shall produce a measurable recovery event and a report of affected and restored agents.           | P1           | T                |

## 7.8 Capacity, determinism and distributed recovery

The following requirements close the principal review gaps for deterministic execution, bounded resident state, scalable validation, ownership recovery and the stretch-scale objectives.

**Table 17. Capacity, determinism and recovery requirements**

| **ID**   | **Requirement (shall statement)**                                                                                                                                                                                                  | **Priority** | **Verification** |
|----------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| CLK-001  | Each run shall have exactly one active simulation-time authority. Clock ownership shall be protected by a lease and monotonically increasing clock_epoch; checkpoint and event-watermark state shall be recoverable after failure. | P0           | T/I              |
| CLK-002  | Events shall be ordered by (sim_time_ns, priority, source_partition_id, event_id); dependent cross-partition state changes shall wait for watermarks and an explicit barrier covering all participating partitions.                | P0           | T                |
| DET-001  | A replay of the same build/runtime, architecture, scenario, input data, seed, model versions and event log shall reproduce partition-local control metadata exactly and numeric state within the tolerances in §23.2.              | P0           | T                |
| SAT-011  | The serialized hot operational state for each satellite agent shall not exceed the configured max_agent_state_bytes; historical samples, large ephemerides, full diagnostics and training artefacts shall remain external.         | P0           | T/I              |
| HIE-008  | Every node shall enforce a configured max_agents_per_node and bounded manager-worker capacity; the actual values and logical topology shall be recorded for each benchmark.                                                        | P0           | T/I              |
| HIE-009  | On manager loss or reassignment, the system shall increment the relevant ownership/membership epoch, fence the prior owner and reject commands from obsolete epochs.                                                               | P1           | T                |
| SAFE-007 | The Safety Validator shall be a stateless, replicated worker pool partitioned by cluster_id, use versioned deterministic policies and report queue-wait and processing latency.                                                    | P0           | T/A              |
| SAFE-008 | Deferred validation work shall be bounded by configured per-shard count, age and timeout limits; expired or overflowed requests shall terminate with an explicit result and escalation, never remain pending indefinitely.         | P0           | T                |
| REC-005  | The system shall support migration of a satellite agent between Erlang nodes while preserving sat_id, state_version, manager_epoch, pending durable commands, learned-procedure references and ownership fencing.                  | P2           | T                |
| REC-006  | The system shall recover the simulation clock and event-ordering authority after failure without allowing split-brain time advancement or duplicate committed events.                                                              | P0           | T                |
| REC-007  | Load or failure in one shell/plane partition shall not prevent unrelated partitions from meeting their configured control-cycle objectives; overload shall be isolated, bounded and observable.                                    | P1           | T                |
| SCL-001  | The system shall provide a reproducible 500,000-agent stretch benchmark with declared active workload, topology, hardware, duration and measured resource profile.                                                                 | P2           | D/T              |
| SCL-002  | The system shall provide an attempt/report for a 1,000,000-logical-agent stretch benchmark; the report shall distinguish provisioned, active, command-eligible and workload-active agents.                                         | P2           | D/T              |
| OBS-005  | Telemetry and observability overhead shall be measured against an otherwise identical baseline; proposed ceilings are 5% CPU, 5% network bytes and 5% storage-write throughput.                                                    | P1           | T/A              |

# 8. Satellite agent specification

## 8.1 Responsibilities

- Own the live state and state_version for exactly one satellite.

- Convert incoming manager goals into local evaluations and safe action proposals.

- Monitor state for drift, equipment faults, power/thermal excursions and command execution failures.

- Execute learned procedures within declared preconditions and safety constraints.

- Publish concise status summaries and structured alerts; do not publish entire histories in routine status messages.

- Consult a bounded list of neighbours or its cluster manager when the diagnosis requires cross-satellite context.

- Persist or checkpoint only the minimal state required for recovery; keep bulky timeseries and event history in external stores.

## 8.2 Lifecycle state machine

## 7.9 Model use, human oversight and external interfaces

eagent's owner agents call a language model for analysis and learn procedures so that routine work runs without one. At this scale model capacity is a scarce, shared resource: a DGX Spark serves a few model requests per second, while an anomaly burst of 1% of 1,000,000 satellites is 10,000 potential requests. People also remain responsible for what the agents learn. These requirements bound both.

**Table 18. Model use, human oversight and interface requirements**

| **ID** | **Requirement (shall statement)** | **Priority** | **Verification** |
|----------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------|------------------|
| MOD-001 | Every decision that may use a language model shall have a deterministic no-model path, used when the model budget is exhausted, the model is unavailable or the decision deadline would be missed; the path taken shall be recorded. | P0 | T |
| MOD-002 | Model calls shall be limited by a configured budget per hierarchy level (calls per simulated minute and concurrent calls), queued with deadlines; a request that cannot be served in time shall take the no-model path and be counted. | P1 | T |
| MOD-003 | An incident affecting several satellites of one cluster shall be analysed once, by or for the cluster manager, not once per satellite. | P1 | T |
| DET-002 | Every model answer used in a run shall be recorded in the event log with the model ID and version and a hash of the request. Replay shall use the recorded answers and shall never call a model. | P0 | T |
| HUM-001 | Each shell (configurably, each plane) shall have a named responsible owner. Promotion of a procedure version from CANARY to ACTIVE, and any change that widens a Safety Validator policy, shall require an approval record from that owner. Automated benchmarks may use scenario-scripted approvals, recorded as such. | P1 | T/I |
| HUM-002 | Escalations to a responsible owner shall be deduplicated and aggregated in a bounded queue. The simulation shall never wait for a human response (§23.3). | P1 | T |
| VIS-001 | The system shall expose an authenticated, read-only API for metrics, aggregates and events, sufficient for an external visualization tenant. Visualization code is not part of this system. | P2 | T |

**Table 19. Satellite agent lifecycle states**

| **State**        | **Meaning**                                                                                   | **Allowed transitions**                      |
|------------------|-----------------------------------------------------------------------------------------------|----------------------------------------------|
| **provisioned**  | Identity and configuration created; no active control loop.                                   | initializing, retiring                       |
| **initializing** | Initial state loaded, memberships confirmed and dependencies checked.                         | active, degraded, failed                     |
| **active**       | Agent is healthy and may process ordinary commands.                                           | degraded, safe_hold, retiring, failed        |
| **degraded**     | Non-critical fault or missing dependency; restricted operation.                               | active, safe_hold, retiring, failed          |
| **safe_hold**    | Critical state invalid or safety condition violated; no non-essential manoeuvres.             | active after validation, retiring, failed    |
| **retiring**     | Agent is being removed from the scenario; outstanding commands are drained or cancelled.      | disposed, failed                             |
| **disposed**     | Terminal state; retained only for experiment history.                                         | none                                         |
| **failed**       | Agent process terminated unexpectedly; supervisor recovery may create a replacement instance. | initializing after recovery, terminal failed |

## 8.3 Agent command handling sequence

1.  Receive command envelope and validate schema, target, deadline and idempotency key.

2.  Check expected state_version and command preconditions. Reject stale commands rather than applying them to a newer state silently.

3.  If the action changes orbit, propulsion or power, submit the proposed action to the Safety Validator.

4.  On approval, request the relevant physics calculation or simulation action.

5.  Validate returned model version, state version and result epoch; commit the result atomically as the next state_version.

6.  Emit a command outcome and updated concise telemetry summary. Record a durable event for state-changing commands.

7.  If the result is outside expected bounds, enter degraded or safe_hold and raise an alert.

## 8.4 Agent state residency

The agent process shall hold only hot operational state (P0 requirement): identifiers, current state, a small bounded alert set, current objective, a bounded neighbour reference list and references/metadata for learned procedures. The proposed initial cap is max_agent_state_bytes = 8,192 bytes for the canonical serialized hot-state payload; this is not a cap on total BEAM process memory. Runtime process memory, heap/stack, monitors, timers, subscriptions and proportional shared overhead shall be measured separately in Phase 0. Proposed defaults are max_neighbours = 12 and max_active_alerts = 8. Historical samples, full diagnostic traces, large ephemeris segments and procedure training data shall be stored outside the resident process state. When a list is full, the agent shall preserve highest-severity alerts, archive overflow to the event store and emit a truncation/overflow metric; it shall not silently discard a safety-critical alert.

## 8.5 Local decision boundaries

The agent may decide when to evaluate a goal, which eligible learned procedure to propose, whether to request additional information, and whether to escalate. It may not independently relax deterministic safety limits, invent missing physical parameters, or treat a manager command as proof that an unsafe manoeuvre is permitted.

# 9. Hierarchical orchestration specification

## 9.1 Cluster Manager

The Cluster Manager is the lowest coordination level above the satellite agents. Initial scenarios use a configurable default group size of 10 satellites, reflecting the starting concept; this is an experiment default, not a confirmed Starmind design fact. The manager owns the target formation definition, member IDs, aggregate state, outstanding commands and acknowledgement status.

- Maintain a bounded membership set and member heartbeat status.

- Compute or receive relative-position errors in a declared local orbital frame.

- Decompose a formation or station-keeping objective into per-satellite target offsets or bounded actions.

- Coordinate collision-avoidance proposals for affected members and request re-formation after the manoeuvre.

- Escalate when formation error, propellant imbalance, missing members or safety restrictions exceed configured limits.

- Publish aggregate health and resource summaries upward at a configurable cadence.

## 9.2 Plane Manager

The Plane Manager tracks its clusters, distributes plane-level goals, coordinates cluster reconfiguration and identifies trends across clusters. It shall not continuously poll each satellite. It should consume cluster summaries and request detailed data only for an active incident.

## 9.3 Shell Manager

The Shell Manager owns the inventory and high-level objectives for one orbital shell. It coordinates plane managers, shell-level capacity, deployment distribution and shell-wide health summaries. Cross-shell interactions are escalated through the Constellation Orchestrator or conjunction service where appropriate.

## 9.4 Constellation Orchestrator

The top-level orchestrator controls experiment lifecycle and issues goals such as target population, shell distribution, simulated workload profiles and scenario events. It maintains a coarse global view: active population, health counts, severe alerts, resource aggregates, major conjunction events and node availability.

## 9.5 Manager scaling rules

- Manager fan-out, child count, refresh cadence and message rate shall be configurable and measured.

- Managers shall publish aggregates rather than relay every child event by default.

- Large manager partitions shall be split into shards by stable child-ID ranges or a deterministic partition strategy.

- Membership changes shall be versioned. For manager-to-satellite control messages, source_epoch shall equal the satellite’s persisted manager_epoch; the satellite shall reject an obsolete epoch. For other manager-to-manager messages, source_epoch shall be checked against the sender’s registered ownership/lease epoch.

- Manager-to-child delivery shall use idempotent command IDs and bounded retry policies.

# 10. Simulation, time and physics specification

## 10.1 Simulation modes

**Table 20. Simulation modes**

| **Mode**         | **Behaviour**                                                                                                    | **Primary use**                                              |
|------------------|------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------|
| **Real-time**    | Simulation time advances at a target wall-clock rate; deadlines and missed cycles are measured.                  | Operational responsiveness and real-time control-loop tests. |
| **Accelerated**  | Simulation time advances faster than wall time; the clock controls the acceleration ratio.                       | Long-duration orbit, fuel and health scenarios.              |
| **Event-driven** | The clock advances to the next scheduled event or event horizon; inactive agents do not need a per-tick message. | Large-population scalability and sparse event workloads.     |

## 10.2 Time model

- Every run shall have a reference epoch expressed in UTC and an internal monotonic simulation-time counter expressed only as integer nanoseconds (sim_time_ns) from the reference epoch. Floating-point seconds may be used for numerical integration inside an isolated physics adapter, but the canonical event clock, wire protocol, checkpoints and persisted timestamps shall use integer nanoseconds.

- Wall-clock timestamps and simulation timestamps shall be separate fields; no component shall infer one from the other.

- The clock shall support pause, resume, controlled step, rate changes at defined boundaries and deterministic event ordering.

- Events scheduled for the same simulation instant shall be ordered by a stable key: (sim_time_ns, priority, source_partition_id, event_id). Lower numeric priority values are processed first. Arrival order and wall-clock receive time shall never be tie-breakers. Cross-partition events shall use watermarks and explicit barriers for the participating partitions before dependent state is committed; this avoids requiring a global barrier for unrelated partitions.

- Time advancement shall be multi-rate. Physics integration, health checks, manager summaries and telemetry publication may run at different configured cadences.

## 10.3 Initial orbital dynamics model

Phase 0 shall implement a deterministic two-body Keplerian propagator or a documented equivalent that is sufficient to move satellites consistently through scenario time. Cartesian inertial state is the authoritative live representation; classical orbital elements are derived for reporting and scenario generation. The initial model shall declare the central-body parameter, coordinate frame, epoch and numerical conventions.

Phase 1 may add J2 perturbation and a configurable simplified drag model. High-fidelity options such as higher-order gravity harmonics, detailed atmosphere, solar radiation pressure, Sun/Moon third-body effects, attitude-dependent forces and covariance propagation are later capabilities. An adapter may connect to an established library such as Orekit, which supports numerical propagation with configurable force models \[3\].

## 10.4 Frames and units

**Table 21. Canonical units and representations**

| **Quantity**                 | **Canonical representation**                                                                               |
|------------------------------|------------------------------------------------------------------------------------------------------------|
| **Position**                 | Metres in a declared Earth-centred inertial frame. Frame name and epoch must travel with the state.        |
| **Velocity**                 | Metres per second in the same inertial frame.                                                              |
| **Relative formation state** | Relative position and velocity in a declared RTN/LVLH-like local orbital frame, with transform provenance. |
| **Angles**                   | Radians internally; degrees only at configuration and display boundaries where explicitly labelled.        |
| **Mass / propellant**        | Kilograms.                                                                                                 |
| **Thrust / force**           | Newtons; low-thrust units may be displayed in mN.                                                          |
| **Power / energy**           | Watts and watt-hours or joules; units must be explicit.                                                    |
| **Temperature**              | Kelvin internally; Celsius may be used in dashboards if labelled.                                          |
| **Time**                     | SI seconds from simulation epoch; UTC for human-readable absolute timestamps.                              |
| Specific impulse             | Seconds (s); canonical field suffix \_s.                                                                   |
| Mass flow                    | Kilograms per second (kg/s).                                                                               |
| Delta-v                      | Metres per second (m/s); canonical field suffix \_mps.                                                     |
| Standard gravity g0          | 9.80665 m/s^2 for the simplified equation convention.                                                      |

## 10.5 Electric propulsion model

The generic propulsion model shall be configured with nominal thrust T (N), specific impulse Isp (s), efficiency η (dimensionless), maximum electrical power (W), duty cycle, propellant mass (kg), thruster health and allowable operating envelope. For a simplified idealized model, mass flow is m_dot = T / (Isp × g0), with m_dot in kg/s and g0 = 9.80665 m/s^2; thrust acceleration is a = T / m. If electrical power is estimated from kinetic jet power, P_elec ≈ T × Isp × g0 / (2 × η), in watts. This is an approximation, must be labelled as such and must be replaceable by a device-specific performance map. The model shall account for thrust direction, finite burn duration, throttle and power availability.

**Table 22. Specification note**

| **Parameter discipline: Do not hard-code a reference-constellation thrust level, Isp, propellant, thruster count or power allocation. Supply generic sample values through the scenario profile and label them synthetic.** |
|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|

## 10.6 Power and thermal model

- Power state shall represent solar generation, eclipse/illumination factor, battery energy, payload/compute load, housekeeping load and propulsion load.

- The power allocator shall prevent a commanded propulsion action from consuming more power than the configured available margin.

- Thermal state shall include at least a simplified temperature state per major subsystem or a configured aggregate thermal state.

- Thermal evolution may initially use a first-order lumped model with configured heat capacity, heat input and heat rejection coefficients.

- Power and thermal model coefficients shall be scenario parameters, not inferred from public authorization data.

## 10.7 Multi-rate execution

**Table 23. Multi-rate execution cadences**

| **Activity**               | **Suggested initial cadence**                        | **Scaling note**                                                                              |
|----------------------------|------------------------------------------------------|-----------------------------------------------------------------------------------------------|
| **Orbit propagation**      | 1-60 simulation seconds, configurable                | Use batched or partition-local advancement; do not broadcast every micro-step to every agent. |
| **Propulsion integration** | Only during active burns or relevant control windows | Integrate finite burns; update propellant and power with the same model version.              |
| **Health evaluation**      | 1-60 simulation seconds or event-triggered           | Prioritize threshold crossings and state transitions over redundant polling.                  |
| **Manager aggregation**    | 5-60 simulation seconds, configurable                | Aggregate deltas and summaries; avoid full member snapshots each cycle.                       |
| **Telemetry export**       | 10-60 simulation seconds or sampled event stream     | Independent sampling rate; telemetry must not dominate the workload.                          |

## 10.8 Physics service contract

A physics request shall identify the satellite, input state_version, model ID and version, start and target simulation epochs, active manoeuvre definition and scenario seed. A result shall include the predicted state delta, consumed propellant, energy/thermal effects, computation status, numerical diagnostics and the input version it was based on. A result based on a stale input version shall be rejected or recalculated.

# 11. Conjunction screening and collision-avoidance workflow

## 11.1 Purpose

The conjunction service identifies potentially close approaches among simulated satellites and optional external objects. Its scalability design is essential: a naive all-pairs algorithm for one million objects would require roughly 5 × 10^11 unique pair comparisons per screening epoch. The service shall therefore filter aggressively before expensive calculations.

## 11.2 Screening pipeline

1.  Ingest versioned ephemeris segments or state windows from physics partitions.

2.  Apply broad-phase filtering using configurable time buckets, orbital shell/plane metadata, spatial cells, altitude bands or other conservative candidate filters.

3. Build a bounded candidate-pair list. Deduplicate pairs across partitions using stable object-pair keys and screening-window IDs.

4. Run narrow-phase relative trajectory calculations only for candidate pairs.

5. Calculate time of closest approach, miss distance and available uncertainty metrics. Collision probability may be added when covariance and a validated method are available.

6. Classify events using scenario-configured thresholds and publish only to affected cluster/plane managers.

7. After an avoidance manoeuvre, re-screen affected objects and record whether risk was reduced, unresolved or increased.

## 11.3 Data requirements

**Table 24. Conjunction event schema**

| **Field**                 | **Description**                                                                                                                                                                                                                               |
|---------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **event_id**              | Unique conjunction event identifier.                                                                                                                                                                                                          |
| **object_a / object_b**   | Stable object identifiers; one may refer to an external object.                                                                                                                                                                               |
| **screening_window**      | Start and end simulation epochs.                                                                                                                                                                                                              |
| **tca**                   | Predicted time of closest approach.                                                                                                                                                                                                           |
| **miss_distance_m**       | Predicted separation at TCA, with declared frame/convention.                                                                                                                                                                                  |
| **relative_velocity_mps** | Relative velocity at TCA.                                                                                                                                                                                                                     |
| **uncertainty**           | Optional covariance/uncertainty summary with model provenance.                                                                                                                                                                                |
| **risk_class**            | Scenario-configured category; thresholds are not universal constants.                                                                                                                                                                         |
| **model_version**         | Propagator/screening algorithm version and input state versions.                                                                                                                                                                              |
| **response_status**       | Authoritative lifecycle enumeration: detected, notified, assessed, action_proposed, safety_validated, executed, re_screened, closed or escalated. Do not substitute “approved” for safety_validated; validation decision is a separate field. |

## 11.4 Avoidance scenario lifecycle

```text
DETECTED → NOTIFIED → ASSESSED → ACTION_PROPOSED → SAFETY_VALIDATED (response_status = safety_validated)
→ EXECUTED → RE_SCREENED → CLOSED
└──────────────→ ESCALATED / UNRESOLVED
```

The response_status field is authoritative and uses the nine-value enumeration in §11.3. The Safety Validator decision (approved, rejected, deferred or safe_hold) is a separate validation_decision field. This workflow is a simulation pattern, not a claim about any operator’s real collision-avoidance procedure. In early phases, conjunction warnings may be injected deterministically to exercise agent and manager behaviour.

# 12. Safety validation and command governance

## 12.1 Safety Validator: the mandatory command gate

Every command that changes orbit, thrust, power routing or other safety-relevant simulated state shall pass through the Safety Validator service. Learned procedures and manager-issued goals may propose actions but shall not bypass the validator. The logical service shall be implemented as stateless, independently scalable workers partitioned by cluster_id; policy version and input state version are explicit in every decision.

## 12.2 Validation checks

- Schema and command-type validation.

- Command expiration and simulation-time validity.

- Expected state_version and manager membership epoch.

- Manoeuvre magnitude, duration, direction and rate constraints.

- Propellant inventory and minimum reserve.

- Power availability, battery margin and thermal operating envelope.

- Collision-risk constraints where a current screening result exists.

- Conflicting or overlapping commands already active for the satellite.

- Idempotency and duplicate-command detection.

## 12.3 Safety outcomes

**Table 25. Safety Validator outcomes**

| **Outcome**   | **Meaning**                                                                                                         | **Agent behaviour**                                                                                                                                                                                                                                                          |
|---------------|---------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **APPROVED**  | All checks pass.                                                                                                    | Execute through physics service and report outcome.                                                                                                                                                                                                                          |
| **REJECTED**  | One or more deterministic checks fail.                                                                              | Do not execute; return reason codes and retain audit record.                                                                                                                                                                                                                 |
| **DEFERRED**  | Required data are stale or unavailable; validation is queued only within configured per-shard count and age limits. | Do not execute. Retry when prerequisites arrive; if the request expires or queue limits are reached, return a terminal expired/rejected result with reason codes and escalate. Human review is optional supervisory workflow, never a dependency for normal system progress. |
| **CANCELLED** | A command was superseded or expired.                                                                                | Do not execute; mark terminal status.                                                                                                                                                                                                                                        |
| **SAFE_HOLD** | The state is uncertain or a critical limit has been crossed.                                                        | Block non-essential actions and escalate.                                                                                                                                                                                                                                    |

## 12.4 Non-bypass rule

**Table 26. Mandatory Safety Validator invariant**

| **Invariant SAFE-INV-01: No code path, manager, learned procedure, model-generated recommendation or replay tool may cause a simulated propulsion command to bypass the deterministic Safety Validator.** |
|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|

# 13. Data model and state ownership

## 13.1 Ownership rules

- The satellite eagent is the sole logical owner of its current operational state.

- The physics service is a pure calculation component from the agent’s perspective: it receives a versioned input and returns a versioned result.

- Managers own hierarchy metadata and goal state, not a duplicate copy of every child’s full state.

- Telemetry and event stores own historical records and snapshots, not the live in-memory control state.

- All state updates are versioned. A write based on an older version shall be rejected, retried or explicitly reconciled.

## 13.2 Satellite state groups

**Table 27. Satellite state groups and residency**

| **Group**            | **Required fields (minimum)**                                                                     | **Notes**                                                                                                            |
|----------------------|---------------------------------------------------------------------------------------------------|----------------------------------------------------------------------------------------------------------------------|
| **Identity**         | sat_id, shell_id, plane_id, cluster_id, lifecycle_state, state_version                            | Identifiers are stable for the lifetime of a scenario entity.                                                        |
| **Orbit**            | epoch, frame_id, position_m\[3\], velocity_mps\[3\], mass_kg, derived_elements                    | Cartesian inertial state is authoritative; elements are derived.                                                     |
| **Propulsion**       | model_id, propellant_kg, thrust_N, Isp_s, efficiency, duty_state, health, active_burn             | All physical parameters are explicit and versioned.                                                                  |
| **Power**            | solar_generation_W, battery_Wh, payload_load_W, housekeeping_W, propulsion_load_W                 | Use configurable synthetic values until actual spacecraft data are available.                                        |
| **Thermal**          | subsystem_temperatures_K, thermal_status, model_version                                           | May be simplified initially.                                                                                         |
| **Formation**        | target_offset_rtn_m, relative_state, neighbour_ids (maximum 12 by proposed default)               | Do not store an unbounded constellation-wide neighbour list; retain only configured local neighbours and references. |
| **Health**           | health_status, active_alert_ids (maximum 8 by proposed default), last_health_eval                 | Detailed alert history goes to the event store; overflow must be archived and counted, never silently lost.          |
| **Autonomy**         | procedure_refs, procedure_versions, last_outcome, confidence/quality metrics                      | Store references and compact counters, not large models or transcripts.                                              |
| **Control metadata** | manager_epoch, last_command_id, last_command_result, last_update_sim_time_ns, last_update_wall_ms | Simulation and wall time remain separate; no cross-derivation is permitted.                                          |

## 13.3 History and persistence

Historical timeseries shall be stored outside the agent process. The recommended persistence pattern is append-only events for state-changing operations plus periodic compact snapshots. Snapshot interval shall be configurable and selected from measured restart/replay costs. Data retention is a scenario setting; raw high-frequency telemetry should be sampled or downsampled where exact event preservation is not required.

## 13.4 Data units, schema versioning and validation

- Every numeric field shall declare its unit in schema documentation. Canonical field suffixes are lowercase (for example position_m, velocity_mps, thrust_limit_n, solar_generation_w, temperatures_k and isp_s); Appendix A spellings are authoritative for generated bindings.

- Serialized messages and snapshots shall carry schema_version. Readers shall reject unsupported major versions and support compatible minor versions.

- Use binary-efficient representations for repeated numeric arrays and identifiers where profiling justifies them. Avoid copying large maps/lists between processes.

- A schema migration shall be tested against snapshots and event streams from at least the previous supported version.

# 14. Messaging and interface contracts

## 14.1 Message design principles

- Messages are asynchronous by default; avoid gen_server:call fan-out loops and unbounded synchronous chains.

- Every command is addressed to a specific target or bounded manager group. Global goals are decomposed hierarchically.

- Commands are idempotent by command_id/idempotency_key. Repeated delivery shall not repeat the physical effect.

- Every command has a deadline or expiry epoch and an expected state_version where it changes state.

- Critical command and safety events have higher priority than routine telemetry. Telemetry can be sampled or coalesced.

- Back-pressure is explicit: publishers must slow down, batch or drop only telemetry classes configured as lossy.

## 14.2 Standard message envelope

```erlang
MessageEnvelope = #{
    schema_version => 1,
    message_id => binary(),
    event_id => binary(),
    correlation_id => binary(),
    causation_id => binary() | undefined,
    idempotency_key => binary() | undefined,
    message_type => atom() | binary(),
    source_id => binary(),
    target_id => binary(),
    source_partition_id => binary(),
    source_epoch => non_neg_integer(),
    expected_state_version => non_neg_integer() | undefined,
    priority => non_neg_integer(), %% lower value = higher priority
    sim_time_ns => non_neg_integer(),
    deadline_sim_time_ns => non_neg_integer() | undefined,
    sequence => non_neg_integer(),
    trace_id => binary() | undefined,
    payload => map()
}.
```

Epoch rule: for a manager-to-satellite control message, source_epoch MUST equal the satellite’s persisted manager_epoch. An obsolete epoch is rejected before command evaluation. For manager-to-manager messages, source_epoch is validated against the sender’s registered ownership/lease epoch. Priority is an integer rank with lower values processed first; message arrival time is never an ordering key.

## 14.3 Core message types

**Table 28. Core message contracts and directions**

| **Message**                    | **Direction**                              | **Purpose**                                                                                                                                                                                  |
|--------------------------------|--------------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **SetGoal**                    | Parent → child manager / agent             | Assign formation, station-keeping, workload or deployment objective.                                                                                                                         |
| **ExecuteAction**              | Manager / agent → Safety Validator         | Propose a specific manoeuvre or state-changing action.                                                                                                                                       |
| **ValidationResult**           | Safety Validator → requester               | Return validation_decision (approved, rejected, deferred or safe_hold), reason codes, policy version, queue wait and processing latency. The service is stateless and sharded by cluster_id. |
| **PhysicsAdvance**             | Agent / partition worker → physics service | Request deterministic state advancement to a target simulation epoch.                                                                                                                        |
| **PhysicsResult**              | Physics service → agent / partition worker | Return proposed state delta, resource consumption and diagnostics.                                                                                                                           |
| **TelemetrySummary**           | Agent → Cluster Manager                    | Publish bounded operational and health summary.                                                                                                                                              |
| **AggregateSummary**           | Manager → parent manager                   | Publish counts, resource aggregates, alert counts and active incident IDs.                                                                                                                   |
| **AlertRaised / AlertCleared** | Agent → manager / event pipeline           | Report a health or operational anomaly.                                                                                                                                                      |
| **ConjunctionEvent**           | Screening service → affected managers      | Notify candidate close approach and risk context.                                                                                                                                            |
| **CommandAck**                 | Command target → issuer                    | Report accepted, rejected, started, completed or failed status.                                                                                                                              |
| **MembershipUpdate**           | Parent manager → child / manager           | Versioned membership or routing update.                                                                                                                                                      |
| **FaultInjection**             | Scenario injector → target / service       | Apply a deterministic simulated fault for testing.                                                                                                                                           |

## 14.4 Command acknowledgement states

```text
RECEIVED → ACCEPTED → VALIDATED → EXECUTING → COMPLETED
└→ REJECTED └→ DEFERRED └→ FAILED / TIMED_OUT / CANCELLED
```

A transport acknowledgement means only that the message was received. It shall not be confused with command acceptance or successful completion. The issuer shall be able to correlate all lifecycle events using command_id and correlation_id.

## 14.5 Delivery and reliability semantics

The internal transport may deliver messages at least once. The application layer shall provide exactly-once effects for state-changing commands by using idempotency keys, durable command status and state-version checks. Routine telemetry may be best-effort or sampled, subject to explicit message-class policy. Durable events that must survive node loss shall be written to a durable store before acknowledgement of the relevant state transition.

## 14.6 Interface operations

**Table 29. Experiment interface operations**

| **Operation**                            | **Input**                                   | **Output / behaviour**                                |
|------------------------------------------|---------------------------------------------|-------------------------------------------------------|
| **start_experiment**                     | ScenarioConfig                              | run_id, initial status, configuration hash.           |
| **pause_experiment / resume_experiment** | run_id                                      | Control result and current simulation epoch.          |
| **scale_population**                     | run_id, target_count, distribution          | Accepted target, progress and current counts.         |
| **set_goal**                             | target hierarchy ID, goal payload, deadline | goal_id and asynchronous acknowledgement stream.      |
| **get_agent_status**                     | sat_id, optional detail level               | Current state summary and state_version.              |
| **inject_fault**                         | scenario event definition                   | fault_event_id and activation result.                 |
| **get_run_metrics**                      | run_id, time range, aggregation             | Metrics bundle with hardware/build/config provenance. |
| **replay_run**                           | run_id, replay start/end, seed policy       | Replay job ID and deterministic comparison report.    |

# 15. Learning and procedure lifecycle

## 15.1 Objective

The experiment shall show that repetitive control patterns can be transformed into locally executable procedures so that ordinary operations do not require a model call on every cycle. The goal is to measure operational autonomy and reduce external model-call demand, not to let probabilistic model output directly operate propulsion.

## 15.2 Procedure definition

Each procedure shall define: procedure_id and version; purpose; triggering conditions; required input fields; preconditions; allowed actions; prohibited actions; Safety Validator requirements; completion condition; timeout; failure handling; evidence required for promotion; rollback version; and per-version statistics.

## 15.3 Procedure lifecycle

```text
OBSERVED → CANDIDATE → TESTED_IN_SIMULATION → CANARY → ACTIVE
└→ REJECTED / ROLLED_BACK / DISABLED
```

## 15.4 Promotion and rollback controls

- An untested procedure shall not be automatically promoted to active operation. Promotion to ACTIVE requires the responsible owner's approval record (HUM-001).

- Promotion thresholds shall be scenario-configurable and include successful completion count, failure rate, regression checks and safety violations.

- Canary rollout shall restrict the procedure to a known subset of agents or scenario cohort.

- Procedure activation shall be versioned and recorded in the event log.

- Any safety-rule violation shall immediately disable the procedure version for the affected scenario cohort and raise an alert.

- All procedure actions shall pass through the same deterministic Safety Validator as manually or manager-proposed actions.

## 15.5 Metrics

- Procedure execution count, success/failure/timeout count, median and percentile runtime, fallback-to-model rate, escalations, disabled count and safety rejections.

- Compare outcomes against a baseline control mode that uses the non-learned decision path.

# 16. Fault tolerance and recovery

## 16.1 Failure domains

**Table 30. Failure domains and expected behaviour**

| **Failure**                             | **Expected system behaviour**                                                                                                                                                                                                                                                    |
|-----------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Satellite agent crash**               | Supervisor restarts/replaces the agent; state restored from latest snapshot plus durable events; duplicate commands suppressed.                                                                                                                                                  |
| **Cluster Manager crash**               | Parent detects missing heartbeat; manager is restarted or reconstructed; membership epoch changes and stale commands are rejected.                                                                                                                                               |
| **Plane/Shell Manager crash**           | Child summaries and active goals are reconstructed from checkpoints and child/parent state.                                                                                                                                                                                      |
| **Erlang node loss**                    | Affected partitions are marked unavailable; ownership is reassigned only after lease/epoch fencing; restored agents reconcile state.                                                                                                                                             |
| **Network partition**                   | Do not allow two active owners for the same sat_id; isolate or fence stale partition; reconcile through the authoritative epoch.                                                                                                                                                 |
| **Physics service unavailable**         | Agents retain last valid state, defer state-changing actions and enter degraded/safe_hold as configured.                                                                                                                                                                         |
| **Event/metrics store unavailable**     | Apply bounded buffering and back-pressure. Do not block all agent processing indefinitely on routine telemetry.                                                                                                                                                                  |
| **Malformed or delayed message**        | Reject through schema, deadline, epoch and version validation; record reason code.                                                                                                                                                                                               |
| Simulation Clock failure or split-brain | A single active time authority is enforced by lease and monotonically increasing clock_epoch. Persist clock checkpoints and event watermarks; fence stale clock owners before failover. Partitions pause or remain at last committed epoch until a new authority is established. |

## 16.2 Supervision and ownership

- Use OTP supervision trees with per-supervisor restart intensity and clear restart scopes. Proposed initial supervisor settings are intensity=5 restarts within period=60 seconds; exceeding the setting shall terminate/restart only that supervision scope and raise a measured recovery event. An individual satellite failure shall not restart an entire constellation partition.

- Use ownership epochs or leases when reassigning an agent partition across nodes. All commands shall carry the epoch and stale owners shall be fenced.

- Persist state-changing command outcomes and snapshots to support restart recovery. Do not treat volatile mailbox contents as durable work queues.

- Use bounded mailboxes, queue-depth alarms and rate limiting. Define overload behaviour for each message class.

- Run node-loss and manager-loss chaos tests at each major scale stage.

## 16.3 Deterministic replay

Every scenario shall record its random seed, canonical event order, configuration hash, build identifiers, model versions, procedure versions, partition topology and clock epoch history. Within a partition, replay shall apply events in the stable key order (sim_time_ns, priority, source_partition_id, event_id). Cross-partition dependencies shall be committed only after the involved partitions publish watermarks and complete an explicit barrier; unrelated partitions need not globally synchronize. The replay contract is deterministic for the same build/runtime, architecture, input data, configuration, seed and event log. Cross-platform or cross-build comparisons use declared numeric tolerances. State-hash canonicalization shall sort map keys, normalize units, encode enums/IDs consistently, normalize NaN and signed zero, and record a schema version. Exact hashes are required for non-floating control metadata; numeric fields are compared using the tolerances in §23.2.

Model answers are inputs, not computations: a replay reads them from the event log (DET-002). A run whose model answers were not recorded cannot be replayed deterministically and shall be reported as such.

# 17. Non-functional requirements

## 17.1 Scalability targets

**Table 31. Population scale stages**

| **Stage** | **Population target** | **Purpose / pass evidence**                                                                           |
|-----------|-----------------------|-------------------------------------------------------------------------------------------------------|
| S0        | 1,000 agents          | Single-node baseline. Stable operation, full metrics, core scenario workflows.                        |
| S1        | 10,000 agents         | Hierarchy and partitioning validated; initial memory and message-rate model.                          |
| S2        | 100,000 agents        | Primary scale success target. Multi-node stability, resilience and meaningful agent workloads.        |
| S3        | 500,000 agents        | Large distributed stress stage; identify bottlenecks and required architecture changes.               |
| S4        | 1,000,000 agents      | Stretch target. Report actual level of agent activity and workload fidelity; no claim until measured. |

## 17.2 Performance and resource metrics

**Table 32. Performance and resource metrics**

| **Metric**                  | **Definition / measurement rule**                                                                                                         |
|-----------------------------|-------------------------------------------------------------------------------------------------------------------------------------------|
| **Memory per agent**        | Total attributable resident memory divided by active satellite agents; include process and proportional shared overhead where measurable. |
| **Process footprint**       | Process count and process memory distribution (p50/p95/p99/max) by agent and manager class.                                               |
| **Scheduler utilization**   | Per-scheduler utilization and run-queue length per node.                                                                                  |
| **Message throughput**      | Messages/sec by message type, source component, destination partition and node.                                                           |
| **Mailbox health**          | Mailbox length distribution, age of oldest message and time spent above configured queue thresholds.                                      |
| **Command latency**         | Wall-clock latency from issue to accepted, validated, started and completed states; report p50/p95/p99.                                   |
| **Simulation throughput**   | Simulation seconds advanced per wall-clock second and fraction of time spent in physics vs agent logic.                                   |
| **Recovery time**           | Elapsed wall time from detected failure to restored service and reconciled satellite state.                                               |
| **Procedure effectiveness** | Percent of eligible routine decisions executed by active learned procedures without model calls.                                          |
| **Telemetry overhead**      | CPU, memory, network and storage consumed by observability as a percentage of total workload.                                             |

## 17.3 Provisional performance objectives

The following objectives are provisional engineering proposals, not measured eagent performance. The project team will ratify or revise them after the 1,000-agent baseline and record the evidence and decision.

**Table 33. Provisional performance objectives**

| **Objective**                     | **Provisional target**                                                                                                                                                                                                                                              | **Qualification**                                                                                                                                                                                                                                |
|-----------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Real-time control deadline**    | p99 completion before control_cycle_s; proposed default control_cycle_s = 10 s.                                                                                                                                                                                     | Per-scenario deadline. Report miss rate, p50/p95/p99 and overload behaviour; default is proposed and must be ratified.                                                                                                                           |
| **Local command acceptance**      | p95 ≤ 100 ms within one node at the 1k/10k baseline.                                                                                                                                                                                                                | Measure on the named reference host/build in Appendix C; record topology and load profile.                                                                                                                                                       |
| **Cross-node command acceptance** | p95 ≤ 500 ms at the baseline multi-node test.                                                                                                                                                                                                                       | Depends on network and deployment topology; record the reference host, build and end-to-end distribution.                                                                                                                                        |
| **Agent state integrity**         | Zero duplicate physical effects from duplicate command delivery.                                                                                                                                                                                                    | Prove with idempotency and replay tests.                                                                                                                                                                                                         |
| **Stable 100k run**               | At least 60 minutes at the declared workload; proposed ceilings: no more than 2 unrelated restart cascades per node-hour; no mailbox above 10,000 messages for more than 30 consecutive seconds; each supervisor configured with intensity=5 and period=60 seconds. | “Restart cascade” means a failure incident that propagates beyond its declared failure domain to unrelated agents/managers. Exceeding any proposed ceiling is a fail for the provisional profile; thresholds require ratification after Phase 0. |
| Telemetry overhead                | Proposed ceiling: \<=5% CPU, \<=5% network bytes and \<=5% storage-write throughput attributable to telemetry/observability.                                                                                                                                        | Compare paired runs with observability enabled/disabled using identical workload, hardware and duration; each metric is reported separately. Provisional until ratified.                                                                         |
| Mailbox bound                     | Proposed alarm threshold: 10,000 messages for 30 consecutive seconds for any process.                                                                                                                                                                               | A mailbox above this threshold is a benchmark failure for the provisional 100k profile; transient spikes shorter than 30 seconds are measured and reported.                                                                                      |

## 17.4 Reliability, maintainability and portability

- The system shall support node replacement and rolling upgrade experiments without corrupting agent identity or state.

- All major services shall expose health, readiness and overload status.

- Configuration shall be versioned, validated at startup and exportable with each experiment report.

- Core logic shall be testable without a production external model provider.

- Physics implementations shall be replaceable behind a stable request/result interface.

- The experiment shall run on a documented reference topology and provide scripts for reproducible deployment and load generation.

# 18. Observability and experiment reporting

## 18.1 Required dashboards

**Table 34. Required observability dashboards**

| **Dashboard**           | **Minimum panels**                                                                                                                |
|-------------------------|-----------------------------------------------------------------------------------------------------------------------------------|
| **Experiment overview** | Run state, population by lifecycle state, simulation epoch/rate, shell/plane distribution, active scenarios and top-level alerts. |
| **Node / OTP health**   | CPU, memory, schedulers, run queues, process count, mailbox distribution, GC/reductions and node connectivity.                    |
| **Hierarchy**           | Manager counts, child counts, fan-out rate, aggregation lag, membership changes and manager health.                               |
| **Agent health**        | Healthy/degraded/safe_hold/failed counts, alerts by class, procedure state, command outcomes and state-update age.                |
| **Physics**             | Propagation jobs, computation time, queue depth, model errors, stale result rejects, active burns and resource consumption.       |
| **Conjunction**         | Screening window, candidates per pass, detailed pair calculations, event counts, time-to-TCA and response outcomes.               |
| **Learning**            | Procedure adoption, success/failure, fallback-to-model rate, safety rejections and rollback events.                               |
| **Recovery**            | Failure timeline, affected agents, recovery duration, snapshot age and reconciliation errors.                                     |

## 18.2 Structured event fields

Every important event shall include run_id, event_id, event_type, schema_version, sim_time, wall_time, source component, source node, entity IDs, correlation_id, severity, model/procedure version where relevant, and a compact payload. Avoid embedding unbounded prompts, transcripts or full state histories in routine event payloads.

## 18.3 Scalability report

Every benchmark run shall generate a report containing: objective and pass/fail; build and configuration hashes; hardware and cluster topology; population and workload mix; simulation rate; resource consumption; p50/p95/p99 latency; message throughput; memory per agent; queue health; fault/recovery results; procedure execution share; known limitations; and reproducibility instructions.

# 19. Security and operational constraints

**Table 35. Simulation-only system boundary**

| **Simulation-only boundary: The Phase 0-4 system shall not include credentials, network routes or adapters capable of issuing commands to real satellites or ground systems. Any future real-world integration is a separate safety, security, regulatory and mission-assurance programme.** |
|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|

The project is developed and operated under the FVLLMP Charter, whose principles include no military projects and no harm to living beings. The simulator, its procedures and its results are not to be used for military projects or weapons, and the repository contains no adapter to real spacecraft or ground systems.

- Administrative interfaces shall require authentication and role-based authorization in shared or remotely accessible environments.

- Scenario files and executable procedure packages shall be versioned and integrity-checked.

- Only approved procedure versions may be enabled in a run; procedure changes shall be auditable.

- Secrets shall not be stored in agent state, telemetry payloads or source control.

- Experiment APIs shall enforce rate limits and bounded request sizes.

- Logs and reports shall not expose external service tokens or infrastructure credentials.

- All deployments shall document node trust boundaries, distribution cookies/secrets, TLS or transport protections where applicable, and data retention settings.

# 20. Verification and acceptance plan

## 20.1 Test levels

**Table 36. Verification test levels**

| **Test level**         | **Coverage**                                                                                                          | **Pass evidence**                                                           |
|------------------------|-----------------------------------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------|
| **Unit**               | State transitions, command validation, physics equations, message schema, procedure preconditions and event ordering. | Automated test report; deterministic fixtures.                              |
| **Component**          | Satellite agent, manager, clock, physics adapter, conjunction service and event pipeline in isolation.                | Component integration tests and interface contract tests.                   |
| **System**             | Cold start, hierarchy setup, station-keeping, formation, injected conjunction, anomaly recovery and experiment stop.  | End-to-end run artifacts and observed state transitions.                    |
| **Performance**        | Population ramp, steady-state load, burst load, telemetry overhead and long-running soak.                             | Reproducible benchmark report with topology and distributions.              |
| **Resilience / chaos** | Agent kill, manager kill, node loss, network partition, physics delay, store delay and message duplication.           | No unsafe duplicate effects; bounded recovery and explicit degraded states. |
| **Determinism**        | Replay identical run with fixed seed and compare state updates.                                                       | State hashes or numeric comparisons within model-specific tolerance.        |

## 20.2 Mandatory Phase 0 acceptance tests

1. Create and stop a 1,000-agent scenario on one node.

2. Confirm every satellite has a unique ID, state_version and valid hierarchy membership.

3. Run one station-keeping scenario and one simple formation scenario.

4. Inject at least one propulsion fault and verify alert → manager notification → safe response.

5. Submit stale, expired and duplicate commands; verify rejection or idempotent completion.

6. Kill a satellite agent and confirm supervised recovery without restarting unrelated agents.

7. Capture process memory, process count, reductions, scheduler utilization, mailbox lengths and message throughput.

8. Replay a scenario with the same seed and confirm deterministic outcomes within stated tolerance.

## 20.3 Scale-stage exit criteria

**Table 37. Scale-stage exit criteria**

| **Stage** | **Exit criteria**                                                                                                                                                                                                                                                                                                        |
|-----------|--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| S0        | All Phase 0 acceptance tests pass; baseline cost per agent and command latency are recorded.                                                                                                                                                                                                                             |
| S1        | Hierarchy, partition placement, aggregation and bounded message fan-out work; no unbounded queues in the defined workload.                                                                                                                                                                                               |
| S2        | Primary success gate: stable 60-minute run with declared active workload; reproducible report; no unresolved state-integrity defects; at least one node/manager recovery test; proposed bounds met (\<=2 unrelated restart cascades/node-hour, no mailbox \>10,000 for \>30 seconds, supervisor intensity=5/60 seconds). |
| S3        | Stretch stage: scaling curve and bottleneck report completed; manager topology and node placement disclosed; queues and memory remain within configured bounds for the stated workload.                                                                                                                                  |
| S4        | Stretch target: all one million logical agents provisioned and active according to the declared workload; duration, active-agent fraction, topology, per-node limits, hardware and any partial result disclosed honestly.                                                                                                |

## 20.4 Benchmark workload profiles

**Table 38. Benchmark workload profiles**

| **Profile**              | **Agent activity**                                                                                        | **Use**                                                 |
|--------------------------|-----------------------------------------------------------------------------------------------------------|---------------------------------------------------------|
| **Resident population**  | All agents alive; low-frequency status and health evaluation.                                             | Measure process and baseline memory footprint.          |
| **Operational workload** | All agents alive; a configured proportion receives commands, physics updates and telemetry each interval. | Measure realistic mixed workload.                       |
| **Formation intensive**  | A selected population participates in coordinated relative-position control.                              | Stress cluster coordination and message fan-out.        |
| **Anomaly burst**        | A configured fraction raises simultaneous alerts or procedure failures.                                   | Stress back-pressure, aggregation and escalation.       |
| **Conjunction event**    | Sparse set of candidate encounters injected or generated by screening.                                    | Stress filtering, event routing and avoidance workflow. |
| **Node failure**         | Remove one node or manager partition while under load.                                                    | Measure fencing, restoration and recovery.              |

# 21. Delivery phases and implementation backlog

**Table 39. Delivery phases and exit gates**

| **Phase**                                   | **Deliverables**                                                                                                                                                                                                                                                             | **Exit gate**                                                                |
|---------------------------------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------------------------|
| **Phase 0 - Foundation** | Baseline of the full eagent instance at 1k; light satellite owner; satellite eagent profile; minimal state schema; generic propulsion/orbit stub; single-node orchestrator; 1k population; instrumentation; smoke scenarios.                                                                                                                    | All Phase 0 acceptance tests pass.                                           |
| **Phase 1 - Hierarchy**                     | Cluster/plane/shell managers; membership epochs and failover; asynchronous command protocol; aggregates; published sizing table (satellites → clusters → planes → shells → logical manager processes/workers per node); named reference host/build manifest; 10k scale test. | 10k stable with bounded fan-out and observable latency.                      |
| **Phase 2 - Autonomy and dynamics**         | Procedure lifecycle; deterministic Safety Validator; formation control; anomaly injection; simplified propulsion/power/thermal models; 100k scale target.                                                                                                                    | 100k run and procedure effectiveness report.                                 |
| **Phase 3 - Distributed resilience**        | Partition placement; node failure recovery; event snapshots; conjunction screening; external-object fixtures; 500k stretch.                                                                                                                                                  | Recovery and scale report; bottlenecks quantified.                           |
| **Phase 4 - Million-agent stretch**         | Optimize hot state and message path; tune node topology; load test 1M resident and selected active workload.                                                                                                                                                                 | Measured 1M result or documented limiting factor and next optimization plan. |
| **Phase 5 - Fidelity extension (optional)** | Orekit or other numerical propagator adapter; richer force models; external ephemeris ingestion; selected symbolic verification experiments.                                                                                                                                     | Physics validation report independent of eagent scalability results.         |

## 21.1 Phase 0 implementation order

1. Measure the full eagent instance as released: create 1,000 instances on one node and record memory per instance, process count, the monitor's cycle time and the profile-store load. Run the existing device-owner example first, unchanged.

2. Build the light satellite owner from eagent's components, with compact hot state and only essential metrics; measure it the same way.

3. Build a minimal satellite simulation service with a deterministic clock and simple orbital/propulsion state transitions.

4. Create an OTP constellation application that provisions N agents, groups them into clusters and sends versioned asynchronous goals.

5. Add the Safety Validator and idempotent command protocol before adding more manoeuvre types.

6. Add the model budget, the no-model paths and the recording of model answers (MOD-001, MOD-002, DET-002).

7. Add metrics for process memory, mailbox length, reductions, scheduler use, message rates, command latency and model calls.

8. Run 1k cold-start, station-keeping, formation, anomaly and restart scenarios; publish the baseline report comparing both implementations.

# 22. Risks, dependencies and open decisions

## 22.1 Risks and mitigations

**Table 40. Risk register and mitigations**

| **Risk**                                                 | **Impact**                                                     | **Mitigation / evidence required**                                                                                          |
|----------------------------------------------------------|----------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------|
| **Per-agent state or process overhead is too high.**     | 100k-1M target becomes infeasible on available hardware.       | Measure in Phase 0; minimize hot state; use compact records/binaries; move history out of process; partition and benchmark. |
| **Message storms and mailbox growth.**                   | Latency spikes, memory growth and cascading failure.           | Hierarchy, coalescing, rate limits, bounded fan-out, message priority and queue-age alarms.                                 |
| **Physics workload dominates agent execution.**          | Scalability result measures the propagator rather than eagent. | Separate services; batch propagation; vary physics workload as independent benchmark factor.                                |
| **Global collision screening becomes quadratic.**        | Unmanageable CPU and memory.                                   | Broad-phase filtering, candidate-only narrow phase, external catalogue partitioning and explicit scaling tests.             |
| **Learned procedures generalize poorly.**                | Unsafe or ineffective action proposals.                        | Preconditions, deterministic validator, canary rollout, rollback and scenario-specific promotion evidence.                  |
| **Unclear eagent runtime lifecycle or state semantics.** | Integration assumptions are wrong.                             | Phase 0 technical spike; document adapter contract and actual per-agent process/thread footprint.                           |
| **Unknown spacecraft design parameters.**                | Unrealistic numerical results.                                 | Parameterize all unknowns; label synthetic values; publish sensitivity analyses.                                            |
| **Loss of determinism across nodes.**                    | Replay and test evidence unreliable.                           | Stable event ordering, deterministic seeds, versioned models, fixed-point/float tolerances, no wall-clock dependencies.     |

## 22.2 Open decisions to close before Phase 1

**Table 41. Open decisions and evidence owners**

| **Decision**                       | **Recommended default**                                                                                                                                                                                               | **Decision owner / evidence**                                                                               |
|------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------|
| **eagent runtime unit**             | Partly answered by §22.4 from the code of eagent 0.3.1; confirm by the 1k measurement whether one logical eagent maps to one BEAM process or several, and what supporting resources it retains.                                                                                           | eagent engineering; runtime inspection and 1k memory profile.                                               |
| **Manager implementation**         | Pure OTP processes for the first hierarchy.                                                                                                                                                                           | Architecture; compare with eagent managers only after baseline.                                             |
| **Partition strategy**             | Stable hash/range partition by sat_id with cluster affinity as a placement hint.                                                                                                                                      | Distributed systems; placement benchmark.                                                                   |
| **Persistence backend**            | Append-only event log plus periodic snapshots; select backend after durability and throughput spike.                                                                                                                  | Engineering; failure/replay test.                                                                           |
| **Simulation time representation** | Integer nanoseconds relative to the UTC reference epoch are selected for canonical time, event ordering, wire messages and persistence. Floating-point seconds may appear only inside numerical integration adapters. | Closed by v1.2; test monotonicity and deterministic replay in Phase 0.                                      |
| **Initial orbital frame**          | Choose and document one Earth-centred inertial frame; define transforms to RTN.                                                                                                                                       | Astrodynamics contributor; frame validation.                                                                |
| **Collision screening algorithm**  | Broad-phase spatial/time partition with candidate-only narrow phase.                                                                                                                                                  | Simulation engineering; synthetic density benchmark.                                                        |
| **Initial propulsion parameters**  | Synthetic configuration profile with named provenance and sensitivity ranges.                                                                                                                                         | Simulation owner; no claim of matching Starmind.                                                            |
| **Reference hardware**             | Development: two NVIDIA DGX Spark nodes shared with the federation's models. Final hosting: a dedicated DGX Spark provided by the project owner. Record CPU model/core count, RAM, node count, network, OS, Erlang/OTP version, eagent commit/build and storage before benchmark execution.                                                                            | Project owner; mandatory Appendix C benchmark manifest; actual host remains TBD until hardware is selected. |

**Table 42. Decisions added in 1.3**

| **Decision** | **Recommended default** | **Decision owner / evidence** |
|---|---|---|
| **Model budget per level** | Cluster managers ask the model; satellites use procedures and no-model paths; budgets in Appendix C. | Project owner; anomaly-burst benchmark. |
| **Scope of human approval** | One responsible owner per shell; procedure promotion and policy widening only. | Project owner; HUM-001 test. |
| **Visualization interface** | Read-only metrics/event API consumed by an external tenant, built last. | Project owner; VIS-001. |

## 22.3 Technical spike checklist

- Can the current eagent implementation create and supervise 1,000 owners without unnecessary internal processes or large shared state?

- What is measured memory per eagent including process state, monitors, timers, subscriptions and supporting structures?

- What are the actual message paths and costs for local versus remote agent interactions?

- Can eagent learned procedures execute synchronously and safely in the agent fast path, or do they require external task orchestration?

- What persistence and recovery guarantees exist today, and what needs to be added by this experiment?

- Which existing metrics APIs can be reused, and which measurements require custom instrumentation?

## 22.4 Findings from eagent 0.3.1

A code review of eagent 0.3.1 answers part of the spike checklist before any measurement. eagent was built for tens of instances, each answering people; the experiment needs hundreds of thousands, each mostly running procedures.

**Table 43. eagent 0.3.1 against the experiment**

| **Part of eagent** | **In 0.3.1** | **What 100k-1M would need** |
|---|---|---|
| Instance (profile) | One JSON file per instance; all instances held in the state of one process (device_profiles). | Instances partitioned over processes and nodes; compact binary state. |
| Monitor | Every 30 s it lists every instance through that process and starts a check for each one that is due. | Checks driven by each owner's schedule and the simulation clock. |
| Agent process | agent_instance, started on first use; it selects a model when it starts. | A light owner process; model selected per cluster, only when needed. |
| Metrics, alerts, procedures | One node-wide table each, saved whole as a periodic snapshot. | Partitioned tables; appended events; incremental snapshots. |
| Request path | The eight-phase STEM pipeline, designed for a person's question. | A short control path for routine work; the pipeline for incidents. |

The 1k-100k measurement of the full instance (docs/results/phase0-eagent-baseline.md) shows memory of 3-9 KB per instance; the limits are the O(N) work in the first four rows above, done in single processes.

Changes made to eagent for the experiment are made in eagent's own repository and released from there.

# 23. Additional engineering controls and benchmark model

## 23.1 Hierarchy capacity and process-count model

The default cluster size of 10 is used below only to expose the manager-count arithmetic. For N satellite agents and cluster size C, the logical cluster count is ceil(N/C). Plane-manager count is determined by the scenario’s configured plane inventory; shell-manager count is six for the six-shell reference profile; the constellation orchestrator count is one. Logical managers may be implemented as dedicated processes or multiplexed by manager workers. The implementation choice must be benchmarked rather than assumed.

A logical manager is a responsibility and state partition; it is not automatically a commitment to one BEAM process per manager. The implementation shall compare (a) one OTP process per logical manager and (b) a bounded worker/shard process managing multiple logical manager records. The benchmark report shall disclose which model was used and include manager-process count, manager-worker count, child fan-out, per-node placement and memory.

## 23.2 Deterministic ordering, replay and numeric tolerances

Each partition processes its own events in the stable order (sim_time_ns, priority, source_partition_id, event_id). A partition publishes a watermark stating that no event earlier than the watermark is expected from its declared inputs. A cross-partition operation identifies all participating partitions and cannot commit until each has advanced its watermark beyond the operation epoch and the barrier has closed. The barrier is local to the dependency set; unrelated partitions continue independently. Late events below a committed watermark are rejected or handled by an explicit rollback/replay policy; they are never silently inserted into already committed history.

For determinism acceptance, the proposed initial absolute numeric tolerances are: position 1.0 m; velocity 0.01 m/s; total mass 1.0e-6 kg; propellant mass 1.0e-6 kg. Other physical quantities require an explicit tolerance before they are included in a determinism pass/fail test. These are proposed tolerances, not measurements or flight-quality requirements. Exact state hashes apply to canonical non-floating control metadata; floating state is compared field-by-field using the declared absolute/relative tolerance profile.

**Table 44. Proposed determinism tolerances**

| **Quantity**             | **Proposed absolute tolerance** | **Acceptance note**                                                    |
|--------------------------|---------------------------------|------------------------------------------------------------------------|
| Position                 | 1.0 m                           | Compare each Cartesian component in the declared inertial frame.       |
| Velocity                 | 0.01 m/s                        | Compare each Cartesian component in the declared inertial frame.       |
| Total mass               | 1.0e-6 kg                       | Includes model-consistent mass updates.                                |
| Propellant mass          | 1.0e-6 kg                       | Compare remaining propellant after the same event sequence.            |
| Other numeric quantities | TBD before test use             | No determinism claim until an absolute/relative tolerance is approved. |

Canonical state hashing shall serialize fields in schema-defined order, sort map keys, include schema/model/configuration versions, encode integers with explicit width and endianness, encode floats as normalized IEEE-754 binary64, normalize signed zero and NaN representations, and exclude wall-clock timestamps from the deterministic hash. Exact hashes are expected only for the same build/runtime and declared architecture; cross-platform comparisons use the numeric tolerance table.

## 23.3 Safety Validator pool, bounded deferral and overload policy

The Safety Validator is one logical service implemented by multiple stateless workers. Requests are routed by cluster_id (and target sat_id for idempotency) to a stable shard. Each request carries command_id, idempotency_key, input state_version, manager/source epoch, decision-policy version, deadline and simulation epoch. A worker validates against a consistent policy version and returns a deterministic decision record. Replicas may process retries, but only one decision result is committed for a given idempotency key.

Deferred validations are held only in a bounded queue with configured maximum depth, maximum age and validation timeout. On queue saturation, expired inputs or timeout, the validator returns an explicit terminal rejection/expiry or escalation result; it never silently drops a propulsion command and never depends on a human response to keep the simulation progressing. Human review may be represented as an optional scenario event. The validator reports accepted/rejected/deferred counts, queue depth, oldest age, p50/p95/p99 queue wait and execution latency.

## 23.4 Clock fencing, manager reassignment, agent migration and partition isolation

The Simulation Clock shall maintain a monotonically increasing clock_epoch and a single active lease holder per run. Clock checkpoints include run_id, sim_time_ns, clock_epoch, rate/mode, next-event cursor and partition watermarks. On failover, the prior lease is fenced before a replacement authority resumes from the latest durable checkpoint plus event log. Nodes that cannot prove current clock_epoch remain paused for time-advancing work.

Manager reassignment increments the relevant manager_epoch and records the new owner, membership version and effective simulation epoch. The previous manager is fenced; satellite agents reject messages from its prior epoch. Agent migration is a snapshot-transfer-and-fence operation: transfer a consistent state_version and pending durable command references, establish the new owner lease, increment/confirm the ownership epoch, then release the old owner. A duplicate owner is never allowed to mutate the same sat_id state concurrently.

Capacity isolation is enforced by per-node admission limits, per-partition queues, bounded manager fan-out, scheduler/worker quotas where available, and overload propagation to the parent manager. A hot shell/plane may be throttled or degraded without stalling unrelated partitions. Critical safety/command traffic is prioritized; routine telemetry is coalesced or sampled only according to its declared loss policy.

## 23.5 Benchmark thresholds, definitions and ratification

All numerical ceilings in this section and Appendix C are provisional proposals. A restart cascade is one incident in which a failure propagates outside its declared supervision/failure domain to unrelated agents or managers. A queue-bound failure occurs when any process mailbox remains above 10,000 messages for more than 30 consecutive wall-clock seconds. The proposed 100k acceptance profile permits no more than two restart cascades per node-hour and configures each relevant OTP supervisor with intensity=5 and period=60 seconds. The supervisor setting is a local restart guard, not a cluster-wide target.

The proposed telemetry overhead ceilings (5% CPU, 5% network bytes and 5% storage-write throughput) shall be evaluated by paired runs with the same build, host, topology, scenario and workload, with observability enabled and disabled. Report each resource separately; do not combine them into one score. The proposed 10-second control_cycle_s default is configurable, and every run reports deadline miss rate and p50/p95/p99 cycle completion latency.

A reference benchmark manifest is mandatory before performance acceptance. Until a physical host is selected, Appendix C fields remain TBD and results must be labelled provisional. Phase exit decisions require a signed threshold-ratification record with measured baseline, chosen threshold, justification, owner and date.

# Appendix A. Initial data schema

The following is a conceptual Erlang-style record. Final types and field layout must align with the existing eagent codebase and profiling results.

```erlang
-record(satellite_state, {
    sat_id :: binary(),
    shell_id :: binary(),
    plane_id :: binary(),
    cluster_id :: binary(),
    lifecycle_state :: atom(),
    state_version = 0 :: non_neg_integer(),
    manager_epoch = 0 :: non_neg_integer(),
    sim_time_ns = 0 :: non_neg_integer(),
    %% Authoritative orbital state
    frame_id :: binary(),
    position_m :: {float(), float(), float()},
    velocity_mps :: {float(), float(), float()},
    mass_kg :: float(),
    derived_orbital_elements = #{} :: map(),
    %% Generic electric propulsion configuration and state
    propulsion_model_id :: binary(),
    propellant_kg :: float(),
    thrust_limit_n :: float(),
    isp_s :: float(),
    efficiency :: float(),
    thrust_status :: atom(),
    active_burn :: map() | undefined,
    propulsion_health :: atom(),
    %% Power and thermal state
    solar_generation_w :: float(),
    battery_wh :: float(),
    payload_load_w :: float(),
    housekeeping_load_w :: float(),
    propulsion_load_w :: float(),
    temperatures_k :: map(),
    %% Formation and health
    formation_target_rtn_m :: tuple() | undefined,
    relative_state :: map() | undefined,
    neighbour_ids = [] :: [binary()], %% length <= max_neighbours (proposed default 12)
    health_status :: atom(),
    active_alert_ids = [] :: [binary()], %% length <= max_active_alerts (proposed default 8)
    %% Autonomy and command metadata
    procedure_refs = [] :: [map()],
    last_command_id :: binary() | undefined,
    last_command_result :: atom() | undefined,
    last_update_sim_time_ns :: non_neg_integer(),
    last_update_wall_ms :: non_neg_integer()
}).
```

Implementation note: do not copy this record literally until the existing eagent profile and state-management conventions have been inspected. Keep high-volume histories and large procedure artefacts external.

# Appendix B. Message envelope examples

## B.1 Station-keeping goal

```erlang
#{schema_version => 1,
    message_id => <<"msg-...">>,
    correlation_id => <<"goal-...">>,
    idempotency_key => <<"goal-shell3-plane12-cluster04">>,
    message_type => set_goal,
    source_id => <<"cluster-manager-04">>,
    target_id => <<"sat-000042">>,
    source_epoch => 7,
    expected_state_version => 108,
    priority => 10,
    sim_time_ns => 7200000000000,
    deadline_sim_time_ns => 7260000000000,
    sequence => 391,
    payload => #{goal_type => station_keeping,
    target_offset_rtn_m => {12.0, -4.0, 0.5},
max_delta_v_mps => 0.02}}.
```

## B.2 Command rejection

```erlang
#{command_id => <<"cmd-...">>,
    status => rejected,
    reason_codes => [stale_state_version, command_expired],
    observed_state_version => 112,
    expected_state_version => 108,
    priority => 10,
    decision_policy_version => <<"safety-policy-1.0">>,
sim_time_ns => 7261000000000}.
```

# Appendix C. Initial configuration profile

This profile defines the minimum fields required to run an experiment. Numeric values for spacecraft-specific physical properties are intentionally omitted from the template and must be supplied as synthetic test values with provenance.

```yaml
experiment:
  run_id: generated
  scenario_id: leo_constellation_smoke
  random_seed: 20261204
  reference_epoch_utc: "2026-12-04T00:00:00Z"
  mode: event_driven            # realtime | accelerated | event_driven
  time_resolution: integer_nanoseconds
  acceleration_factor: 60

population:
  target_satellites: 1000
  cluster_size_default: 10      # experiment default, not a confirmed spacecraft fact
  max_agents_per_node: TBD_PHASE0_BENCHMARK   # mandatory cap; set before each run
  agent_implementation: light_owner           # full_eagent | light_owner (Phase 0 measures both)
  shells:
    - id: S1
      altitude_km: [550, 568]
      inclination_deg: [26, 32]
    - id: S2
      altitude_km: [565, 585]
      inclination_deg: [97.7, 97.7]
    - id: S3
      altitude_km: [686, 718]
      inclination_deg: [30, 30]
    - id: S4
      altitude_km: [707, 744]
      inclination_deg: [97.2, 97.2]
    - id: S5
      altitude_km: [946, 978]
      inclination_deg: [30, 30]
    - id: S6
      altitude_km: [967, 1002]
      inclination_deg: [99.4, 99.4]

physics:
  orbit_model: kepler_two_body
  j2_enabled: false
  drag_enabled: false
  propagation_step_s: 30
  propulsion_model: generic_electric
  propulsion_parameters_source: synthetic_scenario_profile
  power_model: lumped_balance
  thermal_model: first_order_lumped

coordination:
  manager_fanout_limit: TBD_PHASE0_BENCHMARK
  manager_shard_max_children: TBD_PHASE0_BENCHMARK
  max_manager_workers_per_node: TBD_PHASE0_BENCHMARK
  summary_period_s: 30
  command_timeout_s: 60
  control_cycle_s: 10           # proposed default; per-scenario configurable

model_use:                      # 7.9
  model_calls_per_sim_minute:
    satellite: 0                # satellites use procedures and no-model paths
    cluster: TBD_PHASE0_BENCHMARK
    plane: TBD_PHASE0_BENCHMARK
    shell: TBD_PHASE0_BENCHMARK
  max_concurrent_model_calls_per_node: TBD_PHASE0_BENCHMARK
  model_deadline_s: TBD_PHASE0_BENCHMARK
  record_model_answers: true    # DET-002

human_oversight:                # 7.9
  responsible_owner_level: shell          # shell | plane
  procedure_promotion_requires_approval: true
  scripted_approvals_allowed_in_benchmarks: true
  escalation_queue_max: TBD_PHASE0_BENCHMARK

observability:
  telemetry_period_s: 30
  agent_sample_fraction: 1.0
  collect_process_info: true
  collect_mailbox_lengths: true
  event_store_enabled: true

safety:
  validator_enabled: true
  max_delta_v_mps: scenario_defined
  minimum_propellant_reserve_kg: scenario_defined
  command_expiry_required: true
  learned_procedure_bypass_allowed: false

limits:
  max_agent_state_bytes: 8192   # proposed serialized hot-state cap; not BEAM runtime memory
  max_neighbours: 12            # proposed default
  max_active_alerts: 8          # proposed default; preserve/archive overflow

safety_validator:
  shard_by: cluster_id
  validation_timeout_ms: TBD_PHASE0_BENCHMARK
  deferred_max_pending_per_shard: TBD_PHASE0_BENCHMARK
  deferred_max_age_s: TBD_PHASE0_BENCHMARK
  max_validator_workers_per_node: TBD_PHASE0_BENCHMARK

benchmark_proposals:
  supervisor_restart_intensity: 5
  supervisor_restart_period_s: 60
  max_restart_cascades_per_node_hour: 2
  max_mailbox_length: 10000
  max_mailbox_over_limit_s: 30
  telemetry_cpu_overhead_pct: 5.0
  telemetry_network_overhead_pct: 5.0
  telemetry_storage_write_overhead_pct: 5.0

reference_host:                 # the dedicated hosting node; development nodes are the same model
  name: TBD_BEFORE_BENCHMARK
  hardware: NVIDIA DGX Spark
  cpu_model_and_cores: "NVIDIA GB10: 20 Arm cores (10 Cortex-X925 + 10 Cortex-A725)"
  ram_gib: 128                  # unified CPU/GPU memory, shared with any models served on the node
  node_count: TBD
  network: TBD
  os_and_kernel: TBD            # development nodes: Ubuntu 24.04 (DGX OS), Linux 6.17 nvidia
  erlang_otp_version: "27"      # as eagent's build image
  eagent_commit_or_build_id: TBD
```

# Appendix D. Requirement traceability and glossary

## D.1 Objective-to-component traceability

**Table 45. Objective-to-component traceability**

| **Objective**                       | **Primary requirements**                                                                 | **Components**                                                                                |
|-------------------------------------|------------------------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------|
| **Bounded model use and human oversight** | MOD-001..003; DET-002; HUM-001..002 | Cluster managers, model budget, event store, responsible owners. |
| **Scale to 1M logical agents**      | SYS-001..007; SAT-001; HIE-008; SCL-001..002; OBS-001..005                               | Satellite agents, population manager, hierarchy, telemetry, runtime instrumentation.          |
| **Routine autonomous operations**   | SAT-004..010; LRN-001..003; SAFE-001..006                                                | Satellite eagent, procedure runtime, Safety Validator, physics service.                       |
| **Hierarchical coordination**       | HIE-001..007                                                                             | Cluster, plane, shell and constellation managers.                                             |
| **Meaningful orbital scenarios**    | SIM-001..010; CON-001..007                                                               | Simulation clock, orbit/propulsion service, conjunction screening.                            |
| **Resilience and recovery**         | REC-001..004                                                                             | OTP supervisors, ownership registry, snapshot/event store, node deployment.                   |
| **Reproducible evidence**           | SYS-007; OBS-001..005; SIM-009; CLK-001..002; DET-001; replay and benchmark requirements | Scenario manager, event store, benchmark harness and reports.                                 |
| Deterministic distributed execution | CLK-001..002; DET-001; REC-006                                                           | Simulation Clock, partition event scheduler, durable event log and replay harness.            |
| Safe scalable manoeuvre governance  | SAFE-001..008; CON-001..006                                                              | Safety Validator worker pool, conjunction screening, agent and manager command flow.          |
| Recovery and isolation              | HIE-009; REC-001..007                                                                    | OTP supervisors, ownership registry, clock fencing, snapshot/event store and node deployment. |

## D.2 Glossary

**Table 46. Glossary**

| **Term**                  | **Definition**                                                                                                                                                                                                                                    |
|---------------------------|---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| **Agent**                 | One eagent owner instance representing one simulated satellite.                                                                                                                                                                                   |
| **BEAM**                  | Erlang virtual machine runtime.                                                                                                                                                                                                                   |
| **Cluster**               | A bounded group of satellite agents coordinated for local formation behaviour; initial default size is configurable.                                                                                                                              |
| **Conjunction**           | A predicted close approach between two orbiting objects.                                                                                                                                                                                          |
| **eagent fast path**      | A local procedure execution path that avoids a model call for an eligible known situation.                                                                                                                                                        |
| **GCRF / inertial frame** | A declared Earth-centred inertial reference frame. Exact frame realization must be named by the selected propagator.                                                                                                                              |
| **RTN**                   | Radial-Transverse-Normal local orbital frame used for relative formation quantities.                                                                                                                                                              |
| **State version**         | Monotonically increasing version for one satellite’s authoritative state.                                                                                                                                                                         |
| **TCA**                   | Time of closest approach for a predicted encounter.                                                                                                                                                                                               |
| **TT&C**                  | Telemetry, tracking and command.                                                                                                                                                                                                                  |
| **OTP**                   | Erlang/OTP supervision, concurrency and application framework.                                                                                                                                                                                    |
| Watermark                 | A partition progress marker asserting that no earlier event is expected from the declared input streams under the current event contract.                                                                                                         |
| Clock epoch               | Monotonically increasing fencing value identifying the currently authoritative simulation-time owner for a run.                                                                                                                                   |
| Manager epoch             | Monotonically increasing authority/membership generation used to reject commands from obsolete manager owners.                                                                                                                                    |

# Appendix E. Review comment disposition

This table records the disposition of the 30 review comments supplied with the v1.0 technical review. “Resolved” means the document now contains a concrete correction or explicit rule. “Partially resolved” means the structure is present but an owner decision or Phase 0 measurement remains. “Open” means the underlying project-specific fact is not available and has not been invented.

**Table 47. Review comment disposition**

| **Comment** | **Topic**                               | **Disposition in v1.2**                                                                                                                                                          |
|-------------|-----------------------------------------|----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| C1          | Revision history / comment resolution   | Resolved: revision history table and review disposition appendix added.                                                                                                          |
| C2          | Table numbering and contents navigation | Resolved: dynamic TOC field requested; all document tables and figures receive captions. Refresh fields in Word before publication.                                              |
| C3          | Dangling NFR namespace                  | Resolved: traceability now uses SCL-001..002 and defined Section 7 requirement IDs.                                                                                              |
| C4          | Priority/stage token collision          | Resolved: P0-P2 are priorities; S0-S4 are scale stages; Phase 0-5 are delivery phases.                                                                                           |
| C5          | Unused P2 priority                      | Resolved: SCL-001 and SCL-002 use P2 for 500k and 1M stretch capability.                                                                                                         |
| C6          | Scale stage naming                      | Resolved: scale stage labels changed to S0-S4.                                                                                                                                   |
| C7          | Simulation time vs wall time            | Resolved: canonical simulation time and wall-clock update fields are separate.                                                                                                   |
| C8          | Appendix A time fields                  | Resolved: last_update_sim_time_ns and last_update_wall_ms are both explicit.                                                                                                     |
| C9          | Lifecycle state typo                    | Resolved: provisioned transitions to initializing or retiring.                                                                                                                   |
| C10         | Time representation / clock failure     | Resolved: integer nanoseconds selected; Simulation Clock added as a failure domain with epoch fencing.                                                                           |
| C11         | Conjunction priority inversion          | Resolved: CON-001 elevated to P0 because P0 screening requires its ephemeris input.                                                                                              |
| C12         | Conjunction lifecycle / response field  | Resolved: one nine-value response_status enumeration; validation_decision remains a separate field.                                                                              |
| C13         | Validator naming                        | Resolved: Safety Validator is the authoritative logical service name.                                                                                                            |
| C14         | Validator choke point / deferred queue  | Resolved in architecture: stateless cluster-sharded worker pool and bounded deferred work. Numeric queue limits remain TBD from Phase 0.                                         |
| C15         | Message envelope field drift / priority | Resolved: expected_state_version, priority, event_id and source_partition_id added; source_epoch mapping defined.                                                                |
| C16         | Distributed event ordering              | Partially resolved: partition-local ordering plus watermarks/barriers are specified; implementation must be validated in Phase 0/1.                                              |
| C17         | PQCF acronym                            | Resolved in 1.3: the reference is removed; the component is not part of this project. |
| C18         | Unit suffix casing                      | Resolved: lowercase suffix convention declared; Appendix A spellings authoritative.                                                                                              |
| C19         | Determinism tolerances                  | Partially resolved: proposed absolute tolerances added for position, velocity, total mass and propellant; owner ratification and additional quantity tolerances remain required. |
| C20         | Unquantified bounds                     | Partially resolved: proposed 8,192-byte serialized hot-state cap, 12 neighbours and 8 active alert IDs added; runtime memory and node cap require Phase 0 measurements.          |
| C21         | Hot-state constraint non-normative      | Resolved: SAT-011 is a P0 requirement and the serialized-state cap is configurable.                                                                                              |
| C22         | Missing control_cycle config            | Resolved: control_cycle_s is in Appendix C with a proposed 10-second default.                                                                                                    |
| C23         | Restart/queue acceptance predicates     | Partially resolved: cascade and mailbox predicates defined with provisional thresholds; ratification follows baseline measurement.                                               |
| C24         | Reference host / topology arithmetic    | Partially resolved: benchmark manifest fields and manager-count formulas added; actual host and max_agents_per_node remain TBD until hardware is selected.                       |
| C25         | Shall applied to project action         | Resolved: objective ratification is described as a project action (“will ratify”), not a system shall-requirement.                                                               |
| C26         | g0 and propulsion units                 | Resolved: g0=9.80665 m/s^2; mass-flow, specific impulse and delta-v units added.                                                                                                 |
| C27         | Telemetry overhead target               | Partially resolved: provisional 5% CPU/network/storage-write ceilings and paired-run measurement method added.                                                                   |
| C28         | Manager hierarchy arithmetic            | Resolved: Appendix F provides manager counts for the default cluster size and explicit process-count formulas.                                                                   |
| C29         | FCC citation / public facts             | Resolved: official docs.fcc.gov order URL used; TT&C frequency ranges and deployment milestones included.                                                                        |
| C30         | Orekit staging URL                      | Resolved: reference changed to the official Orekit project/documentation domain, not the staging host.                                                                           |

## E.2 Review of v1.2 (repository edition 1.3)

**Table 48. Review of v1.2 and its disposition in 1.3**

| **Item** | **Topic** | **Disposition in 1.3** |
|---|---|---|
| R1 | Project name | Named satellite-swarm-eagents; Starmind is cited only as the public concept that inspired the experiment. |
| R2 | Model capacity not bounded | MOD-001..003 added: no-model path, budget per level, one analysis per cluster incident. |
| R3 | Replay with a language model | DET-002 added: answers recorded and replayed, never re-requested. |
| R4 | The owner-agent concept needs a responsible person | HUM-001..002 added: an owner per shell approves procedure promotion and policy widening; the simulation never waits for them. |
| R5 | eagent's actual runtime | §22.4 records the 0.3.1 findings; Phase 0 measures the full instance and a light owner. |
| R6 | Reference hardware | DGX Spark facts in Appendix C; development nodes and the dedicated hosting node named in §22.2. |
| R7 | Visualization | VIS-001: read-only API for an external tenant, built last. |
| R8 | Ethics | §19 states the FVLLMP Charter applies and excludes military use. |
| R9 | Table 44 caption | Corrected to "Proposed determinism tolerances". |
| R10 | Word-only material | Contents field and navigation note removed; code, envelopes and the configuration profile restored as code blocks; Figure 1 redrawn as a Mermaid diagram. |

# Appendix F. Constellation hierarchy sizing model

The following sizing illustration uses the configurable default cluster size C=10. It is arithmetic for logical manager counts, not a claim that each manager must be a dedicated BEAM process. Plane counts are scenario inputs and are not inferred from the FCC authorization. Six shell managers are shown for the six-shell reference configuration.

**Table 49. Logical hierarchy manager sizing**

| **Satellite agents N** | **Cluster size C** | **Logical cluster managers ceil(N/C)** | **Plane managers**   | **Shell managers** | **Constellation orchestrator** |
|------------------------|--------------------|----------------------------------------|----------------------|--------------------|--------------------------------|
| 1,000                  | 10                 | 100                                    | P (scenario-defined) | 6                  | 1                              |
| 10,000                 | 10                 | 1,000                                  | P (scenario-defined) | 6                  | 1                              |
| 100,000                | 10                 | 10,000                                 | P (scenario-defined) | 6                  | 1                              |
| 500,000                | 10                 | 50,000                                 | P (scenario-defined) | 6                  | 1                              |
| 1,000,000              | 10                 | 100,000                                | P (scenario-defined) | 6                  | 1                              |

If every logical manager is implemented as a dedicated OTP process, the minimum logical process count before auxiliary services is N + ceil(N/C) + P + 6 + 1. The actual BEAM process count will be higher because eagent may use supporting processes, supervisors, timers, subscriptions, workers and storage adapters. If manager workers multiplex multiple logical manager records, physical manager-worker count can be lower than logical manager count, but fan-out, per-worker memory and failure isolation must still be measured.

Required benchmark manifest: reference host name; CPU model and physical/logical core counts; RAM; node count; network type/bandwidth/latency; storage; OS/kernel; Erlang/OTP version and scheduler flags; eagent commit/build identifier; physics implementation/version; scenario and dataset hashes; max_agents_per_node; cluster size; manager-worker capacity; and active workload fractions. No 100k-1M capacity claim is comparable without this manifest.

# References

The following public sources support externally sourced facts and technical context in this specification. Accessed 5 December 2026.

\[1\] Federal Communications Commission, Space Bureau, “Memorandum Opinion and Order and Authorization,” DA 26-1273, adopted and released 25 November 2026. Used for authorization scope, six nominal orbital shells, backup/emergency TT&C frequency ranges, deployment milestones and disposal conditions. Official order: https://docs.fcc.gov/public/attachments/DA-26-1273A1.pdf

\[2\] NASA Small Spacecraft Systems Virtual Institute, “State-of-the-Art: In-Space Propulsion,” section 4.0. Used for electric propulsion and Hall-effect thruster background and flown propellant examples. https://www.nasa.gov/smallsat-institute/sst-soa/in-space_propulsion/

\[3\] Orekit project, official documentation and propagation architecture. Used as an example of a replaceable high-fidelity orbital propagation library with numerical integration and force models. Use release-matched documentation rather than development/staging pages. https://www.orekit.org/

**Table 50. Specification note**

| **Specification status: v1.2 is a revised engineering draft. Review comments have been dispositioned in Appendix E. The document is not an approved performance baseline until Phase 0 measurements, reference hardware, capacity limits, provisional thresholds and remaining author decisions are ratified.** |
|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
