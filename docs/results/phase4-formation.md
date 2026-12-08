# Formation flying: satellites keeping relative orbits (SFF-001, SFF-002)

6 December 2026, host A, under `bench/guard.sh`. Code: `swarm_relative` (relative motion), `swarm_formation` (the
controller), harness `bench/formation`. Run: [history/formation-20261206-161920](history/formation-20261206-161920/).
Suggested by two external reviews of the public repository: until now a "cluster" was a management group (its
satellites thousands of kilometres apart) and the "formation" goal only aligned mean altitude.

## What is new

- **A formation is not a cluster.** It has its own id, a reference satellite (the chief) and members, each with a
  target relative orbit; its satellites need not share a management cluster.
- **`swarm_relative`:** the chief's RTN frame (radial, along-track, normal), a satellite's relative position and
  velocity in it, the Clohessy–Wiltshire solution, natural relative orbits (projected circular orbits: an ellipse
  around an along-track place, a circle seen along the radial) and the two "centres" that tell whether a satellite
  drifts (x_c) and where along the track its motion is centred (y_c). Checked against exact two-body motion: at 1 km
  the Clohessy–Wiltshire prediction agrees to under 5 m over an orbit, and a drift of 10 m in x_c moves the satellite
  −3π·10 m an orbit, as it should.
- **Curvilinear coordinates.** Straight RTN axes misread kilometres of along-track separation: a satellite 3.2 km
  behind on the very same orbit lies about 0.7 m "above" the chief's tangent and seems to drift ~27 m an orbit. A first
  run controlled the formation in straight axes and its errors grew with the members' distance along the track
  (59–61 m at ±3.2 km); the controller was "correcting" a drift that was not there. The formation is now measured
  along the orbit (the difference of the radii, the arc along it, the arc out of its plane), which removes this.
- **`swarm_formation`:** the targets are natural relative orbits, which need no thrust once reached. (The satellites'
  thrusters, 0.05 N on 800 kg, could not hold an arbitrary fixed radial or cross-track offset against the orbital
  dynamics; formations such as TanDEM-X use such relative orbits for the same reason.) Once an orbit the formation's
  manager plans, for each member:
  - its drift and place: two along-track burns of the same sign half an orbit apart, giving it the drift that brings it
    back in about two orbits;
  - its ellipse: two along-track burns of opposite sign half an orbit apart, timed by the ellipse error;
  - its cross-track motion: one normal burn, timed the same way.
  Every burn is a command to the satellite, through its checks and the Safety Validator.

## Results (24 simulated hours, beside a constellation of 1,000)

The chief at 600 km; members on projected circular orbits.

| Case | Members | Error to target: RMS / max | Smallest separation | Burns | Propellant |
|---|---|---|---|---|---|
| SFF-001: three satellites | 2 at ±1 km, ellipses of 300 m | **0.8 m / 1.4 m** | 699 m | **0**: the natural relative orbits held | 0 |
| SFF-002: ten satellites | 8 in a line at ±0.8–3.2 km (ellipses of 200 m) and 1 circling the chief at 500 m | before the disturbance ≤ 1.1 m; at the end 0.7–1.0 m (4.4 m for the one at 500 m) | 116 m | 14 (all for the disturbed member), none refused | 3.25 g |

**The disturbance** (SFF-002): at 6 h a thruster misfire on one member, a 320 s prograde burn (about 2.5 cm/s).

| | |
|---|---|
| detected (its error above 30 m) | 30 minutes after |
| largest error | 350 m |
| back under 30 m | 6.8 hours after |
| back under 3 m | about 9 hours after |
| its error at the end of the 24 hours | 0.85 m |

The error without control grows slowly (three satellites: 0.06 m an hour, from what the linear model leaves out), so
the controller acts only beyond its deadbands; it spent its burns on the member that needed them.

## Reconfiguration and leader failure (SFF-003, SFF-005)

Run: [history/formation-20261206-165949](history/formation-20261206-165949/). The ten satellites as a line again,
but on **helices**: the cross-track motion a quarter of an orbit out of phase with the radial (`beta = alpha + pi/2`).

**Why helices.** In a projected circular orbit the radial and cross-track motions are in phase, so a satellite at zero
radial offset is also at zero cross-track offset; two satellites sharing an along-track place can meet. Moving the
targets straight from the line to a ring passed **within 10 m** halfway: the separation check, made on the whole plan
before it starts, refused it. With helices (as TanDEM-X flies; "E/I-vector separation") the radial and cross-track
motions are never zero together, and the same change keeps at least 119 m everywhere.

