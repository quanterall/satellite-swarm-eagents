# Navigation uncertainty: formations planned from estimated states

7 December 2026, host A, through the engine's interface at 600x. Code: `swarm_nav` (the measurements),
`swarm_navfilter` (the estimate), the formation manager (`swarm_formations`). Run parameter `navigation`: `exact`
(default, as before), `dgnss`, `gnss`. Suggested by two external reviews: until now the managers read exact states.

## Correction (8 December 2026): the gnss failure was the wall timer, not the navigation

The finding below ("formation keeping within 30 m needs relative navigation of the dgnss order") does not hold. The
gnss runs that failed were made while the formation manager acted on a wall-time tick. In repeatable runs (default
since 0.4.0; [repeatability.md](repeatability.md)) the manager acts at the clock's steps, and the same case keeps
the formations near the limit. Three formations of ten beside 1,000 satellites, J2 and drag, 25 h, 600x:

| gnss-like navigation | Worst / at the end | Report (checks the end) |
|---|---|---|
| main (7154425), wall timer, two runs | 130.0 m / 25.1 m; 130.2 m / 31.9 m | pass; fail |
| main and this change, repeatable | 29.9 m / 26.1 m | pass |
| repeatable, five formations (other planes, other draws of the errors) | 32.2 m / 29.3 m | pass |
| repeatable, eight formations | 33.9 m / 27.5 m | pass |
| dgnss-like, repeatable (for comparison) | 30.8 m / 27.2 m | pass |

So with gnss-like errors the worst error is at the 30 m limit (once a little above it), as with dgnss-like ones; the
130 m peaks came from the wall-timer mode. Why that mode hurt gnss so much more than dgnss is not established. (The
run parameter `seed` does not change the navigation errors, which are drawn per satellite and time; the formation
count was varied instead.)

**The estimator, after an external review:**
- **Least squares by QR** (Householder, on the Jacobian itself) in place of the normal equations, which square the
  condition number (positions in metres and velocities in m/s in one state). The formations' results did not change:
  identical to the millimetre in the gnss case above. A test recovers a badly scaled problem (a cubic over two orbits,
  columns from 1 to 10^12) to 10^-14.
- **A covariance for each estimate** (`swarm_navfilter:fit_physics_cov/5`): the fit's (J'J)^-1 scaled by its residual
  variance, carried to the present by the fit's own propagation. With independent white noise it is honest: over 30
  fits the normalised position error squared (NEES) averages 2.67 (3 expected) and the reported along-track sigma is
  0.376 m against the errors' spread of 0.364 m (a test). With the engine's navigation errors, which are correlated in
  time, it is somewhat optimistic. The manager now reports `nav_nees_pos_mean`, `nav_nees_pos_out95` and
  `nav_sigma_pos_m`:

| Repeatable, J2 and drag, 25 h | Reported position sigma | Actual error (RMS) | Mean NEES (3 if honest) | Beyond the 95% bound (5% if honest) |
|---|---|---|---|---|
| gnss, three formations | 0.648 m | 0.693 m | 3.96 | 9.6% |
| gnss, five formations | 0.655 m | 0.716 m | 3.64 | 8.9% |
| gnss, eight formations | 0.663 m | 0.713 m | 3.67 | 8.5% |

  The covariance is used for nothing yet. Not yet: measurement delays.

**A misfire under gnss, measured again** (three formations of ten, the first's member misfiring at 6 h, 2.5 cm/s; J2
and drag, 25 h, repeatable):

| | Exact states | gnss-like navigation |
|---|---|---|
| the misfired formation's peak | 683.7 m at 6.2 h | 683.7 m at 6.2 h |
| back under 30 m | 11.5 h | 11.8 h |
| at the end | 21.2 m | 21.1 m |
| fits used / rejected | — | 403 / 2 |

The weak point listed below ("an uncommanded burn is not detected well": 689 m against 363 m with exact states)
does not hold any more: with gnss the manager recovers as it does with exact states. The fit's residual test rejects
the fits that straddle the misfire (2 of 405), and the manager plans from the readings until the window has moved past
it. The peak is the controller's recovery from the kick itself, the same with perfect knowledge. A dedicated
detector was designed (a fit over the window's recent third against the whole window's, compared through their
covariances) and not built: on this evidence it would not change the outcome.

## Correction (7 December 2026): measured again with the real J2

The results below were measured with the first J2 model, which an independent check found 820 km off after a day
([verification-pqcf.md](verification-pqcf.md)). With the full J2 force (three formations of ten, J2 and drag, 25 h):

| Navigation | Largest error at the end / worst | Navigation error, position / velocity (RMS) | Report |
|---|---|---|---|
| exact | 19.0 m / 28.1 m | — | pass |
| dgnss | 20.9 m / 30.0 m | 0.15 m / 0.26 mm/s | pass |
| gnss | **69.7 m / 131 m** | 0.65 m / 0.75 mm/s | **fail** |

