# How far the engine's physics is from a full force model (Orekit)

8 December 2026, host A. Harness: [bench/external_comparison/orekit/fidelity.sh](../../bench/external_comparison/orekit/).
Run on commit `5647c65`: [history/orekit-fidelity-20261208-181601](history/orekit-fidelity-20261208-181601/) (two earlier runs with fewer layers, the same figures where they
overlap, are archived beside it).

[verification-pqcf.md](verification-pqcf.md) and [verification-orekit.md](verification-orekit.md) ask whether the
engine integrates its own model correctly: it does, to centimetres a day. This asks a different question: how far
is that model, the Earth as a point mass with J2 about the J2000 axis and drag in a fixed exponential atmosphere,
from the forces a satellite really feels? Orekit 13.1.10 adds them one at a time, from the same initial state, over
one day: the EIGEN-6S gravity field in the Earth-fixed frame with Earth orientation data, the Sun and Moon (DE-440),
solar radiation pressure (Cr 1.5, 4 m^2, the Earth's shadow), and drag either in the engine's own density table or
in NRLMSISE-00 driven by the recorded space weather of the epoch (2025-06-01, near the solar maximum of cycle 25).
Circular orbits at 0.9 rad; 800 kg, Cd 2.2.

## Results: position after one day

| What changes | 400 km | 550 km | 800 km |
|---|---|---|---|
| the engine against Orekit with the engine's own model (J2), the integration | 7 cm | 6 cm | 4 cm |
| J2 about the Earth's real pole instead of the J2000 Z axis | 1.1 km | 1.1 km | 1.5 km |
| the field to degree 2 (its own J2 and the equator's ellipticity, C22) | 2.0 km | 1.8 km | 1.7 km |
| the field's degrees 3–4 | **9.8 km** | **9.6 km** | **8.7 km** |
| degrees 5–8 | 5.7 km | 5.1 km | 4.2 km |
| degrees 9–70 | 1.1 km | 0.8 km | 0.2 km |
| the Sun and Moon | 84 m | 89 m | 90 m |
| solar radiation pressure | 4 m | 31 m | 3 m |
| drag in the engine's atmosphere (an effect the engine has; for scale) | 15.4 km | 1.3 km | 43 m |
| NRLMSISE-00 in place of the engine's atmosphere | 954 m | 466 m | 42 m |
| **the engine against the fullest model** (field 70x70, Sun and Moon, radiation pressure, NRLMSISE-00) | **18.3 km** | **17.0 km** | **15.2 km** |

Each row from the second on is the difference between two consecutive Orekit propagations, so it is that model's
own effect; the effects are vectors and do not add up exactly.

## What it means

- **The engine's model is 15–18 km from reality after a day in low orbit,** most of it from the gravity field beyond
  J2, above all degrees 3 and 4 (J3, J4 and their tesseral terms): about 10 km. Next come J2's axis, which the engine
  takes as the J2000 frame's Z axis though the Earth's pole has moved about 0.14 degrees since 2000 (about 1 km;
  corrected: this said "a third of a degree", the equinox's precession, not the pole's), and the atmosphere (a fixed table against a model driven by the solar activity of the day: about 1 km at
  400 km). The Sun, the Moon and radiation pressure are tens of metres.
- **The engine's own results are not affected by this as such:** every satellite, debris object and plan in a run
  moves by the same physics, and the controllers and screening were checked on it. What they mean for real
  spacecraft depends on how much of these differences their tasks feel. How much a formation's relative motion feels
  is not measured here.
- ~~Cheapest steps towards reality: J3 and J4, the pole of date, then the tesseral terms~~: corrected below. The
  degrees 3–4 row is mostly not J3 and J4.

## J2–J4 about the pole of date, added to the engine (8 December 2026)

The engine now has the perturbation modes `zonal` and `zonal_drag`: J2, J3 and J4 (EGM96) about the Earth's mean pole
of the run's epoch. Measured the same way ([history/orekit-fidelity-20261208-184341](history/orekit-fidelity-20261208-184341/), commit `719cd94`):

| After a day | 400 km | 550 km | 800 km |
|---|---|---|---|
| the engine's zonal model against Orekit's (EIGEN-6S J2–J4 in ITRF, the true pole) | **57 m** | **54 m** | **48 m** |
| J3 and J4's own effect (Orekit: J2–J4 against J2, both about the real pole) | 0.57 km | 0.47 km | 0.58 km |
| the rest of the field beyond the zonal terms to degree 4 | **16.9 km** | **15.4 km** | **13.8 km** |
| the engine with `zonal_drag` against the fullest model | 17.7 km | 15.7 km | 13.7 km |
| (with `j2_drag`, as above) | 18.3 km | 17.0 km | 15.2 km |

**The zonal model is right** (within about 50 m of Orekit's after a day, the rest being nutation and EIGEN-6S's own
constants), **but it closes little of the gap: 0.6–1.5 km of 15–18 km.** J3 and J4 are worth about half a kilometre
a day; the 10 km of "degrees 3–4" above is mostly their tesseral and sectorial terms, which depend on longitude.
The next step towards reality is therefore the Earth's rotation in the engine (the time of day of every force
evaluation), so that the tesseral terms of degrees 2–8 can be added; it is a larger change than J3 and J4 were, and it
is where the kilometres are.

## The field to degree and order 8, with the Earth's rotation (9 December 2026)

The engine now has the field the table above points to: EIGEN-6S to degree and order 8, every term, in the
Earth-fixed frame, with the Earth turning under the orbit (modes `geopotential` and `geopotential_drag`,
`swarm_geopotential`).
- **The coefficients:** generated from the same EIGEN-6S file Orekit uses (`swarm_eigen6s`).
- **The Earth's orientation:** IAU 1976 precession and IAU 2006 sidereal time. Nutation, polar motion and UT1 − UTC
  are left out.
- **The acceleration:** by Montenbruck and Gill's recursions. It agrees with the gradient of the potential computed
  from its definition to 1e-9 (a unit test).

Measured the same way ([history/orekit-fidelity-20261209-221247](history/orekit-fidelity-20261209-221247/), commit `5ccf45b`):

| After a day | 400 km | 550 km | 800 km |
|---|---|---|---|
| the engine's field against Orekit's identical one (EIGEN-6S 8x8 in ITRF, with Earth orientation data) | **57 m** | **54 m** | **48 m** |
| **the engine with `geopotential_drag` against the fullest model** (NRLMSISE-00) | **286 m** | **528 m** | **284 m** |
| the same against the fullest model with the engine's atmosphere | 1.21 km | 991 m | 326 m |
| (with `zonal_drag`, as above) | 17.7 km | 15.7 km | 13.7 km |
| (with `j2_drag`) | 18.3 km | 17.0 km | 15.2 km |

**The engine is now within a few hundred metres a day of Orekit's fullest model in low orbit,** where it was 15–18
km.
- **The model itself is right:** within about 50 m a day of Orekit's same field, the rest being nutation and the
  Earth orientation data, as for the zonal model.
- **What remains of the difference:** the atmosphere (the fixed table against the day's solar activity: hundreds of
  metres at 400 km) and the field beyond degree 8 (1.1 km at 400 km, shown above). The two partly cancel, so
  "against the fullest model" is not the sum of the rows.

**Not yet a run option.** The force depends on the time, and the predictions (screening, the avoidance planner,
the debris, formations and navigation) do not pass it yet: the engine's interface refuses these modes rather than
plan with a different Earth than the satellites fly in. That is the next step.

## The field and the frames from PQCF (10 December 2026)

The engine's own field and frames are replaced by PQCF's (github.com/quanterall/pqcf: `pq_icgem`, `pq_geopotential`,
`pq_frames`), which PQCF implemented and certified with Lean 4 at this project's request (docs/requests/).
- **The field:** before the swap, PQCF's field agreed with the engine's to 1e-16 at the reference points.
- **What PQCF adds:**
  - the annual and semi-annual terms of EIGEN-6S;
  - the full Earth orientation of the IERS Conventions (2010): IAU 2006/2000A precession and nutation, polar motion
    and UT1 − UTC from the IERS data.

  The frame's slow parts are taken at the middle of each simulated hour.

Measured the same way ([history/orekit-fidelity-20261210-083015](history/orekit-fidelity-20261210-083015/), commit `3c73808`):

| After a day | 400 km | 550 km | 800 km |
|---|---|---|---|
| the engine's field against Orekit's identical one, **with PQCF's frames** | **2.4 m** | **2.3 m** | **2.1 m** |
| (the engine's own frames, above) | 57 m | 54 m | 48 m |
| **the engine with `geopotential_drag` against the fullest model** (NRLMSISE-00) | **235 m** | **477 m** | **238 m** |
| (the engine's own frames, above) | 286 m | 528 m | 284 m |

**What the measurements show.**
- The 50 m a day was the frames the engine left out (nutation, polar motion, UT1 − UTC). With PQCF's, the engine is
  within about 2 m a day of Orekit's same field.
- What remains against the fullest model is the atmosphere and the field beyond degree 8.

**Still not a run option:** it waits for the lean-check verdicts on PQCF's `geopotential` and `frames` certificates
(written, not yet checked), and for the predictions to pass the time.

## The geopotential as a run option, and its cost (10 December 2026)

Since PR #93 every prediction passes the time of its states (screening, the planner, debris, formations, navigation),
and the run parameter `perturbations` takes `geopotential` and `geopotential_drag` (physics model version 6). The
scenarios behave as in the other modes ([geopotential-scenarios](history/)):
- the six-object case: six resolved at 2.2 km;
- the train with four hours of warning: nothing short and the satellites at least 3.46 km apart, as far as the run
  went;
- formations: as in `j2_drag` and `zonal_drag`.

**The cost.** Measured warmed up on host A, one core:

| | µs |
|---|---|
| PQCF's field, degree 8 (`pq_geopotential:accel`) | 6.9 |
| the engine's wiring (the frame and three matrix-vector products) | 1.3 |
| a satellite's 30 s step (6 force evaluations): `j2_drag` / `zonal` / `geopotential_drag` | 6.0 / 8.9 / 54.7 |

So a run in `geopotential_drag` is about 9 times slower than in `j2_drag`: the six-object case took 456 s of wall time
instead of 54 s. **A correction:** the run's notes and PR #93 said 15.6 µs a call, about 7 µs of it the wiring. That
measurement was not warmed up: it included the hour's frame parts, which a run computes once per simulated hour for all
satellites. The wiring is 1.3 µs. The cost is PQCF's field. Its speed-up is asked of PQCF (pure Erlang, about 1 µs a
call: REQUEST-2026-12-10-PQCF-geopotential-speed.md), as the project's math lives there.