**SFF-003, line to ring** (a ring of ellipses of 1.2 km around the chief, the phases kept):

| | |
|---|---|
| plan checked before it started | at least 119 m between targets at every stage (limit 100 m) |
| the change | the targets moved over 36 orbits (58 h), from 6 h |
| least separation measured | **119 m** |
| tracking error while the targets moved | up to 290 m (the satellites lag their moving targets) |
| after the change | within 9 m some 15 h after its end; **2.2–6.8 m** at 96 h |
| burns | 938 accepted; 43 refused as `conflicting_burn` (a burn due while the previous one still ran, sent later) |
| propellant | 0.74 kg for the nine members (up to 96 g one), mostly the cross-track growth from 200 m to 1.2 km (~1.1 m/s each) |

Two earlier attempts failed and are in the history: over 6 orbits the cross-track change asked for single burns of
nearly five hours, which the Safety Validator refused (`burn_too_long`); over 12 orbits, with burns capped, the burns
lasted up to a quarter of an orbit, the controller's timing (which assumes short pushes) no longer held, errors reached
1 km and the separation fell to 74 m. Burns are now capped at 0.09 m/s (~24 minutes); a burn due while the previous one
runs waits for it; and a large change is made slowly: with weak thrusters it has to be.

**SFF-005, the chief lost:** at 6 h the chief's propulsion fails and it is taken as lost. The member nearest the
centre becomes the reference; every target is re-expressed relative to it (for these relative orbits that is exact:
the difference of two of them is again one), so the formation keeps its shape **with no burn**: the members stayed
within **3.8 m** of their new targets to the end. The old chief, now uncontrolled, never came closer than **252 m** to
any of them.

## Formations in the engine, and many at once

The engine has a scenario `formation` ([API.md](../API.md)): formations of a reference and members on helices, each in
a plane of its own, with their own manager (`swarm_formations`). Measured through the interface at 600x, beside a
constellation of 1,000, formations of 10, the first formation's member misfired at 3.3 h:

| Formations | Satellites | Manager: planning per formation per orbit | Manager: one sampling round | Rate kept | Undisturbed formations: largest error |
|---|---|---|---|---|---|
| 1 | 1,010 | 0.32 ms | 0.24 ms | 599x | (none undisturbed) |
| 10 | 1,100 | 0.20 ms | 2.1 ms | 599x | 2.3 m |
| 100 | 2,000 | 0.21 ms | 20.8 ms | 612x | 2.3 m |

The manager's work grows linearly: at 100 formations it is some 2% of one core at 600x. The disturbed member was
back within 30 m about 6 hours after the misfire, settled to ~5 m later; the undisturbed formations needed no burn.
Their report: `pass` on every criterion.

A bug found on the way (the second of its kind in this project): at 600x the clock moves while the manager reads its
satellites one after another, and a member read 30 s after the reference appeared 226 km away. Every state is now
brought to one common time before it is compared, as in the conjunction screening.

## Formations that move, in the engine (asked for by a visualisation client)

Run parameters `relocate_*` and `reshape_*` ([API.md](../API.md)). One formation of ten at 600 km, beside 100
satellites, 1,800x, measured through the interface:

**Relocation: 5 km ahead over 24 orbits** (from 3 h):

| Perturbations | Formation's error on the way (largest) | Arrived | Overshoot | Members' error at the end | Propellant, all ten |
|---|---|---|---|---|---|
| none | 12 m | 45.7 h (planned 41.7 h) | to 5,083 m, settled 5,028 m | 5 m | 24 g |
| J2 + drag | 36 m | 45.4 h | to 5,087 m, settled 5,049 m | 18 m | 52 g |

The reference drifts to its moving slot target (a feed-forward offset of its mean orbit and the usual correction), and
every member makes the reference's burns at the same moments; the formation keeps its shape. Under drag the slot is
held from then on, so the formation burns against drag continually. A first version counted those formation-wide burns
as the members' own pending ones, so the members were never corrected individually (40 m, fail); fixed.

**Reshaping: line → ring over 36 orbits** (from 3 h; no perturbations):

| | |
|---|---|
| plan checked first | at least 119 m between targets on the way |
| tracking error while the targets move | up to ~580 m (the harness: 290 m) |
| done (every member within 30 m) | 78.7 h, 17.6 h after the planned end (the harness: 32 h after) |
| at 100 h | 6.7 m; report `pass` |
| least separation measured | 109 m |
| propellant | ~92 g a member |

