# Perturbations: the Earth's flattening (J2) and atmospheric drag

6–7 December 2026, host A, through the engine's interface at 600x. Code: `swarm_perturb`, used by `swarm_physics`
(every coasting interval and every burn step), the formation manager (`swarm_formations`) and the conjunction
screening (`swarm_conj`). Run parameter `perturbations`: `none` (default, as before), `j2`, `j2_drag`.

## Correction (7 December 2026): the J2 model was wrong, results measured again

Checked against an independent reference ([verification-pqcf.md](verification-pqcf.md): PQCF's arbitrary-precision
integration of the full J2 force), **the first J2 model, described and measured below, was 820 km off along the track
after a day** (it applied J2's secular rates to the osculating orbit, whose semi-major axis differs by kilometres from
the mean one). J2 is now the full force, integrated to fourth order: about 6 cm a day from the reference at this
orbit (11 cm at worst over 12 orbits), a formation member's relative position within 0.05 mm (the PQCF checks). The sections below this one describe and measure the first model;
they are kept as they were. Measured again with the full force (physics model version 4):

| Three formations of ten, 1,000 satellites, 25 h, 600x | First model (below) | Full J2 force |
|---|---|---|
| J2: largest error at the end / worst | 12.8 m / 22.1 m | 18.2 m / 26.8 m, pass |
| J2 + drag: the same | 10.1 m / 19.6 m | 19.0 m / 28.1 m, pass |
| J2 + drag, a misfire: misfired member's peak; the end | 363 m; pass | 684 m; 20.9 m at the end, pass |
| burns; propellant per member per day (J2 + drag) | 512; 0.92 g | 606; 1.37 g |
| 100 formations of ten: rate; undisturbed worst | rate held | 598x held; 37.4 m |
| collision scenario (one object) | pass | pass (six passes maneuvered, all resolved) |

**What the controller needed.** At first the formations failed under the full force (worst 353 m, 820 burns), though
without any burn the members stayed within 14 m. Under the full force a member's relative state oscillates within
each orbit (its drift offset x_c by ±9 m); the manager planned at the first tick after each orbit, a point of the
orbit that crept forward by up to a tick every orbit, and read the creep as a drift. It now plans at whole orbits
from the formation's start, with the states taken at that instant. (Averaging the centres over an orbit was tried as
well and made it worse; it was removed.)

## The model

- **J2, secular, first order** (the first model; replaced, see the correction above). Over a step the orbit plane turns about the Earth's axis at the nodal regression rate
  (−3/2 n J2 (Re/p)² cos i) and the satellite advances along its orbit at the J2-corrected rate. Short-period terms are
  left out. Tested against the analytic rate: the node regresses within 1% of it over a day. The result does not depend
  on the step (10 s to 30 min give the same state to the centimetre).
- **Drag.** An exponential atmosphere by altitude (bands of Vallado's table 8-4), ½ρv²B against the velocity, the
  atmosphere's rotation ignored. B = Cd·A/m = 2.2 · 4 m² / 800 kg, different per satellite within ±10% (fixed by its
  id), so satellites flying together drift apart as real ones do. Tested: a circular orbit at 450 km decays within 10% of
  the analytic rate over a day.
- The physics model reports itself as version 3 (`two-body+J2-secular+drag+…`, frame `ECI-J2000`) when perturbations
  are on; version 2 and frame `ECI-J2000-twobody` without, as before.

## Formations under perturbations

Three formations of ten (lines on helices) beside 1,000 satellites, 25 simulated hours, no disturbance:

| Perturbations | Largest error at the end | Worst at any time | RMS at the end | Smallest separation | Burns (refused) | Propellant per member per day | Report |
|---|---|---|---|---|---|---|---|
| none | 2.7 m | 6.9 m | | 250 m | 18 (0) | 0.004 g | pass |
| J2 | 12.8 m | 22.1 m | 7.4 m | 248 m | 453 (27) | 0.93 g | pass |
| J2 + drag | 11.7 m | 21.5 m | 6.4 m | 248 m | 484 (33) | 0.92 g | pass |

With perturbations the formations need control all the time, as real ones do; they stay within the 30 m limit.

**How it got there (each step measured, in the order found):**

1. **Burns skipped J2.** The first runs had perturbations only in coasting: a satellite skipped J2's advance while it
   burned, ~8 km in a 24-minute burn. The formations fell apart (110 km, 900 burns). Burns are perturbed now (a test
   checks that a burning satellite keeps pace with a coasting one).