The estimates are better than with the first model (the filter fits with the same force model the satellites now
really move by: 0.15 m against 0.8 m for dgnss), but with gnss errors the formations no longer stay within 30 m.

With the manager planning ahead (burns never late; phase4-formation.md): dgnss 26.1 m at the end, worst 29.5 m, pass;
**gnss 48.4 m at the end: still fail** (navigation error 0.7 m and 0.5 mm/s).

Tried for gnss, none of it reaching 30 m (25 h each, J2 and drag):

| Change | End / worst | Navigation error (velocity) |
|---|---|---|
| none (the baseline above) | 48 m / 48 m | 0.5 mm/s |
| deadbands sized to the navigation uncertainty (drift 1.9 m, ellipse 4.9 m), so the controller would not chase noise | 79 m / 86 m | 0.6 mm/s |
| a fit window of four orbits instead of two | 41 m / 130 m | 0.65 mm/s |

Wider deadbands let errors grow before they are corrected, and a longer window did not make the estimate better: the
remaining error is not noise that averaging removes. **The finding:** with this controller and these thrusters,
formation keeping within 30 m needs relative navigation of the dgnss order (0.1 m, 0.1 mm/s); gnss-like relative
errors (1 m, 1 mm/s) do not reach it. Both changes were reverted.

## The measurements (`swarm_nav`)

What a manager knows of a satellite is its true state plus two errors, drawn anew every simulated minute: a
**common** one (the same for every satellite at that minute, as GNSS receivers near each other share their errors) and
each satellite's **own**. Between two satellites close together the common error cancels, as with differential GNSS.
Synthetic values, 1-sigma per axis, of the order of filtered navigation solutions, not any receiver's:

| | absolute | relative |
|---|---|---|
| `dgnss` | 1 m, 1 cm/s | 0.1 m, 0.1 mm/s |
| `gnss` | 5 m, 5 cm/s | 1 m, 1 mm/s |

The report measures the true states; only the manager's decisions use the measured ones.

## The estimate (`swarm_navfilter`)

The manager records each member's measured position relative to the reference once a minute (two orbits kept) and
fits the member's relative orbit to them: the reference from its measured state, the member from the relative state
being fitted, both propagated **with the simulation's own force model** (two-body, J2, drag at the nominal coefficient)
to every measurement, the member's own commanded burns as pushes in its frame; Gauss-Newton from a linear
(Clohessy-Wiltshire) fit. Velocities are not measured: they come from the positions' course. A fit whose residual is
too large (an uncommanded burn) is not used; the manager then plans from the reading.

How it got there, each step measured (three formations of ten, J2 and drag, 25 h):

| Estimate | Largest error at the end / worst | Report |
|---|---|---|
| exact states (reference) | 17 m / 21 m | pass |
| gnss, the raw readings | 148 m / 154 m | fail |
| gnss, linear (CW) fit | 44 m / 64 m | fail |
| linear fit with **no** noise at all | 10 m / 46 m | the fit's own model error |
| gnss, fit with the simulation's physics | 19 m / 29 m | pass |

Two faults found on the way, both mine: the drag applied in `swarm_perturb` depended on the step's length (16 m apart
over a day for 30 s and 300 s steps), so a filter stepping between measurements disagreed with the satellites stepping
30 s; fixed in #37. And a parameter for each satellite's unknown drag (tried twice, as a free drift and as an
acceleration) made the fit worse or only dearer; it is not used.

## Results (three formations of ten, J2 and drag, 25 h)

| Navigation | Largest error at the end | Worst | Least separation | Navigation error: position / velocity (RMS) | Propellant per member per day | Report |
|---|---|---|---|---|---|---|
| exact | 17 m | 21 m | 248 m | — | 0.92 g | pass |
| dgnss | 11 m | 34 m | 247 m | 0.8 m / 1.6 mm/s | 0.93 g | pass |
| gnss | 19 m | 29 m | 247 m | 0.9 m / 1.7 mm/s | 0.93 g | pass |
| gnss, a thruster misfire | 20 m | **689 m** | 162 m | 1.0 m / 1.9 mm/s | 1.1 g | pass |

The manager's cost with the filter: ~45 ms per formation per orbit (the reference's track computed once per
formation); with exact states ~0.4 ms. At 100 formations that is ~4.5 s of one core per orbit (~1.6 h simulated, ~10 s
of wall time at 600x).

**Weak points:**
- **An uncommanded burn is not detected well.** The misfired member swung out to 689 m (363 m with exact states):
  the fit was rejected only once and mostly absorbed the misfire, so for a while the manager planned from a wrong state.
  A test of the residual against the expected noise per measurement (not one threshold over the whole window), or a
  shorter window after a jump, should catch it.
- The navigation error in the engine (~1.7 mm/s) is larger than in an offline check with the same noise and J2 only
  (0.44 mm/s); with drag each satellite's own coefficient is unknown to the fit.
- Delayed and missing measurements are not modelled; there is no covariance yet (it is the next step: collision
  probability).