A feed-forward (the offset of each member's mean orbit that drifts it at its target's rate) is kept: without it the
separation fell to 78 m. The engine's tracking during the change is worse than the harness's; the difference was not
found. Three faults on the way, all mine: the samples measured against targets up to an orbit old; the drift learning
ran while the targets moved; a postponed burn waited its own duration (up to 25 minutes) instead of a minute, breaking
the timing of burn pairs.

## Minimum separation enforced (after an external review)

An external review pointed out that the separation was checked only on a reshape's plan, sampled 72 times an orbit,
and measured only at each 10-minute sample: a closer approach between samples was not ruled out, and nothing stopped a
burn that would bring two members close during a maneuver.

- **The plan check refined:** every local minimum of the sampled distance is refined to the true closest approach
  (golden-section search), as the conjunction screening does. A test places the closest approach halfway between two
  samples and finds it to within 0.5 m.
- **A check before the burns** (the formation's own: the satellites' Safety Validator does not know the formation).
  Before a member's new burns are commanded, the next 1.5 orbits of every member are predicted from their relative
  states, the burns already scheduled and the new ones (Clohessy-Wiltshire, each burn as a push a minute). When two
  would come within 100 m and a member's new burns make it closer than without them, that member's burns are held for
  this orbit (`formation_burn_refused`) and planned again the next. When it is not the new burns' doing, they are
  kept and the prediction is reported (`formation_separation_predicted`).
- **Measured continuously:** at each sample, each pair's least distance over the 10 minutes since the last one (every
  60 s, refined exactly below 300 m), not only the distance at the sample.

**The test:** line → ring in 12 orbits instead of 36 (too fast for these thrusters: the reshape does not finish in the
run), one formation of ten, no perturbations:

| | Least separation (continuous) | Burns held | Report `separation_kept` |
|---|---|---|---|
| without the check | **24 m** | — | fail |
| with the check | **112 m** | 1 (it would have come to 73 m), and one prediction of 74 m not caused by new burns | pass |

In normal flying (three formations, J2 and drag, a misfire) the check stayed silent, and the report passes. Its cost:
at 100 formations of ten under J2 and drag the rate held (598x); the manager now takes ~11 ms per formation per
orbit (most formations burn every orbit under J2, so most are checked) and ~100 ms per sampling round of all 100 (it
was 0.2 ms and 21 ms): about a fifth of one core at 600x.

Not yet: the prediction uses the linear relative motion (no J2 in it); the reference itself is assumed not to burn
(its relocation burns are made by every member alike).

## Formations with eagent owners (7 December 2026)

With `owners: eagent` the formation scenario gives every formation satellite a full eagent instance as its owner, and
each formation an eagent instance of its own that its satellites depend on (as on a cluster's).

- **What stays with the formation's manager:** the routine formation keeping (several burns per member per orbit),
  as a standing procedure, like station keeping. Sending each through an agent and an approval would wreck its timing.
- **What the owners see:** each member's `formation_error_m` is one of its owner's metrics (normal up to 30 m), next
  to battery, temperature, propellant and altitude; eagent's own monitor alerts when a member is out of place and has
  the alert analysed.
- **What needs the owners:** a relocation or a reshape of the whole formation. The manager asks every satellite's
  owner agent (`FORMATION-MANEUVER ...`); the agent checks its satellite and sends `formation_consent` through the
  satellite's API, which waits in eagent's approvals for its human owner (here a scripted operator); the maneuver
  starts when every owner consented, and is refused after two orbits without (`formation_maneuver_refused`, naming
  the missing). Events `formation_consent_requested`, `_given`, `_complete`; `/formations` shows `consent`.

Measured (one formation of six, 100 satellites, 600x, the model a scripted stand-in, approvals after 120 s):

| | |
|---|---|
| misfire on a member at 3.3 h | its owner's eagent monitor opened an alert on `formation_error_m` (237–657 m in the runs), analysed it, and closed it after the recovery |
| relocation asked at 12.07 h | six owner agents ran, six consents went through eagent's approvals; complete at 12.24 h (about 10 simulated minutes; the approvals waited 300 s, not 120, as the operator acts at the manager's tick, five simulated minutes at 600x) |
| the relocation | started at once; 2 km in 8 orbits, done at 30.5 h, members within 5 m, 25 g of propellant; report `pass` |
| misfire alone, with owners and without | the same recovery (6.7 m and 7.9 m at 16.7 h) |