2. **The targets lagged.** They moved at the two-body mean motion; with J2 the reference advances ~0.07% faster. They
   now move at the reference's own rate (`swarm_perturb:u_rate/2`).
3. **Differential J2.** A member's cross-track motion means a slightly different inclination (~2e-5 rad), and J2 moves
   orbits of different inclination along the track at different rates: ~4 m an hour, uncontrolled. As real formations
   do, each member gets a small offset of its mean altitude that cancels it (measured at placement by flying both for two
   orbits: −0.9 to +2 m).
4. **The manager misread the states.** It brought every satellite to one common time with two-body motion; under J2 a
   satellite runs ~5.6 m/s ahead of that, so satellites read a step apart seemed tens of metres off (peaks of 170 m), and
   the controller corrected errors that were not there. The extrapolation is perturbed now; so are those of the
   conjunction screening (the satellites, the debris objects, and the reference for "back in its slot").
5. **Burns started late.** Due burns were found every 500 ms of wall time, at 600x five simulated minutes, and started
   when found: up to 19° of orbit late. They are now sent ahead with their exact start time.
6. **The drift offset goes stale.** Normal burns change a member's inclination and with it the drift the offset cancels.
   Integral action on the along-track place (each orbit the offset moves by 0.6 × the place error's drift equivalent,
   within ±10 m) learns whatever steady drift is left. This took the errors from ~35 m to ~12 m.

Offline (`swarm_formation` alone, impulsive or finite burns, one member) the controller held every member within 10 m
under J2 from the start; steps 4–6 were differences between that and the engine.

**Afterwards (PR after #30):**

- **Refused burns, gone.** Two burns of one member falling due in the same round were both sent, and the satellite
  refused the second as overlapping (27–33 a day). At most one burn per satellite is sent at a time now; the other waits
  until after it. Refused: 0.
- **Integrator windup, found with the misfire.** The integral action of step 6 kept learning during a misfire's large
  error, ran its offset to the limit and overshot: the misfired member swung out to 700 m and was still 71 m off after
  25 h. It now learns only while the member is within 30 m of its place. Three formations of ten, the first's member
  misfired at 3.3 h, 25 h:

| Perturbations | Disturbed member: largest error | Back under 30 m | Undisturbed formations: worst | Burns (refused) | Report |
|---|---|---|---|---|---|
| none | 362 m | ~10–16 h after (16 m at 16 h) | 8.3 m | 66 (0) | pass |
| J2 + drag | 361 m | ~10–16 h after (12 m at 16 h) | 19.5 m | 512 (0) | pass |

(The misfire recovery is slower than before the integral action, 6.8 h to under 30 m in phase 4, with a ripple to
~45 m while the drift offset settles.)

## A correction to the drag (7 December 2026)

The drag was applied as one change of velocity at the end of each step, so the position did not feel it during the
step, and the result depended on the step's length: a day at 450 km simulated in 30 s steps and in 300 s steps ended
**16 m apart**. (The claim above that the result does not depend on the step was tested for J2 only.) It showed when
a formation's navigation filter, stepping between measurements, disagreed with the satellites, stepping 30 s.

Drag is now applied kick-drift-kick: half its change of velocity before the step's motion, half after; a burn's thrust
in the step is kept. A day in 30 s and 300 s steps now ends within a centimetre (a test checks it), and another test
checks that a burn still moves the satellite under J2 and drag (a first version of the correction lost the thrust).

Re-measured under J2 and drag with the corrected drag, as above:

| | Before the correction | After |
|---|---|---|
| three formations of ten, 25 h: largest error at the end / worst | 11.7 m / 21.5 m | 10.1 m / 19.6 m |
| burns, propellant per member per day | 484, 0.92 g | 512, 0.92 g |
| with a misfire: the misfired member's peak; undisturbed formations' worst | 361 m; 19.5 m | 363 m; 20.8 m |
| collision scenario (1,000 satellites, one object) | pass | pass |

The conclusions stand; the numbers move by a few metres. (In the collision run the object, on its elliptical orbit,
also passed several other satellites after the planned encounter: six maneuvers, all resolved.)

## Collision avoidance under perturbations

The collision scenario (1,000 satellites, 600x) passes under `j2_drag` as under `none`: conjunctions found and
resolved, misses kept above 2 km. (Under `j2_drag` two passes came below the target instead of one: the debris objects
are placed by two-body back-propagation from the planned encounter, so with perturbations the encounters are not
exactly where planned.) *Superseded by the next section: with more objects this result did not hold.*

## Collision avoidance on the same physics (8 December 2026)

Until now the screening, the avoidance planner and the placement of the debris objects predicted in two-body motion,
while under `j2` or `j2_drag` the satellites do not move that way. Measured: six objects placed by two-body motion to
pass six satellites at 3 km six hours later actually passed them at **17 to 361 km** under J2 and drag. With one
object the scenario still passed (above); with six it did not:

| Collision scenario, 1,000 satellites, six objects at 200 m, 6 h warning, 600x, J2 + drag | Before (main, e70f618) | After |
|---|---|---|
| events | 33: passes predicted below 5 km, at the pass mostly tens to hundreds of km apart (a few 4–11 km) | 6, the six planned encounters |
| maneuvers | 8, against passes that were 33 to 355 km apart at the pass (the objects, placed by two-body motion, came close to nothing) | 6, all resolved: misses 2,200–2,208 m (target 2 km, planned with 10% margin) |
| report | incomplete | pass |

Without perturbations the same run passes before and after (six resolved, 2,145–2,207 m). The coordination case (one
object, a neighbour 3.5 km ahead and one behind) makes the same decision under J2 and drag as without: both escapes
blocked, retrograde taken, the neighbour ahead joins; pass.

**What changed** (`swarm_conjunction:advance/2`: the exact two-body motion, with the run's perturbations if any; the
objects' drag at the nominal coefficient, as the satellites' differs from it by up to ±10%):

- **Debris placement** with the perturbed motion: the encounters happen where planned (the six above at 3,000 m,
  predicted and flown alike).
- **Screening:** perturbed, and each body's trajectory is computed once per pass and compared with every object
  (`screen_many/5`). Screening each object separately, as before, with the perturbed motion took 3.3 s for six objects
  and 1,000 satellites, longer than the engine can afford in a pass. Measured offline, 20 cores, six objects, a 7 h
  horizon:

  | Satellites | Two-body, each object separately (before) | Two-body, shared (after) | J2 + drag, shared (after) |
  |---|---|---|---|
  | 1,000 | 0.37 s | 0.15 s | 1.2 s |
  | 10,000 | 3.0 s | 1.0 s | 11 s |

- **Planner** (`swarm_avoid`): the burn and the coast after it with the satellites' own physics, the object's and the
  neighbours' trajectories once per plan. A test flies the planned burn with `swarm_physics` and compares the miss:
  for a pass 3 h ahead planned 2,000.1 m, flown 1,998.9 m; 6 h ahead 2,000.1 / 1,995.4 m; 24 h ahead 2,000.1 /
  2,074.2 m. The delta-v is searched on the satellite passing closest, then checked for the whole cluster (raised by a
  quarter while one falls short, at most six times; failing that searched on the whole cluster as before), and the
  cluster's own minimum distance compares stored samples (it re-propagated every satellite to every sample, minutes a
  plan with the perturbations on).
