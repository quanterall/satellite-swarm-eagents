# Collision probability: deciding with uncertain orbits

7 December 2026, host A, through the engine's interface at 600x. Code: `swarm_pc` (the probability), the collision
manager (`swarm_conj`). Suggested by an external review: the screening used exact positions, with no covariance.

## The model

- **What the engine knows of an object** is its catalogued orbit: the true one with an error drawn once per object,
  1-sigma `object_sigma_m` along the track (0.2 of it radially, 0.4 across: along-track errors dominate, as in real
  catalogues). The error is the uncertainty **at the encounter**: drawn there and carried back to the epoch. (Drawn at
  the epoch, a 60 m radial error changed the period and grew over six hours into kilometres along the track: a first
  run had catalogued misses of 4.7 km for true ones of 200 m.) Screening, probability and maneuvers use the catalogued
  orbit; the true one judges the outcome (`true_miss_m`).
- **The probability** (`swarm_pc`): at the closest approach, the miss and the combined covariance (the object's, in its
  own frame, and the satellite's navigation error) are projected onto the encounter plane, and the relative position's
  density is integrated over a disc of the combined hard-body radius (`hard_body_m`, 10 m). With the radius much smaller
  than the uncertainty the density is nearly constant over the disc (the small-object approximation; it overstates
  when the two are comparable). Tested against closed forms.
- **The decision** (`decision`): `miss` (as before: maneuver when the predicted miss is below `target_m`) or
  `probability` (when the probability is above `pc_threshold`, 1e-4 by default; the maneuver then aims at the miss that
  brings it under the threshold whatever the direction, and at least `target_m`). The report judges by probability in
  that mode, and in every mode checks with the true orbits that no pass came within the hard-body radius
  (`no_collision`).

## The comparison

1,000 satellites, six objects (one per shell) placed to pass their satellite at the planned miss six hours ahead;
`object_sigma_m` 300 where the decision is made with uncertainty. Each cell is **one run of six objects**: the
counts are small and show the kind of difference, not its rate.

| Planned miss | Exact miss decides | Catalogued miss decides (300 m error) | Probability decides (300 m error) |
|---|---|---|---|
| 200 m | 6 of 6 maneuvered; every true miss ≥ 2.07 km | 6 of 6 maneuvered; true misses down to 1.66 km (4 under 2 km) | 3 of 6 maneuvered; 3 left at 200 m (probability under 1e-4) |
| 1 km | 8 maneuvers (14 passes: the objects met other satellites later too); least true miss 1.97 km | 6 maneuvered; least 1.51 km | none; the passes stayed at ~1 km |
| 3 km | none | none | none |

No true pass came within the 10 m hard body in any run.

What it shows:
- **With an uncertain catalogue, a miss-distance rule still maneuvers** (it sees 200 m as 100–600 m), but plans from
  the wrong orbit: the true misses after the maneuver fall short of the 2 km it aimed at.
- **A probability rule maneuvers far less.** With 300 m of uncertainty and a 10 m body, a 1 km pass has a probability
  far below 1e-4, and even 200 m passes stay just under it in half the cases (9.9e-5 in one): the probability of an
  actual hit is small when the uncertainty is large ("probability dilution"). Fewer maneuvers is the point of the
  rule; whether 1e-4 with these numbers is acceptable is a policy decision, not this simulation's.

Not yet: the covariance does not grow with time to the encounter (a fixed uncertainty at the encounter); the
satellite's own error is its navigation's absolute error, isotropic; one realization per object; the avoidance planner
still predicts the object in two-body motion.

## An uncertainty that grows with the time to the encounter (8 December 2026)

Until now each object's catalogue error had one sigma, whatever the time to its encounter. Run parameter
`object_sigma_growth_mps` (g, default 0): predicted t seconds ahead, the along-track 1-sigma is sqrt(sigma^2 + (g t)^2).
The catalogued orbit also carries an extra along-track error (one normal draw per object, times g t), which shrinks
as the encounter comes, as fresh tracking would make it. So the predictions move and the probability changes from
pass to pass. Each event shows the `object_sigma_along_m` its last assessment used, and `pc_max`.

Measured, six objects planned at 200 m, 6 h warning, decision by probability (threshold 1e-4), sigma 300 m, 600x,
repeatable:

| | Fixed sigma | Growing, 0.05 m/s (6 h ahead: ~1.1 km) |
|---|---|---|
| passes maneuvered | 3 of 6 | 3 of 6 |
| when the three were planned | at detection (0.02 h) | 0.02 h, **0.68 h, 1.35 h** |
| their true misses | 1.76–2.21 km | 1.63–1.86 km |
| the three not maneuvered (probability under 1e-4 throughout) | true miss 200 m | true miss 200 m |

Early on, a larger uncertainty spreads the probability thin (dilution). Two passes started under the threshold
(7.6e-5 and 9.1e-5) and crossed it only as the encounter came and the uncertainty shrank, so their maneuvers came
later. With sigma 200 m no pass crossed the threshold in either mode. There the planned miss is nearly radial, the
radial sigma is 0.2 of the along-track one, and a 200 m radial miss with 40 m of radial uncertainty is improbable to
hit; the true passes stayed at 200 m. Both are properties of deciding by this probability at this threshold, not
errors. An API test checks the sigma's growth (618 m three hours ahead at 0.05 m/s and 300 m).

Not yet: the radial and cross-track parts growing too (only the along-track one grows); a covariance from an orbit
determination instead of a model; the satellites' own covariance (their navigation error enters as a constant).

