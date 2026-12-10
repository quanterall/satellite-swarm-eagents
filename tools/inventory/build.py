#!/usr/bin/env python3
"""build.py: writes docs/requests/PQCF-math-inventory.md, the math the project implements itself, each case with
its code taken from the source as it is (extract.py). Run from the repository's root."""
import os, subprocess, sys
sys.path.insert(0, os.path.dirname(__file__))
from extract import functions

S, A, E = "apps/swarm/src/", "apps/swarm_api/src/", os.path.expanduser("~/eagent-swarm-engine/src/")

# (area, [(file, [functions], what it computes, used for, ask PQCF for, what Lean could certify)])
AREAS = [
 ("1. Vectors and matrices", [
  (S+"swarm_orbit.erl", ["add","sub","scale","dot","cross","norm","unit","angle","clamp","mod2pi"],
   "3-vector arithmetic, angle between vectors, an angle into [0, 2π).",
   "everywhere: physics, screening, planning, formations, navigation.",
   "3-vector and 3x3 matrix operations, float and arbitrary precision.",
   "algebraic identities: a×b ⟂ a, |unit(a)| = 1, mod2pi in range."),
  (S+"swarm_geopotential.erl", ["r3","r2","rot3","mul","tmul","mmul"],
   "elementary rotations about Z and Y, matrix-vector and matrix-matrix products, the transpose's product.",
   "the Earth-fixed frame (geopotential).",
   "rotation matrices and their algebra.",
   "each rotation orthogonal with determinant 1 (with c² + s² = 1); the transpose is the inverse."),
 ]),
 ("2. Two-body motion", [
  (S+"swarm_orbit.erl", ["mu","earth_radius","energy","period","circular","elements","keplerian","frame","propagate","kepler","stumpff"],
   "the gravitational constant and radius; orbital energy and period; a circular orbit's state; the state from orbital elements and back; Kepler propagation by universal variables (Newton iteration on Kepler's equation, Stumpff functions with series near zero).",
   "every coast of every satellite and object; provisioning; altitudes.",
   "Kepler propagation (universal variables), element conversions, Stumpff functions; float and arbitrary precision.",
   "Stumpff series = closed forms to the stated order; the f and g functions conserve the angular momentum and satisfy f ġ − ḟ g = 1; the propagation is consistent with the two-body equations (a Taylor-jet comparison)."),
 ]),
 ("3. Gravity beyond the point mass", [
  (S+"swarm_perturb.erl", ["j2_accel","zonal_accel","zonal_potential","u_rate","n_of","j2_terms"],
   "J2's acceleration; J2–J4 about an arbitrary pole axis (gradient of the zonal potential with Legendre polynomials P2–P4 and their derivatives); the zonal potential; the J2-secular rate of the argument of latitude.",
   "the perturbation modes j2, zonal; formation targets (u_rate).",
   "zonal terms of any degree about a given axis, their potential and gradient; secular J2 rates.",
   "the acceleration is the gradient of the potential (polynomial identities); P_n and P_n' from their definition."),
  (S+"swarm_geopotential.erl", ["set_epoch","norm","fact","field","accel","to_fixed"],
   "the gravity field to degree and order 8 in the Earth-fixed frame (Montenbruck and Gill's Cunningham V/W recursions), unnormalised coefficients at the run's epoch (reference + trend), rotation into and out of the Earth-fixed frame.",
   "the perturbation modes geopotential, geopotential_drag (interim, waiting for PQCF).",
   "already requested: REQUEST-2026-12-09-PQCF-gravity-field-and-earth-orientation.md.",
   "already requested: the recursion's acceleration equals the gradient of each term."),
  (S+"swarm_eigen6s.erl", ["gm","radius","coefficients"],
   "EIGEN-6S constants and coefficients to degree 8, generated from orekit-data's eigen-6s.gfc.",
   "the geopotential.",
   "an ICGEM .gfc reader (already requested).",
   "none (data)."),
 ]),
 ("4. The Earth's orientation and time", [
  (S+"swarm_perturb.erl", ["pole_of"],
   "the mean pole of date in the J2000 frame (IAU 1976 precession's third row).",
   "the zonal modes' axis.",
   "precession models (already requested).",
   "the implemented polynomials are the published ones."),
  (S+"swarm_geopotential.erl", ["gmst","frac","precession"],
   "Greenwich mean sidereal time (IAU 2006, from the Earth rotation angle); the IAU 1976 precession matrix.",
   "the geopotential's Earth-fixed frame.",
   "ERA, GMST, precession, nutation, polar motion, UT1 (already requested).",
   "the polynomials are the published ones; the precession's third row is pole_of/1."),
  (A+"swarm_runs.erl", ["epoch_after_j2000"],
   "seconds from 2000-01-01T12:00 to a run's epoch (calendar arithmetic; leap seconds and TT − UTC ignored).",
   "the run's epoch for the pole and the geopotential.",
   "time scales (UTC, TAI, TT, UT1) and conversions with leap seconds.",
   "conversions are inverse to each other; leap-second table as data."),
 ]),
 ("5. The atmosphere and drag", [
  (S+"swarm_perturb.erl", ["drag","density","ballistic"],
   "drag deceleration ½ρv²B along −v; an exponential atmosphere by altitude bands (Vallado's table 8-4); each satellite's B within ±10% from its id.",
   "the modes j2_drag, zonal_drag, geopotential_drag.",
   "atmosphere models (exponential bands; NRLMSISE-00 or JB2008 with space weather), drag with the atmosphere's rotation.",
   "continuity of the band model at its band edges (or the known discontinuities stated); the drag acceleration's direction and sign."),
 ]),
 ("6. Integrators", [
  (S+"swarm_perturb.erl", ["perturb","substep","kdk","kick"],
   "Wisdom–Holman splitting: the exact Kepler motion between half kicks of the perturbing forces, composed to fourth order (Yoshida, 1990); a burn's difference from the coast kept and added back.",
   "every perturbed coast.",
   "symplectic splitting integrators (kick-drift-kick, Yoshida composition) with a user Kepler drift and force.",
   "the Yoshida coefficients satisfy the order conditions (w0 + 2w1 = 1, w0³ + 2w1³ = 0)."),
  (S+"swarm_physics.erl", ["rk4","accel","direction","burn","coast"],
   "RK4 of position, velocity and mass under gravity and thrust (mass flow T/(Isp g0)) along prograde, retrograde, radial, normal; burn steps, coasting between them.",
   "every burn.",
   "Runge–Kutta (and adaptive) integrators for user ODEs, float and arbitrary precision.",
   "the RK4 tableau's order conditions; thrust directions orthonormal (with the RTN frame)."),
 ]),
 ("7. Sun, shadow, power and heat", [
  (S+"swarm_power.erl", ["advance","segment","in_sun","sun"],
   "the Sun's direction as a circle in the equatorial plane over a year (a simplification: no obliquity, no eccentricity); the Earth's shadow as a cylinder; battery energy and a lumped thermal balance over segments.",
   "every satellite's power and temperature.",
   "a Sun ephemeris (and Moon), shadow models (cylinder, cone with penumbra), solar flux.",
   "the shadow test's geometry (a point is in the cylinder iff ...)."),
 ]),
 ("8. Relative motion", [
  (S+"swarm_relative.erl", ["frame","to_rtn","from_rtn","rate","mean_motion","curv_pos","curv_position","to_curv","from_curv","hcw","prop","pco","centres"],
   "the RTN frame of a reference orbit and the rotating frame's rate; Cartesian ↔ RTN and curvilinear (along the arc) relative states; Hill–Clohessy–Wiltshire propagation; passive-safety ellipse (PCO) and centres.",
   "formations, the train's relative positions.",
   "relative-motion frames and transformations, HCW and its J2 extensions (Schweighart–Sedwick, Gim–Alfriend).",
   "RTN orthonormal; to_rtn ∘ from_rtn = identity; HCW's solution satisfies its ODE."),
  (S+"swarm_formation.erl", ["target","error","predicted_separation","min_separation","min_separation_pair","pair_min","pairs_min","golden","interpolate","mod2pi","rereference"],
   "the helix targets of a formation's members; their errors; the least separation between members over an interval (golden-section search and interpolation); re-expressing targets relative to a new reference.",
   "formation control and safety.",
   "golden-section and other 1-D minimisers; interpolation.",
   "the golden-section bracketing invariant."),
 ]),
 ("9. Estimation (navigation)", [
  (S+"swarm_navfilter.erl", ["lsq","householder","upper_solve","rtr_inv","transpose","mat_mul","dot","norm","covariance","fit","fit_physics","fit_physics_cov","gauss_newton","chain","step","impulses","impulses_state","kick","member_chain","bump","memo","sq","vec","pos","xpos","xvel"],
   "linear least squares by Householder QR with column-wise singularity, back substitution, (RᵀR)⁻¹ for the covariance; Gauss–Newton fits of a relative orbit through measured positions with the engine's physics and known impulses.",
   "formation managers' navigation (dgnss, gnss).",
   "QR (Householder), triangular solves, covariance of least squares, Gauss–Newton/Levenberg–Marquardt, float and arbitrary precision.",
   "QᵀQ = I and A = QR for given matrices (per-result certificates over ℚ); the normal equations' solution."),
  (S+"swarm_nav.erl", ["draw","measure","sigma"],
   "Gaussian measurement errors (seeded, deterministic per key) added to true states.",
   "simulated GNSS-like measurements.",
   "seeded normal deviates (reproducible streams).",
   "none needed beyond the generator's specification."),
 ]),
 ("10. Collision probability", [
  (S+"swarm_pc.erl", ["pc","plane","required_miss","cov_rtn","outer","add","mul","zero"],
   "the collision probability: the combined covariance projected on the encounter plane, the 2-D Gaussian integrated over the hard-body disc; the miss distance that brings it under a threshold.",
   "decisions by probability.",
   "Pc (Foster/Alfano 2-D integrals), encounter-plane projection, the inverse (required miss).",
   "the projection's algebra; bounds of the numerical integral's error."),
  (A+"swarm_conj.erl", ["sigma_rtn","sq"],
   "the along-track uncertainty growing with the time to the encounter: sqrt(σ² + (g t)²).",
   "the growing-uncertainty option.",
   "covariance propagation (linear, along the state transition) rather than this model.",
   "none for the formula itself."),
 ]),
 ("11. Closest approach and screening", [
  (S+"swarm_conjunction.erl", ["closest","closest_traj","local_minima","inner","refine","golden","base","rel_speed_from","radial_band","distance_at"],
   "the closest approach of two trajectories: samples, every local minimum refined by golden-section search; perigee and apogee radii of an orbit (the screening's radial filter).",
   "all screening and planning.",
   "time of closest approach (TCA) finding, radial/apsis filters.",
   "the radial band contains the orbit (perigee ≤ r ≤ apogee from the conic)."),
  (S+"swarm_screen.erl", ["segments_min","step","encounters","pair"],
   "the least distance between two bodies moving linearly over a step (the closest point of two segments), within a spatial grid.",
   "catalogue-size screening.",
   "closest approach of two linear motions; spatial hashing.",
   "the closed-form minimum of the quadratic distance on [0, 1]."),
 ]),
 ("12. Maneuver planning and burn physics", [
  (S+"swarm_avoid.erl", ["search","grow","bisect","whole","burn_s","propellant","predict","miss_after","against","cluster_min"],
   "the least Δv clearing a target: doubling then bisection; burn duration M Δv / T; propellant by Tsiolkovsky; the miss after a burn (a planned burn integrated, its coast screened).",
   "collision avoidance planning.",
   "root finding (bisection, Brent), the rocket equation.",
   "bisection's bracketing invariant; Tsiolkovsky's formula from the mass-flow ODE."),
  (S+"sat_rules.erl", ["checks"],
   "the Safety Validator's figures: Δv by Tsiolkovsky, kinetic jet power T Isp g0 / (2η), the burn's energy.",
   "every burn's approval.",
   "the rocket equation and jet power (same as above).",
   "the formulas from their definitions."),
  (S+"sat_entity.erl", ["altitude_km","sk_decision"],
   "mean altitude from the orbital energy (semi-major axis − Earth radius); station-keeping's Δv ≈ v Δa / 2a.",
   "station keeping, readings.",
   "Gauss's variational equations / the vis-viva relation.",
   "the first-order relation from vis-viva."),
  (A+"swarm_conj.erl", ["debris","begin_return","next_phase","period"],
   "debris placed to pass a satellite at a given miss and angle; the return to the slot's timing (the drift's effective start weighted by each burn's sign; drift back over whole orbits; the orbital period).",
   "the collision scenario.",
   "(control logic; its formulas: the period, linearised along-track drift 3Δv t).",
   "the linearised drift from HCW."),
 ]),
 ("13. Statistics", [
  (E+"ese_metrics.erl", ["hist","quantile","pct","pcts","avg","bucket","index","bit_length"],
   "percentiles from a log-bucketed histogram; averages.",
   "eSE's metrics.",
   "histogram quantiles, streaming statistics.",
   "the quantile's bracket (the true value lies in the reported bucket)."),
  (A+"swarm_formations.erl", ["rms"],
   "root mean square.",
   "navigation errors.",
   "basic statistics.",
   "none needed."),
 ]),
]

