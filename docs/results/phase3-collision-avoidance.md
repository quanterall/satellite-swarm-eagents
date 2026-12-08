# Collision avoidance for a cluster of 10

6 December 2026, host A, under `bench/guard.sh`. Code: `swarm_conjunction` (screening), `swarm_avoid`
(the cluster's maneuver), harness `bench/collision_avoidance`. Runs: `collision-avoidance-20261206-070555`
(1,000 satellites, 12 planes per shell so that a plane holds whole clusters of 10) and
`collision-avoidance-20261206-070614` (10,000, 72 planes per shell). The light owners are used, no eagent
and no model.

(These runs are two-body. Since 8 December the screening, the planner and the objects move with the run's
perturbations when they are on: [phase5-perturbations](phase5-perturbations.md#collision-avoidance-on-the-same-physics-8-december-2026).)

## What a run does

1. **A debris object** (no thrust, two-body) is placed so that it passes **200 m** from one satellite of a
   cluster of 10, crossing its path at about 52°, a given warning time from now.
2. **Screening:** every satellite against the object over the warning time plus an hour. A satellite
   whose radial band (perigee to apogee) does not meet the object's within the threshold (5 km) is not
   propagated at all; the others are sampled every 60 s and every local minimum is refined
   (golden-section search). Satellites are screened in parallel.
3. **Plan:** one delta-v along the flight direction for all 10 satellites of the cluster, so they change
   their period alike and keep their spacing: the least delta-v for which every one passes the object by
   at least **2 km**, each predicted with its burn integrated by the physics and the coast after it
   screened. Checked: the least distance within the cluster over the window, and new close approaches with
   the other satellites of the plane. Every burn must end before the closest approach.
4. **Commands:** the cluster's manager commands each burn with its own id and epoch; each passes the
   satellite's own checks and the Safety Validator. A refusal that waiting cannot change (failed thruster,
   a burn beyond the policy's limits) is escalated to the manager at once; any other is planned again for
   that satellite from its current state and sent again every 20 simulated minutes, until 30 minutes
   before the closest approach, then escalated.
5. **The miss distance is measured from the satellites' actual states** just before the closest approach:
   what the physics made of the burns, not what the plan predicted.
6. **After the pass** the opposite burn stops the drift; the offset from where each satellite would have
   been without any maneuver is measured.

## Results, 1,000 satellites

| Case | Warning | Delta-v (each) | Burn | Threatened satellite's miss: without → actual | First commands | Retries | Unresolved, escalated | Offset after the pass | Propellant used (each, both burns) |
|---|---|---|---|---|---|---|---|---|---|
| nominal | 24 h | 8.6 mm/s | 137 s | 200 m → **2,000 m** | 10 accepted | 0 | none | 2.2 km | 0.93 g |
| short | 2 h | 129 mm/s | 2,064 s | 200 m → **2,000 m** | 10 accepted | 0 | none | 3.2 km | 14 g |
| propulsion (the threatened satellite's thruster has failed) | 24 h | 8.6 mm/s | 137 s | 200 m → **200 m** | 9 accepted, 1 refused: `propulsion_fault` | 0 | **the threatened satellite, escalated at once** | 2.2 km (the other 9), 0 (it) | 0.93 g |
| battery (the threatened satellite's battery too low at first) | 24 h | 8.6 → 9.0 mm/s | 137 → 144 s | 200 m → **2,000 m** | 9 accepted, 1 refused: `insufficient_power` | 3 (refused at 20 and 40 min, accepted at 60 min, once recharged in sunlight) | none | 2.2 km | 0.95 g |

- Screening took 3–19 ms; the radial filter left out 944 of the 1,000 satellites (other shells).
  Planning took 0.6–1.0 s.
- **The actual miss matched the plan** to within a metre in every case that moved: the plan predicts
  with the same physics the satellites run.
- The cluster's least internal distance stayed at 3,083 km (the 10 satellites spread around a plane of
  about 20); no new close approach with the plane's other satellites.
- **Warning time decides the cost**: 2 hours instead of 24 needed 15 times the delta-v and the propellant,
  and a 34-minute burn (the low-thrust thruster, 0.05 N on 800 kg).
- In the battery case each new plan needed a little more delta-v as the time left shrank
  (8.55, 8.70, 8.99 mm/s).
- **Propulsion: the cluster moved without the satellite that was threatened.** The plan moves all 10 to
  keep the formation; with one unable to burn, the other 9 moved for nothing and the formation is now
  2.2 km out of shape. A better plan for that case: move only those that need it, or hold the others.

## Results, 10,000 satellites

| Case | Screening | Left out by the radial filter | Close approaches found (< 5 km) | Plan | Threatened satellite: without → actual |
|---|---|---|---|---|---|
| nominal (24 h) | 112 ms | 9,460 of 10,000 | 6 | 1.3 s | 200 m → 2,000 m |
| short (2 h) | 21 ms | 9,460 of 10,000 | 1 | 0.7 s | 200 m → 2,000 m |

**At 10,000 the object also comes close to satellites of other clusters**: within 24.8 hours, besides
the target, one satellite of another plane at 1,466 m (below the 2 km target), and four more between
2.6 and 4.5 km. The screening found them; **this test plans only for the target's cluster, so the
1,466 m pass was not acted on.** A complete system would hand every pass below the target to its own
cluster's manager.

## Bugs the test found in its own first version

- **A burn that ends after the closest approach** was judged by the coast after it, when the object had
  passed: with ten minutes of warning the planner "cleared" an unreachable target. Every burn must now end
  two steps before the closest approach (`swarm_avoid`, test `too_little_warning_test`).
- **A retry planned against the object 30 s out of date** (the clock read before the step, the
  satellites' states after it): 0.5 mm/s looked enough instead of 8.6, and the satellite passed at
  227 m. Found because the miss is measured from the actual orbits, not taken from the plan.
- **A failed thruster was retried 70 times.** Permanent refusals are now escalated at once.

## A flaw in the encounter, found later

The debris object of these runs was built at the satellite's altitude with the satellite's speed, only turned:
an orbit of the same period. Such an object meets the satellite at the same crossing point on every orbit,
each time a little further apart (about 2 km per orbit from the 200 m height difference). The planner screened
the whole window, so it cleared every one of those passes, and the misses measured above stand; but the
encounter was unrealistic, and when the engine ran the same construction (`swarm_conj`, scenario `collision`)
a dodge of one pass only brought the next orbit's pass close, and it chased them. The engine's objects now fly
1.5% faster, an elliptical orbit of another period, and pass closely once.

## Since then, in the engine (scenario `collision`)

The engine's own collision scenario (`apps/swarm_api`, `swarm_conj`; [API.md](../API.md)) has gone beyond this
harness, 6 December 2026:

- **Every threatened cluster acts:** for every pass found below the target, the threatened satellite's cluster moves,
  not only the cluster of the satellite the object was placed for (in a test with two objects, two further
  clusters moved for passes nobody had placed).
- **The threatened satellite moves first**; the rest of the cluster follows once its burn is accepted. A follower
  refused for now (a station-keeping burn running) is commanded again later.
- **Back to the slot after the pass:** three burns per satellite that moved. Measured at 1,000 satellites, 1,200x:
  1.6 m, 36 m and 84 m from where each cluster's satellites would have been without any maneuver (measured again
  and corrected on 8 December: [below](#back-to-the-slot-measured-and-corrected-8-december-2026)).
- **Station keeping** as an option, and the objects' current state in the answers.

So two items below are done in the engine but not in this harness. What stays open there: the clusters' maneuvers
are not checked against each other, and positions are exact.

## Not covered yet

- **eagent owners in the loop**: here the manager commands directly. With eagents, each satellite's
  agent would propose its burn and a person would approve it before a deadline; a late approval is a
  case of its own.
- **Every threatened cluster**, not only the target's (above).
- **A better plan when one satellite cannot move** (above), and the case where no safe maneuver exists in
  time (unit-tested, not run here).
- **Return to the exact slot:** the drift is stopped, but the satellites stay 2–3 km from their slot;
  station-keeping restores altitude, not the position along the orbit.
- **Uncertainty**: positions are exact here (two-body, no measurement error). Real screening works with
  covariances and collision probabilities.
- Perturbations (drag, J2) are not modelled anywhere in the simulation.


## Coordination between clusters (7 December 2026)

An escape drifts the cluster along its orbit, and that can bring it close to other satellites. The planner
(`swarm_avoid`) now treats the satellites near the cluster as a constraint. The engine screens them over the window,
within 20 km of any of the cluster's satellites.
- **The choice:** of the escapes that clear the object, it takes the cheapest that creates no *new* conjunction. A pass
  already below the target without a maneuver is the screening's business, not counted against the maneuver.
- **When every escape would create one:** the cheapest is taken, and the satellites in its way join it. They make the
  same burn at the same moment, commanded by their own manager, and come back to their slots with the cluster. No
  negotiation or refusal by the other manager is modelled.
- Events `conjunction_coordinated` (a rejected direction and its conflicts; a satellite that joins); the plan in
  `/conjunctions` has `neighbours_screened`, `rejected`, `joined`, `new_conjunctions`.

Measured, collision scenario, 1,000 satellites, 600x, one object:

| Neighbours | What the planner did | New conjunctions after | Report |
|---|---|---|---|
| none placed | the cheaper prograde escape would have come within 2 km of a satellite of the adjacent plane: retrograde taken instead | 0 | pass |
| one 3.5 km ahead (parameter `neighbours`) | both escapes blocked (prograde by the adjacent-plane satellite, retrograde by the neighbour): prograde, the adjacent-plane satellite joins | 0 | pass |
| one ahead and one behind | both blocked: prograde, the neighbour behind and the adjacent-plane satellite join | 0 | pass |

The first row is in the ordinary constellation with no placed neighbours: before this change the planner only reported
such a conflict. A first version counted passes that were already close without any maneuver (planes of a shell cross
at the same altitude), rejected both directions and moved 7 other satellites for nothing; fixed.

Refusal by the other manager: see [below](#when-the-other-manager-refuses-8-december-2026). (Several objects at once: six, in
[phase5](phase5-perturbations.md#collision-avoidance-on-the-same-physics-8-december-2026). The return of the satellites
that joined: next section.)

## Escapes planned side by side: a train (8 December 2026)

An external review asked for several neighbouring clusters with overlapping avoidance. The constellation's own
clusters are hundreds of kilometres apart, so their escapes cannot meet. Run parameter `object_layout` `train` makes
them meet: the threatened satellite and four more on its own orbit, 3.5 and 7 km ahead and behind, each managed alone
(a satellite of no management cluster now moves alone). Each is threatened by an object of its own, the passes two
minutes apart. Since all five share one orbit, each object passes close to several of them. The engine samples every
pair's distance at every tick (`/conjunctions` `train`, the summary's `train`).

Measured, five objects, 1,000 satellites, 600x, repeatable, 10 simulated hours:

| | No perturbations | J2 and drag |
|---|---|---|
| conjunctions found | 17 | 17 |
| resolved / escalated (passes left short of the 2 km target) | 8 / 2 (922 m, 1,003 m) | 6 / 4 (901–1,727 m) |
| the train's closest two satellites | **393 m** | 1,999 m |

**What this shows.** Each plan checks its escape against the neighbours' orbits as they are, not against the escapes
they are planning at the same time, and not against the other objects' passes. So a satellite escaping its own object
can come closer to another object's pass, which caused the escalations. Two satellites escaping at once can also drift
towards each other: 393 m.

**A fix tried and not kept.** The planner was given each neighbour's trajectory after the burn it had already been
commanded, and the other debris objects as satellites it may not come close to. That made it worse: escalations fell
to 0 and 1, but the train's closest two came to **4 m** (no perturbations) and 646 m (J2 and drag), during the escapes,
not the returns. With the other objects counted nearly every escape was blocked, the planner fell back on the escape
with the farthest close approach, and satellites joined several escapes besides their own, which no plan saw together.
Coordinating simultaneous escapes needs a design of its own: one plan per satellite at a time, or the escapes of a
neighbourhood planned together.

**A bug found by it.** A cluster's followers still busy (with a burn scheduled ahead, as every avoidance burn has been
since the burns got a planned start) were tried again in a loop that nothing could end within a tick. In a repeatable
run the clock waits for the manager, so the run froze at its first pass. They are now tried once a tick; an API test
runs a train past its maneuvers.

## When the other manager refuses (8 December 2026)

Until now a satellite in the way of an escape always joined it. Run parameter `neighbour_join`: `agree` (default, as
before) or `refuse`. With `refuse` the manager of each satellite asked to join declines (event
`conjunction_coordinated` with `refused`). The threatened cluster then plans again with that satellite unable to
move, and asks again if the new plan needs another one, at most three rounds. The planner's choice when every escape
comes close to another satellite:

1. the cheapest escape whose satellites in the way can all join;
2. failing that, the escape whose closest new approach is farthest. It is taken, and the close approach is reported
   (event `conjunction_coordinated` with `accepted_new_conjunctions`; in the plan `refused_by`, `new_conjunctions`,
   `new_conjunction_min_m`).

Measured, the case above with a neighbour ahead and one behind (1,000 satellites, 600x, repeatable):

| `neighbour_join` | Perturbations | What happened | Debris miss | New close approach |
|---|---|---|---|---|
| `agree` | none | retrograde, the neighbour ahead joins | 2,200 m | none |
| `refuse` | none | both refuse; retrograde, no one joins | 2,200 m | 1,007 m to the neighbour ahead (predicted) |
| `refuse` | J2 and drag | the same | 2,198 m | 1,053 m (predicted) |

The close approach to the neighbour is the plan's prediction, not measured at the pass. Taking it is a choice of the
lesser risk (a kilometre from a controlled satellite against 200 m from debris). An operator might decide otherwise,
and the satellites' owners are not asked. A test checks the planner's choice both ways.

## Back to the slot, measured and corrected (8 December 2026)

Measured for the first time with a satellite that joined (the case above with a neighbour ahead and one behind, 1,000
satellites, 600x, repeatable): the joined neighbour came back with the cluster, but every satellite of the cluster,
the neighbour included, ended **114.0 m** from where it would have been without any maneuver (115–116 m under J2 and
drag). Three causes, each found by a run and corrected in turn:

| Cause | Correction | Every satellite's offset after it (no perturbations / J2 and drag) |
|---|---|---|
| The return burns were made only with the screening passes, every 10 simulated minutes: each came up to 10 minutes late | at every tick, each commanded up to a minute ahead to start at its time | 53.7 m / 52.1 m |
| The four burns (away, stop, back, stop) each leave an oscillation along the track of ~4 dv/n, here ~130 m; at arbitrary times they add up | the drift back starts a whole number of orbits after the burns that started the drift: then they cancel | 26.1 m / 29.9 m |
| The drift back lasted one burn's length longer than the drift away | as long, start to start | **0.1 m / 3.1 m** (mean 2.1 m) |

(The drift away is also measured from the avoidance burns' start, which since 8 December is after their command
was accepted; the event `command_decided` carries `start_ns` now.) With six objects at once under J2 and drag the six
clusters came back within 3.1–19.3 m (means 2.0–12.4 m). An API test checks a return within 10 m. In the wall-timer
mode (`repeatable: false`) a tick is half a second of wall time, at 600x five simulated minutes, and the burns can
still come late by up to four of those minutes: not measured.
