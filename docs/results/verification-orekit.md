# Verification against Orekit

8 December 2026, host A. Harness: [bench/external_comparison/orekit](../../bench/external_comparison/orekit/).
Run on commit `7fddfe1`, no uncommitted code:
[history/orekit-comparison-20261208-175504](history/orekit-comparison-20261208-175504/) (an earlier run on `f5c82f2`,
with a deprecated Orekit constructor since replaced, gave the same figures to the digit:
[history/orekit-comparison-20261208-175426](history/orekit-comparison-20261208-175426/)).

The engine's orbital physics was already checked against PQCF, Quanterall's own arbitrary-precision integrator
([verification-pqcf.md](verification-pqcf.md)). This is a second, external reference:
[Orekit](https://www.orekit.org/) 13.1.10, an established open-source astrodynamics library (Java, Hipparchus 4.0.3),
used as a high-accuracy numerical integrator (Dormand-Prince 8(5,3), position tolerance 1e-6 m). It is the first
step of the external comparison programme ([bench/external_comparison](../../bench/external_comparison/README.md)).

## The same problem in both

| | Engine | Orekit, set to match |
|---|---|---|
| Gravity | mu 3.986004418e14, exact Kepler motion | the same mu, numerical |
| J2 | the full J2 force about the frame's Z axis, J2 1.08262668e-3, Re 6,378,137 m | `J2OnlyPerturbation` with the same constants, its body frame the inertial frame itself |
| Drag | 1/2 rho v^2 Cd A / m (Cd 2.2, A 4 m^2, m 800 kg); rho from one exponential band (1.585e-12 kg/m^3 at 450 km, scale 60.828 km) on a sphere; the atmosphere not rotating | `DragForce` with `IsotropicDrag` and `SimpleExponentialAtmosphere` on a sphere of radius Re in the inertial frame (so not rotating) |
| Steps | 30 s, as the satellites take them | adaptive, to 1e-6 m |

The cases are the PQCF gate's where Orekit has the same force model: two-body and J2 on 12 orbits (400, 600 and
1,200 km; equatorial, 0.9 rad, polar, retrograde 2.6 rad), and J2 with drag at 470 km. Across the density table's
bands (PQCF-006) is not compared: Orekit's exponential atmosphere has one band.

## Results, after one simulated day

| | Engine against Orekit | Engine against PQCF (the gate) |
|---|---|---|
| two-body, 12 orbits | 57 µm at worst | 52 µm |
| J2, 12 orbits | 10.79 cm at worst (400 km, polar) | 10.79 cm |
| J2 and drag, 470 km | 6.88 cm | 6.89 cm |
| a 600 s burn under J2 (0.05 N, Isp 1,500 s, 800 kg, along the velocity): at its end / after a day | 7.6 µm / 8.4 mm | 8 µm / 8.2 mm |
| a formation member's position relative to its reference, 1 km apart, J2 | 0.050 mm | 0.046 mm |

(The burn and the formation, added the same day: [history/orekit-comparison-20261208-181148](history/orekit-comparison-20261208-181148/), commit `4de3cc0`, the other figures
the same to the digit. In Orekit the burn is a `ConstantThrustManeuver` along the velocity, the TNW frame's T axis,
the mass falling with g0 9.80665 as in the engine; the formation is the reference and the member propagated apart and
compared in the reference's curvilinear frame, as PQCF-003 does.)

**What it shows.** The engine is about as far from Orekit as from PQCF. Case by case, its distance from the one and
from the other differ by at most 34 µm, against distances of up to 10.8 cm. So the two references, independent of
each other (a Java double-precision integrator and an arbitrary-precision Taylor integrator), agree with each other
far more closely than either does with the engine, and the engine's error is its own: the centimetres a day of its
30 s fourth-order splitting. (This bounds how far apart Orekit and PQCF can be seen to differ through the engine; it
is not a direct distance between their states.)

## Not compared

- Drag across the density table's bands: Orekit's exponential atmosphere has one band (PQCF-006 checks it).
- Orekit's own richer models (gravity fields beyond J2, the Sun and Moon, solar radiation pressure, an atmosphere
  that rotates and varies): the engine does not have them, and comparing with them would measure the missing models,
  not the integration. That comparison would show how far the engine's simplified physics is from a full force
  model, a different question.