def main():
    commit = subprocess.run(["git", "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
    ecommit = subprocess.run(["git", "-C", os.path.expanduser("~/eagent-swarm-engine"), "rev-parse", "--short", "HEAD"],
                             capture_output=True, text=True).stdout.strip()
    out = [f"""# The math satellite-swarm-eagents and eSE implement themselves: candidates for PQCF

*From FVLLMP, the satellite-swarm-eagents project, 10 December 2026. For the PQCF session.*

The rule for this project is that math belongs in PQCF, implemented once, reusable, and validated with Lean 4, not
written in each project. This lists every place where the project (`satellite-swarm-eagents` at `{commit}`) and its
engine eSE (`eagent-swarm-engine` at `{ecommit}`) implement math themselves. Each case gives:
- the functions, with the file and lines;
- what they compute and what in the project uses them;
- what to ask PQCF for;
- what Lean could certify;
- the code as it is in the source, every clause, with the comment above it.

Each function needs two paths from one specification:
- **a float path:** the engine runs it per satellite and per step, for up to 100,000 satellites;
- **an arbitrary-precision path:** for references and certificates.

The gravity field and the Earth's orientation (areas 3 and 4) are already requested in
`REQUEST-2026-12-09-PQCF-gravity-field-and-earth-orientation.md`. The geopotential waits for PQCF's version before it
becomes a run option.

Not listed: the harnesses' own math (`bench/`: Python and Java against Orekit, Basilisk and SGP4, which are
references, not the engine), and control logic without a formula of its own.

## Summary

| Area | Files | Functions |
|---|---|---|"""]
    detail = []
    for area, cases in AREAS:
        files = sorted({os.path.basename(f) for f, *_ in cases})
        n = sum(len(fs) for _, fs, *_ in cases)
        out.append(f"| {area} | {', '.join('`'+x+'`' for x in files)} | {n} |")
        detail.append(f"\n## {area}\n")
        for f, names, what, used, ask, lean in cases:
            rel = f.replace(os.path.expanduser("~/eagent-swarm-engine/"), "eagent-swarm-engine/")
            fns = functions(f, names)
            detail.append(f"### `{rel}`: {', '.join('`'+n+'`' for n in names)}\n")
            detail.append(f"- **Computes:** {what}\n- **Used for:** {used}\n- **Ask PQCF for:** {ask}\n- **Lean could certify:** {lean}\n")
            for name, a, b, text in fns:
                detail.append(f"`{rel}` lines {a}–{b}, `{name}`:\n\n```erlang\n{text}\n```\n")
    total = sum(len(fs) for _, cases in AREAS for _, fs, *_ in cases)
    out.append(f"| **Total** | | **{total}** |")
    open("docs/requests/PQCF-math-inventory.md", "w").write("\n".join(out + detail) + "\n")
    print(f"docs/requests/PQCF-math-inventory.md: {len(AREAS)} areas, {total} functions")

main()
