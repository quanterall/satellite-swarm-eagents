# Verification of the orbital physics against PQCF

7 December 2026, host A. `bench/pqcf_reference` compares the engine's orbital physics with an independent reference:
the Taylor-series integrator of [PQCF](https://github.com/quanterall/pqcf) (`pq_jet`, arbitrary precision, 20
digits here), Quanterall's framework for scientific computation. Only PQCF's pure-Erlang `pq_jet` and `pq_mp` are
used, compiled from a PQCF checkout (`PQCF_DIR`); PQCF is not a dependency of the engine.

One simulated day at 600 km (inclination 0.9 rad). Positions against the reference:

| Check | The engine's model | After one day |
|---|---|---|
| two-body, circular orbit | Kepler propagation, one step / 30 s steps | 0.3 µm / 8 µm |
| two-body, elliptical (e ≈ 0.01) | the same | 0.08 µm / 13 µm |
| J2, one satellite | **J2's secular rates on the osculating orbit (as published in 0.2.0 and 0.3.0)** | **820 km** along the track (57 km after 2 h) |
| J2, one satellite | the full J2 force, second-order splitting, 60 s substeps | 268 m |
| J2, one satellite | the full J2 force, fourth-order splitting (now) | **4.7 cm** |
| J2, a formation member's position relative to its reference (1 km apart) | secular rates (0.2.0, 0.3.0) | **85 m** |
| the same | the full force, fourth order (now) | **0.03 mm** |

**What the first J2 model got wrong.** It applied J2's secular rates (the turning of the orbit plane and the faster
motion along the orbit) to the osculating orbit. The osculating semi-major axis differs by kilometres from the mean
one that sets the motion along the orbit, so the model ran at the wrong mean rate and fell behind by some 55 km an
orbit. Satellites, debris and managers all used the same model, so the simulation was consistent with itself, but
it did not have the Earth's real J2. The results published with it under `j2` and `j2_drag` (formations, navigation,
collision) were measured again with the full force (see the results pages; each says what changed).

**The model now:** the full J2 force, integrated with the exact two-body motion by splitting: over each substep of at
most 60 s, three kick-drift-kick steps with Yoshida's fourth-order weights. Drag is applied in the same kicks.
Physics model version 4.

Not checked here: drag (the atmosphere is a model of its own, not a reference to check against); the burns
(`swarm_physics_test` checks them against the rocket equation).
