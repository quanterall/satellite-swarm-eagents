# Verification of the orbital physics against PQCF

`bench/pqcf_reference` checks the engine's orbital physics against an independent reference: the Taylor-series
integrator of [PQCF](https://github.com/quanterall/pqcf) (`pq_jet`, arbitrary precision, 20 digits here), Quanterall's
framework for scientific computation. Only PQCF's pure-Erlang `pq_jet` and `pq_mp` are used, compiled from a PQCF
checkout (`PQCF_DIR`); PQCF is not a dependency of the engine, and arbitrary precision stays out of the simulation.

```sh
PQCF_DIR=~/pqcf bench/pqcf_reference/run.sh     # a few minutes; exits 2 when a check exceeds its limit
```

It is a **regression gate**: every check has a limit (an engineering threshold with a margin over what is measured,
not a physical accuracy guarantee), and the run fails when one is exceeded. Its manifest records the commit and
whether the code differed from it (`uncommitted_changes`, `uncommitted_paths`; the run archive itself is not
counted). Numbers are published only from runs on committed code.

## The checks and the current results

Run of 8 December 2026 on commit `2d7ca29`, PQCF `889c7b7`, no uncommitted code
([history/pqcf-reference-20261208-114306](history/pqcf-reference-20261208-114306/)); PQCF-001 to 005, 007 and 008 as
on 7 December (`8dca38d`), to the digit. One simulated day unless stated;
the engine steps 30 s, as the satellites do.

| Check | What | Worst | Limit | |
|---|---|---|---|---|
| PQCF-001 | two-body; 400, 600, 1,200 km; equatorial, 0.9 rad, polar, retrograde (2.6 rad) | 52 µm | 0.1 mm | pass |
| PQCF-002 | the full J2 force, the same 12 orbits | 10.8 cm (400 km, polar; 5.9 cm at 600 km, 0.9 rad) | 25 cm | pass |
| PQCF-003 | a formation member's position relative to its reference, 1 km apart, J2 | 0.046 mm | 1 mm | pass |
| PQCF-004 | convergence, J2, 600 km: steps of 10 / 30 / 60 / 300 s | 0.7 mm / 5.9 cm / 5.9 cm / 5.9 cm | 25 cm | pass |
| PQCF-005 | J2's energy (kinetic plus the potential with J2) kept by the engine, 12 orbits | relative drift 9e-11 | 1e-9 | pass |
| PQCF-006 | J2 and drag across the density table's bands: an orbit from 380 to 620 km (crossing the edges at 400, 450, 500 and 600 km twice an orbit); circular orbits on the edges at 450 and 500 km | 11.9 cm (380-620 km); 7.3 cm and 6.3 cm on the edges | 25 cm | pass |
| PQCF-007 | J2 and drag, 470 km (the density's exponential integrated by the reference too), 30 / 300 s steps | 6.9 cm / 6.9 cm | 25 cm | pass |
| PQCF-009 | J2, J3 and J4 about the Earth's pole of 2027-01-01 (0.15 degrees from the J2000 axis), the 12 orbits (added 8 December) | 11.0 cm | 25 cm | pass |
| PQCF-008 | a 600 s burn under J2 (0.05 N, Isp 1,500 s, 800 kg), the reference integrating gravity, J2 and thrust together with the falling mass | 8 µm after the burn, 8 mm after a day | 5 cm | pass |

What they show:
- **Two-body motion** (the exact Kepler propagation) agrees to tens of micrometres a day on every orbit.
- **J2** agrees to centimetres a day, a formation's relative motion to hundredths of a millimetre. The convergence is
  clean fourth order (from 30 s to 10 s steps the error falls 83 times; 3⁴ = 81).
- **Drag** inside the fourth-order splitting (whose middle step runs backwards in time) converges like J2 alone: the
  same 6.9 cm with 30 s and 300 s steps.
- **A burn** (thrust by RK4 within the splitting) agrees with the reference that integrates every force together.
- **Drag across the density bands** (PQCF-006, added 8 December after an external review): on an orbit crossing four
  band edges twice an orbit, 11.9 cm a day, where J2 alone on the same orbit is 8.7 cm off. The bands meet continuously
  (the density on either side of each edge agrees to four digits), and the engine's substeps take the band at their
  own altitude. For this the reference switches band exactly where the orbit crosses an edge: each 60 s segment that
  ends in another band is cut at the crossing, found by bisection to a millisecond. (A first reference that took each
  fixed segment's starting band was itself the error: 36 cm with 60 s segments, and still moving by 5 cm between 20
  and 10 s. With the exact switch, 60 s and 30 s segments agree to under 10 µm.)
- Not checked: higher gravity terms than J2, which the engine does not model; a time-varying atmosphere.

## How it started: the first J2 model was wrong

The first check (7 December 2026, three comparisons at one orbit) found the engine's first J2 model, published in
0.2.0 and 0.3.0, **820 km off along the track after a day** (57 km after 2 h), and a formation member's relative
position 85 m off. That model applied J2's secular rates to the osculating orbit, whose semi-major axis differs by
kilometres from the mean one that sets the motion along the orbit. Satellites, debris and managers all used it, so the
simulation was consistent with itself but did not have the Earth's real J2. It was replaced (0.3.1) by the full force,
integrated with the exact two-body motion by splitting: kick-drift-kick, composed to fourth order (Yoshida); first
with substeps of up to 60 s, which the convergence check above found 94 cm off a day for long steps, now up to 30 s.
The results measured with the first model were measured again (phase5-perturbations.md, phase6-navigation.md,
phase4-formation.md).