Two faults of mine on the way:
- A satellite sent its readings to its owner only within its report to its cluster manager; a formation's satellites
  have none, so their owners had no readings at all (the agents answered "battery undefined" and declined). The
  readings no longer depend on a cluster manager.
- **A deadlock:** the manager ran the scripted operator in its own process; approving a consent made eagent call the
  satellite's API, which called the manager to record it, which was busy approving: each waited five seconds, and the
  formation had no burns for some five simulated hours (a misfired member reached 878 m). Consents are now recorded in
  a table the manager reads at its tick.

Not yet: the real model (the stand-in shows eagent's path, not a model's judgement); runs are not exactly repeatable
(the misfire's peak was 353 m in one run and 654 m in another with the same settings, burns being timed against the
wall-clock tick); a relocation started while a member is still recovering sets it off again (a second excursion to
508 m): the manager should wait for the formation to be in place.

## Correction (7 December 2026): relocation under the real J2

The relocation results above under J2 and drag were measured with the first J2 model, which an independent check
found 820 km off after a day ([verification-pqcf.md](verification-pqcf.md)). With the full J2 force: 5 km in 24 orbits,
arrived at 5,027 m in 40 h, but the members were **89 m** from their places at arrival and **40 m** at the end of the
50 h run: the report failed (`formations_kept`). Without perturbations the relocation is unchanged (within 5 m).

**Found and fixed (the same day):** the manager planned at the whole orbit just past, so burns due before the present
started late (at 1,800x a tick is a sixth of an orbit). It now plans a quarter orbit before the coming whole orbit,
from the states extrapolated to it: every burn comes after the present. The same relocation then arrived at 5,004 m
in 41.9 h with the members within 27 m, 24 m at the end: **pass**. After arrival the formation's
reference slid back some 100 m in 8 h (to 4,895 m): proportional control alone left it short of its slot against
drag. The slot's place now has the same integral action as the members' places (learned within 100 m of it): the
same relocation ends 21.7 m off, and after arrival the reference comes back towards its slot (4,912 m, then 4,956 m)
instead of sliding away. In a faster move (2 km in 6 orbits) it held 1,983-1,997 m, where it had slipped to 1,966 m.

## Leader failure in the engine (8 December 2026)

What the harness did for SFF-005 (above) the engine's manager now does itself, for any formation. When a reference's
telemetry shows a propulsion fault (or its lifecycle leaves active service), the member nearest the centre becomes the
reference. The targets are re-expressed relative to it (`swarm_formation:rereference/2`) with no burn, and the members'
drift offsets are made relative to it too. Its navigation fits start again, the old and new reference's pending burns
are dropped, and the formation's slot moves to the new reference's centre. The old reference, uncontrolled, stays in
the separation checks (the history's and the guard's before each burn). Run parameter `chief_failure_at_s` fails the
first formation's reference's propulsion; the manager is not told and finds it from the telemetry.

Measured: three formations of ten beside 1,000 satellites, 600x, repeatable, the first formation's reference failing at
6 h, 24 simulated hours. In both runs the manager made `form-001-m09` the reference.

| | No perturbations | J2 and drag |
|---|---|---|
| members' largest error after the switch, worst / at the end (24 h) | 7.1 m / 5.4 m | 38.4 m (at 12 h) / 11.7 m |
| the undisturbed formations, worst | 6.3 m | 30.7 m (at 12 h) |
| least separation after the switch (the lost reference included) | 249.9 m | 249.95 m |

Under J2 and drag the switched formation's peaks are a few metres above the others' for some 8 hours after the switch
(the drift offsets relearning the differential drag relative to the new reference), and after 16 h it is no worse than
they are. The undisturbed formations themselves come to 30.7 m once, at 12 h, above the 30 m the report checks (it
checks the errors at the end: pass).

Not measured: the switch with eagent owners (consent for a later maneuver would come from the new reference's owner),
during a relocation or reshape, or with navigation errors.

## Not yet

- ~~Perturbations~~: done, see [phase5-perturbations.md](phase5-perturbations.md) (J2 and drag; formations within 30 m).
- **Navigation uncertainty:** the controller reads exact states.
- ~~Reconfiguration and leader failure in the engine~~: done (reshape, relocation; leader failure above), and formations with eagent owners (above).
- **Minimum separation** is checked on the plan before a reconfiguration and measured after; it is not a constraint
  of each burn (the Safety Validator does not know the formation).
- **A faster reconfiguration** needs a controller for long, low-thrust burns (this one assumes short pushes), or
  tracking the moving targets with feed-forward instead of lagging them.
