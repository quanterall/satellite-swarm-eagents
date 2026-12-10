# Request to PQCF: the Earth's gravity field and orientation, reusable and certified

*From satellite-swarm-eagents (eSE's satellite domain), 9 December 2026.*

## Why

eSE's satellites, debris and avoidance planner move by the engine's own physics. Against Orekit's full force model
it was 15–18 km off after a day in low orbit. Almost all of that is the Earth's gravity field beyond J2, as it turns
with the Earth (docs/results/fidelity-orekit.md).

To close it the engine now has the field to degree and order 8 (EIGEN-6S) with the Earth's rotation, written in
the project itself (`apps/swarm/src/swarm_geopotential.erl`, merged in PR #87). It agrees with Orekit's same field
to about 50 m a day. Measured against Orekit's fullest model it is 286–528 m off a day.

The rule for this project is that such math belongs in PQCF: implemented once, reusable, and validated with Lean 4.
So this asks PQCF for the functions below. The project will then replace its own code with calls to PQCF.

## What is needed

Every function in two paths from one specification:
- **A float path, fast.** The engine calls the field about six times per satellite per 30 s step, for up to 100,000
  satellites in one Erlang node.
- **An arbitrary-precision path** (`pq_mp`), for the references and certificates.

1. **Fully normalised associated Legendre functions** P̄nm(t) and their derivatives, for n ≤ N (N at least 8,
   better 70), by stable recurrences.
2. **The spherical-harmonic potential and its gradient in Cartesian coordinates.**
   - Inputs: GM, R, and fully normalised C̄nm, S̄nm up to N.
   - Outputs: U(r) and a(r) = ∇U(r), optionally without the point mass (n ≥ 2).
   - Method: the Cunningham V/W recursions (Montenbruck and Gill, *Satellite Orbits*, 3.2.5), so there is no
     singularity at the poles.
3. **Normalisation factors** √((2−δ₀ₘ)(2n+1)(n−m)!/(n+m)!), exactly.
4. **Rotations:** R1, R2, R3, their products and transposes.
5. **The Earth's orientation, as functions of time:**
   - the Earth rotation angle and Greenwich mean sidereal time (IAU 2006);
   - precession (IAU 1976 today; IAU 2006 better);
   - later nutation (IAU 2000A/B), polar motion and UT1 − UTC from Earth orientation data.

   The engine uses ERA, GMST and IAU 1976 precession now, without nutation or polar motion.
6. **A reader for ICGEM gravity field files** (`.gfc`, e.g. EIGEN-6S), with their time-variable terms (reference
   value, trend, annual and semi-annual parts). This is data, not math, but every user of item 2 needs it.
7. **For the Taylor integrator (`pq_jet`):**
   - item 2 as expressions, in the Earth-fixed frame turning at ω, so the system is autonomous: the Coriolis
     −2ω×v and centrifugal −ω×(ω×r) terms are polynomial;
   - the Jacobi integral of that frame, C = ½|v|² − ½|ω×r|² − U(r);
   - shared sub-expressions in jets (as straight-line programs, SS3). The degree-8 recursion written as a tree
     repeats terms many times over.

## What Lean should certify

All of these are exact identities over ℚ (with t² + s² = 1 where a sine and cosine appear), which suits
`pq_lean`'s per-result certificates:
- **Legendre functions:** for each n, m ≤ N, the recurrence's P̄nm equals the closed form (Rodrigues and
  normalisation).
- **The gradient:** for each n, m ≤ N, the Cartesian recursion's acceleration equals the gradient of the
  potential's term. These are polynomial identities in x/r², y/r², z/r² and R²/r². This is the check the project
  can only make in floats today (agreement to 1e-9 with a numerical gradient).
- **Rotations:** each is orthogonal with determinant 1, and the composed precession has as its third row the pole
  the engine uses (`swarm_perturb:pole_of/1`).
- **The time functions:** that the implemented polynomials are the published ones, coefficient by coefficient. Tests
  against SOFA's values would complement this.

## How the project will use it

- **Replace the field:** `swarm_geopotential` and `swarm_eigen6s` replaced by PQCF's field, Earth orientation and
  file reader. The engine keeps only the wiring: the run's epoch, a step's time, the perturbation modes.
- **New gate checks** (`bench/pqcf_reference`), on PQCF's arbitrary-precision path:
  - the field against the automatic gradient of the potential (`pq_jet:diff`);
  - a day's trajectory under the turning 8×8 field, PQCF's Taylor integration against the engine;
  - the Jacobi integral's drift over a day in the Earth-fixed frame, a check with no external reference.
- **The Orekit comparison** (`bench/external_comparison/orekit/fidelity.sh`) run again on PQCF's field, expecting the
  same 50 m a day.

## Other math in the project that could move to PQCF

Written in the project, tested against PQCF's integrator and Orekit, but not formally verified:
- **Two-body motion:** Kepler's equation and the universal-variable propagation (`swarm_orbit`).
- **The zonal terms** J2–J4 about a pole (`swarm_perturb`), and the fourth-order Yoshida splitting of the coast.
- **Burns:** RK4 integration of thrust with mass flow (`swarm_physics`).
- **Relative motion:** the curvilinear Hill frame and its conversions (`swarm_relative`), and the formation targets
  (helices, `swarm_formation`).
- **Navigation:** least squares by Householder QR with the covariance (`swarm_navfilter`).
- **Collision probability:** a 2-D Gaussian integral over the hard-body disc (`swarm_pc`).
- **Screening:** the closest approach by golden-section search (`swarm_conjunction`).

If PQCF takes these on, the project will move to them in the same way.