- **Burn timing.** A plan for a cluster of ten takes seconds of wall time with the perturbations on, at 600x up to an
  hour of simulated time; burns started when commanded, that much later than planned, and fell short (planned
  2,200 m, flown 1,346 to 1,682 m; the fourth plan of a pass had no time left at all). Burns now start at a time fixed
  in the plan, after a lead learned from how long the plans take (at least 120 s), and each maneuver plans from the
  clock at its own start, not the pass's. The price is delta-v: under J2 and drag at 600x 0.047–0.143 m/s against
  0.037–0.051 m/s without perturbations, a later burn needing more. (With eagent owners the agent sends its burn once
  approved, up to the lead earlier than planned: an earlier burn only widens the miss. Not measured again.)
- **The interface** reads the conjunctions from a snapshot the manager writes after each tick: a call waited for a
  pass in progress, and with the perturbations on the reads and the run's stop timed out (5 s).

**Limits.** At 10,000 satellites under J2 and drag a pass takes ~11 s of wall time, at 600x about 1.8 h of simulated
time between passes (the screening interval is 10 simulated minutes): with a 6 h warning the passes are still found,
later; not measured in the engine at that size. The delta-v cost of the lead falls with a slower simulation rate.

## Not yet

- **Short-period J2 terms, higher harmonics, a varying atmosphere** (solar activity), the atmosphere's rotation.
- **Screening at 10,000 satellites with perturbations** in the engine (offline ~11 s a pass, above).
- **Station keeping against drag** at these altitudes decays the orbit by tens of metres a day; against the 0.5 km
  tolerance it acts only after weeks of simulated time, not measured yet.
