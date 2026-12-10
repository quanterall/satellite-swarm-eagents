# The math satellite-swarm-eagents and eSE implement themselves: candidates for PQCF

*From FVLLMP, the satellite-swarm-eagents project, 10 December 2026. For the PQCF session.*

The rule for this project is that math belongs in PQCF, implemented once, reusable, and validated with Lean 4, not
written in each project. This lists every place where the project (`satellite-swarm-eagents` at `ffb2545`) and its
engine eSE (`eagent-swarm-engine` at `165af83`) implement math themselves. Each case gives:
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

## Status (10 December 2026)

Moved to PQCF, its math certified with Lean 4 there; the code below is the project's former own:
- **Areas 3 and 4, the gravity field and the Earth's orientation:** `pq_geopotential`, `pq_frames`, `pq_icgem`,
  `pq_timescales` (PRs #91, #93).
- **Phase M1:** areas 1, 2, 3b and 6.
  - vectors: `pq_vec3`;
  - two-body motion: `pq_kepler`;
  - the zonal terms and rates: `pq_zonal`;
  - the integrators: `pq_integrators`, and `pq_rocket:mass_flow`.

  The M1 reference points regenerated from the new code agree with the former code's to 5.8e-14 relative.

Still the project's own, waiting for the swap: M2 (relative motion, closest approach, root finding, burn physics), M3
(least squares, collision probability, Sun and shadow, statistics) and M4 (the atmosphere and drag). PQCF has
implemented and certified all of them.

## Summary

| Area | Files | Functions |
|---|---|---|
| 1. Vectors and matrices | `swarm_geopotential.erl`, `swarm_orbit.erl` | 16 |
| 2. Two-body motion | `swarm_orbit.erl` | 11 |
| 3. Gravity beyond the point mass | `swarm_eigen6s.erl`, `swarm_geopotential.erl`, `swarm_perturb.erl` | 15 |
| 4. The Earth's orientation and time | `swarm_geopotential.erl`, `swarm_perturb.erl`, `swarm_runs.erl` | 5 |
| 5. The atmosphere and drag | `swarm_perturb.erl` | 3 |
| 6. Integrators | `swarm_perturb.erl`, `swarm_physics.erl` | 9 |
| 7. Sun, shadow, power and heat | `swarm_power.erl` | 4 |
| 8. Relative motion | `swarm_formation.erl`, `swarm_relative.erl` | 24 |
| 9. Estimation (navigation) | `swarm_nav.erl`, `swarm_navfilter.erl` | 29 |
| 10. Collision probability | `swarm_conj.erl`, `swarm_pc.erl` | 10 |
| 11. Closest approach and screening | `swarm_conjunction.erl`, `swarm_screen.erl` | 14 |
| 12. Maneuver planning and burn physics | `sat_entity.erl`, `sat_rules.erl`, `swarm_avoid.erl`, `swarm_conj.erl` | 17 |
| 13. Statistics | `ese_metrics.erl`, `swarm_formations.erl` | 9 |
| **Total** | | **166** |

## 1. Vectors and matrices

### `apps/swarm/src/swarm_orbit.erl`: `add`, `sub`, `scale`, `dot`, `cross`, `norm`, `unit`, `angle`, `clamp`, `mod2pi`

- **Computes:** 3-vector arithmetic, angle between vectors, an angle into [0, 2π).
- **Used for:** everywhere: physics, screening, planning, formations, navigation.
- **Ask PQCF for:** 3-vector and 3x3 matrix operations, float and arbitrary precision.
- **Lean could certify:** algebraic identities: a×b ⟂ a, |unit(a)| = 1, mod2pi in range.

`apps/swarm/src/swarm_orbit.erl` lines 156–156, `add`:

```erlang
add({A, B, C}, {D, E, F}) -> {A + D, B + E, C + F}.
```

`apps/swarm/src/swarm_orbit.erl` lines 157–157, `sub`:

```erlang
sub({A, B, C}, {D, E, F}) -> {A - D, B - E, C - F}.
```

`apps/swarm/src/swarm_orbit.erl` lines 158–158, `scale`:

```erlang
scale(K, {A, B, C}) -> {K * A, K * B, K * C}.
```

`apps/swarm/src/swarm_orbit.erl` lines 159–159, `dot`:

```erlang
dot({A, B, C}, {D, E, F}) -> A * D + B * E + C * F.
```

`apps/swarm/src/swarm_orbit.erl` lines 160–160, `cross`:

```erlang
cross({A, B, C}, {D, E, F}) -> {B * F - C * E, C * D - A * F, A * E - B * D}.
```

`apps/swarm/src/swarm_orbit.erl` lines 161–161, `norm`:

```erlang
norm(V) -> math:sqrt(dot(V, V)).
```

`apps/swarm/src/swarm_orbit.erl` lines 162–162, `unit`:

```erlang
unit(V) -> scale(1.0 / norm(V), V).
```

`apps/swarm/src/swarm_orbit.erl` lines 132–133, `angle`:

```erlang
angle(Cos, true) -> math:acos(clamp(Cos));
angle(Cos, false) -> 2 * math:pi() - math:acos(clamp(Cos)).
```

`apps/swarm/src/swarm_orbit.erl` lines 131–131, `clamp`:

```erlang
clamp(X) -> max(-1.0, min(1.0, X)).
```

`apps/swarm/src/swarm_orbit.erl` lines 134–139, `mod2pi`:

```erlang
%% into [0, 2pi); within 1e-9 of 2pi is 0 (rounding, not a different angle)
mod2pi(X) ->
    P = 2 * math:pi(),
    Y = math:fmod(X, P),
    Z = case Y < 0 of true -> Y + P; false -> Y end,
    case Z > P - 1.0e-9 of true -> 0.0; false -> Z end.
```

### `apps/swarm/src/swarm_geopotential.erl`: `r3`, `r2`, `rot3`, `mul`, `tmul`, `mmul`

- **Computes:** elementary rotations about Z and Y, matrix-vector and matrix-matrix products, the transpose's product.
- **Used for:** the Earth-fixed frame (geopotential).
- **Ask PQCF for:** rotation matrices and their algebra.
- **Lean could certify:** each rotation orthogonal with determinant 1 (with c² + s² = 1); the transpose is the inverse.

`apps/swarm/src/swarm_geopotential.erl` lines 138–139, `r3`:

```erlang
%% frame rotations (a vector's coordinates in a frame turned by A)
r3(A) -> {{math:cos(A), math:sin(A), 0.0}, {-math:sin(A), math:cos(A), 0.0}, {0.0, 0.0, 1.0}}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 140–140, `r2`:

```erlang
r2(A) -> {{math:cos(A), 0.0, -math:sin(A)}, {0.0, 1.0, 0.0}, {math:sin(A), 0.0, math:cos(A)}}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 142–144, `rot3`:

```erlang
rot3(A, {X, Y, Z}) ->
    C = math:cos(A), S = math:sin(A),
    {C * X + S * Y, -S * X + C * Y, Z}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 146–146, `mul`:

```erlang
mul({R1, R2, R3}, V) -> {dot(R1, V), dot(R2, V), dot(R3, V)}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 148–150, `tmul`:

```erlang
%% the transpose's product (P is a rotation: its inverse)
tmul({{A, B, C}, {D, E, F}, {G, H, I}}, {X, Y, Z}) ->
    {A * X + D * Y + G * Z, B * X + E * Y + H * Z, C * X + F * Y + I * Z}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 152–158, `mmul`:

```erlang
mmul(A, {C1, C2, C3}) ->
    {R1, R2, R3} = A,
    Cols = {{element(1, C1), element(1, C2), element(1, C3)},
            {element(2, C1), element(2, C2), element(2, C3)},
            {element(3, C1), element(3, C2), element(3, C3)}},
    Row = fun(R) -> {dot(R, element(1, Cols)), dot(R, element(2, Cols)), dot(R, element(3, Cols))} end,
    {Row(R1), Row(R2), Row(R3)}.
```


## 2. Two-body motion

### `apps/swarm/src/swarm_orbit.erl`: `mu`, `earth_radius`, `energy`, `period`, `circular`, `elements`, `keplerian`, `frame`, `propagate`, `kepler`, `stumpff`

- **Computes:** the gravitational constant and radius; orbital energy and period; a circular orbit's state; the state from orbital elements and back; Kepler propagation by universal variables (Newton iteration on Kepler's equation, Stumpff functions with series near zero).
- **Used for:** every coast of every satellite and object; provisioning; altitudes.
- **Ask PQCF for:** Kepler propagation (universal variables), element conversions, Stumpff functions; float and arbitrary precision.
- **Lean could certify:** Stumpff series = closed forms to the stated order; the f and g functions conserve the angular momentum and satisfy f ġ − ḟ g = 1; the propagation is consistent with the two-body equations (a Taylor-jet comparison).

`apps/swarm/src/swarm_orbit.erl` lines 26–26, `mu`:

```erlang
mu() -> ?MU.
```

`apps/swarm/src/swarm_orbit.erl` lines 27–27, `earth_radius`:

```erlang
earth_radius() -> ?RE.
```

`apps/swarm/src/swarm_orbit.erl` lines 144–145, `energy`:

```erlang
%% Specific orbital energy (J/kg).
energy(R, V) -> dot(V, V) / 2 - ?MU / norm(R).
```

`apps/swarm/src/swarm_orbit.erl` lines 141–142, `period`:

```erlang
%% Orbital period (s) of an orbit with semi-major axis A (m).
period(A) when is_float(A), A > 0 -> 2 * math:pi() * math:sqrt(A * A * A / ?MU).
```

`apps/swarm/src/swarm_orbit.erl` lines 78–89, `circular`:

```erlang
%% A circular orbit at AltM above the surface, inclination Inc, right ascension
%% of the ascending node Raan and argument of latitude U (radians): {R, V}.
circular(AltM, Inc, Raan, U) ->
    A = ?RE + AltM,
    Vc = math:sqrt(?MU / A),
    %% in the orbital plane, then rotated by inclination and node
    {Cu, Su} = {math:cos(U), math:sin(U)},
    {Ci, Si} = {math:cos(Inc), math:sin(Inc)},
    {Co, So} = {math:cos(Raan), math:sin(Raan)},
    R = {A * (Co * Cu - So * Su * Ci), A * (So * Cu + Co * Su * Ci), A * Su * Si},
    V = {Vc * (-Co * Su - So * Cu * Ci), Vc * (-So * Su + Co * Cu * Ci), Vc * Cu * Si},
    {R, V}.
```

`apps/swarm/src/swarm_orbit.erl` lines 147–152, `elements`:

```erlang
%% Classical elements, derived for reporting (§10.3): #{a_m, e, inc_rad}.
elements(R, V) ->
    H = cross(R, V),
    Ev = sub(scale(1.0 / ?MU, cross(V, H)), unit(R)),
    E = energy(R, V),
    #{a_m => -?MU / (2 * E), e => norm(Ev), inc_rad => math:acos(element(3, H) / norm(H))}.
```

`apps/swarm/src/swarm_orbit.erl` lines 91–129, `keplerian`:

```erlang
%% Classical (osculating) elements of the orbit through {R, V}:
%% #{a_m, e, i_rad, raan_rad, argp_rad, m_rad}, angles in [0, 2pi). Circular
%% and equatorial orbits have no defined node or perigee: the node is then
%% measured from the x axis, the perigee taken at the node (argp 0) and the
%% anomaly measured from there, so a circular orbit's position is still exact.
%% Bound orbits only ({error, not_bound} otherwise).
keplerian(R, V) ->
    Rn = norm(R), Vn2 = dot(V, V),
    H = cross(R, V), Hn = norm(H),
    Energy = Vn2 / 2 - ?MU / Rn,
    case Energy < 0 of
        false -> {error, not_bound};
        true ->
            A = -?MU / (2 * Energy),
            Ev = scale(1 / ?MU, sub(scale(Vn2 - ?MU / Rn, R), scale(dot(R, V), V))),
            E = norm(Ev),
            I = math:acos(clamp(element(3, H) / Hn)),
            Nv = {-element(2, H), element(1, H), 0.0},
            Nn = norm(Nv),
            Tiny = 1.0e-10,
            Raan = case Nn > Tiny of
                true -> mod2pi(angle(element(1, Nv) / Nn, element(2, Nv) >= 0));
                false -> 0.0
            end,
            %% the reference direction in the plane: the node, else the x axis
            Ref = case Nn > Tiny of true -> scale(1 / Nn, Nv); false -> {1.0, 0.0, 0.0} end,
            Up = unit(H),
            Arg = fun(X) -> mod2pi(math:atan2(dot(cross(Ref, X), Up), dot(Ref, X))) end,
            case E > 1.0e-9 of
                true ->
                    Argp = Arg(Ev),
                    Nu = mod2pi(math:atan2(dot(cross(Ev, R), Up) / E, dot(Ev, R) / E)),
                    Ea = 2 * math:atan(math:sqrt((1 - E) / (1 + E)) * math:tan(Nu / 2)),
                    M = mod2pi(Ea - E * math:sin(Ea)),
                    {ok, #{a_m => A, e => E, i_rad => I, raan_rad => Raan, argp_rad => Argp, m_rad => M}};
                false ->
                    {ok, #{a_m => A, e => 0.0, i_rad => I, raan_rad => Raan, argp_rad => 0.0, m_rad => Arg(R)}}
            end
    end.
```

`apps/swarm/src/swarm_orbit.erl` lines 28–28, `frame`:

```erlang
frame() -> <<"ECI-J2000-twobody">>.
```

`apps/swarm/src/swarm_orbit.erl` lines 30–52, `propagate`:

```erlang
%% The state after Dt seconds of two-body motion:
%% {ok, R, V, Iterations} | {error, {no_convergence, Iterations}}.
propagate(R0, V0, Dt) when Dt == 0 -> {ok, R0, V0, 0};
propagate(R0, V0, Dt) ->
    SqMu = math:sqrt(?MU),
    Rn = norm(R0),
    Vr0 = dot(R0, V0) / Rn,
    Alpha = 2.0 / Rn - dot(V0, V0) / ?MU,
    Chi0 = SqMu * abs(Alpha) * Dt,
    case kepler(Chi0, Dt, Rn, Vr0, Alpha, SqMu, 0) of
        {ok, Chi, Iter} ->
            Z = Alpha * Chi * Chi,
            {S, C} = stumpff(Z),
            F = 1.0 - Chi * Chi / Rn * C,
            G = Dt - Chi * Chi * Chi / SqMu * S,
            R = add(scale(F, R0), scale(G, V0)),
            Rm = norm(R),
            Fdot = SqMu / (Rm * Rn) * (Alpha * Chi * Chi * Chi * S - Chi),
            Gdot = 1.0 - Chi * Chi / Rm * C,
            {ok, R, add(scale(Fdot, R0), scale(Gdot, V0)), Iter};
        Err ->
            Err
    end.
```

`apps/swarm/src/swarm_orbit.erl` lines 54–65, `kepler`:

```erlang
kepler(_Chi, _Dt, _R0, _Vr0, _Alpha, _SqMu, ?MAX_ITER) -> {error, {no_convergence, ?MAX_ITER}};
kepler(Chi, Dt, R0, Vr0, Alpha, SqMu, Iter) ->
    Z = Alpha * Chi * Chi,
    {S, C} = stumpff(Z),
    F = R0 * Vr0 / SqMu * Chi * Chi * C + (1.0 - Alpha * R0) * Chi * Chi * Chi * S + R0 * Chi - SqMu * Dt,
    Fp = R0 * Vr0 / SqMu * Chi * (1.0 - Alpha * Chi * Chi * S) + (1.0 - Alpha * R0) * Chi * Chi * C + R0,
    Step = F / Fp,
    Chi1 = Chi - Step,
    case abs(Step) =< ?TOL * max(1.0, abs(Chi1)) of
        true -> {ok, Chi1, Iter + 1};
        false -> kepler(Chi1, Dt, R0, Vr0, Alpha, SqMu, Iter + 1)
    end.
```

`apps/swarm/src/swarm_orbit.erl` lines 67–76, `stumpff`:

```erlang
%% Stumpff functions S(z), C(z); series near zero, where the closed forms lose
%% precision.
stumpff(Z) when abs(Z) < 1.0e-6 ->
    {1/6 - Z / 120 + Z * Z / 5040, 1/2 - Z / 24 + Z * Z / 720};
stumpff(Z) when Z > 0 ->
    Sq = math:sqrt(Z),
    {(Sq - math:sin(Sq)) / (Sq * Sq * Sq), (1.0 - math:cos(Sq)) / Z};
stumpff(Z) ->
    Sq = math:sqrt(-Z),
    {(math:sinh(Sq) - Sq) / (Sq * Sq * Sq), (math:cosh(Sq) - 1.0) / -Z}.
```


## 3. Gravity beyond the point mass

### `apps/swarm/src/swarm_perturb.erl`: `j2_accel`, `zonal_accel`, `zonal_potential`, `u_rate`, `n_of`, `j2_terms`

- **Computes:** J2's acceleration; J2–J4 about an arbitrary pole axis (gradient of the zonal potential with Legendre polynomials P2–P4 and their derivatives); the zonal potential; the J2-secular rate of the argument of latitude.
- **Used for:** the perturbation modes j2, zonal; formation targets (u_rate).
- **Ask PQCF for:** zonal terms of any degree about a given axis, their potential and gradient; secular J2 rates.
- **Lean could certify:** the acceleration is the gradient of the potential (polynomial identities); P_n and P_n' from their definition.

`apps/swarm/src/swarm_perturb.erl` lines 161–166, `j2_accel`:

```erlang
%% the acceleration of the Earth's flattening beyond the point mass
j2_accel({X, Y, Z} = R) ->
    R2 = swarm_orbit:dot(R, R), Rn = math:sqrt(R2), Re = swarm_orbit:earth_radius(),
    K = -swarm_orbit:mu() / (R2 * Rn) * 1.5 * ?J2 * Re * Re / R2,
    Z2 = Z * Z / R2,
    {K * X * (1 - 5 * Z2), K * Y * (1 - 5 * Z2), K * Z * (3 - 5 * Z2)}.
```

`apps/swarm/src/swarm_perturb.erl` lines 113–132, `zonal_accel`:

```erlang
%% The zonal terms J2-J4 about the unit axis K: the gradient of the potential
%%   U_n = -mu J_n Re^n r^-(n+1) P_n(u),  u = r.K / r
%%   a_n = -mu J_n Re^n r^-(n+2) (-(n+1) P_n(u) r^ + P_n'(u) (K - u r^))
%% (degree 2 about Z is j2_accel/1 exactly; a test checks it)
zonal_accel(R, K) -> zonal_accel(R, K, [2, 3, 4]).

zonal_accel(R, K, Degrees) ->
    Rn = swarm_orbit:norm(R), Re = swarm_orbit:earth_radius(), Mu = swarm_orbit:mu(),
    Rh = swarm_orbit:scale(1 / Rn, R),
    U = swarm_orbit:dot(Rh, K),
    lists:foldl(fun({N, Jn, P, Dp}, Acc) ->
                    C = -Mu * Jn * math:pow(Re, N) / math:pow(Rn, N + 2),
                    Term = swarm_orbit:add(swarm_orbit:scale(-(N + 1) * P, Rh),
                                           swarm_orbit:scale(Dp, swarm_orbit:sub(K, swarm_orbit:scale(U, Rh)))),
                    swarm_orbit:add(Acc, swarm_orbit:scale(C, Term))
                end, {0.0, 0.0, 0.0},
                [T || {N, _, _, _} = T <- [{2, ?J2, (3 * U * U - 1) / 2, 3 * U},
                                           {3, ?J3, (5 * U * U * U - 3 * U) / 2, (15 * U * U - 3) / 2},
                                           {4, ?J4, (35 * U * U * U * U - 30 * U * U + 3) / 8, (140 * U * U * U - 60 * U) / 8}],
                      lists:member(N, Degrees)]).
```

`apps/swarm/src/swarm_perturb.erl` lines 134–140, `zonal_potential`:

```erlang
%% the zonal part of the force potential U at R (a = grad U; the energy is v^2/2 - mu/r - U)
zonal_potential(R, K) ->
    Rn = swarm_orbit:norm(R), Re = swarm_orbit:earth_radius(), Mu = swarm_orbit:mu(),
    U = swarm_orbit:dot(R, K) / Rn,
    -Mu / Rn * lists:sum([Jn * math:pow(Re / Rn, N) * P
                          || {N, Jn, P} <- [{2, ?J2, (3 * U * U - 1) / 2}, {3, ?J3, (5 * U * U * U - 3 * U) / 2},
                                            {4, ?J4, (35 * U * U * U * U - 30 * U * U + 3) / 8}]]).
```

`apps/swarm/src/swarm_perturb.erl` lines 168–175, `u_rate`:

```erlang
%% The rate at which a satellite advances along its orbit (its argument of
%% latitude), rad/s: the mean motion, and with J2 its secular correction. A
%% formation's targets move at this rate: at the two-body mean motion they would
%% lag the satellites' natural motion by ~0.07% (about a metre an orbit at 200 m).
u_rate(none, {R, V}) -> n_of(R, V);
u_rate(_, {R, V}) ->
    {N, K, CosI, Ecc2} = j2_terms(R, V),
    N + 0.75 * K * ((5 * CosI * CosI - 1) + math:sqrt(1 - Ecc2) * (3 * CosI * CosI - 1)).
```

`apps/swarm/src/swarm_perturb.erl` lines 177–180, `n_of`:

```erlang
n_of(R, V) ->
    Mu = swarm_orbit:mu(),
    A = -Mu / (2 * swarm_orbit:energy(R, V)),
    math:sqrt(Mu / (A * A * A)).
```

`apps/swarm/src/swarm_perturb.erl` lines 182–189, `j2_terms`:

```erlang
j2_terms(R0, V0) ->
    Mu = swarm_orbit:mu(), Re = swarm_orbit:earth_radius(),
    H = swarm_orbit:cross(R0, V0),
    A = -Mu / (2 * swarm_orbit:energy(R0, V0)),
    N = math:sqrt(Mu / (A * A * A)),
    Hn = swarm_orbit:norm(H),
    P = Hn * Hn / Mu,
    {N, N * ?J2 * (Re / P) * (Re / P), element(3, H) / Hn, max(0.0, 1 - P / A)}.
```

### `apps/swarm/src/swarm_geopotential.erl`: `set_epoch`, `norm`, `fact`, `field`, `accel`, `to_fixed`

- **Computes:** the gravity field to degree and order 8 in the Earth-fixed frame (Montenbruck and Gill's Cunningham V/W recursions), unnormalised coefficients at the run's epoch (reference + trend), rotation into and out of the Earth-fixed frame.
- **Used for:** the perturbation modes geopotential, geopotential_drag (interim, waiting for PQCF).
- **Ask PQCF for:** already requested: REQUEST-2026-12-09-PQCF-gravity-field-and-earth-orientation.md.
- **Lean could certify:** already requested: the recursion's acceleration equals the gradient of each term.

`apps/swarm/src/swarm_geopotential.erl` lines 27–33, `set_epoch`:

```erlang
%% The run's epoch (seconds after J2000, 2000-01-01T12:00): its precession matrix and
%% the coefficients as they are then.
set_epoch(SecondsAfterJ2000) ->
    Years = SecondsAfterJ2000 / (365.25 * 86400) - 5.0,            %% from 2005.0
    Cs = maps:from_list([{{N, M}, {norm(N, M) * (C + Dc * Years), norm(N, M) * (S + Ds * Years)}}
                         || {N, M, C, S, Dc, Ds} <- swarm_eigen6s:coefficients(), N =< ?N]),
    persistent_term:put(?KEY, #{epoch => float(SecondsAfterJ2000), p => precession(SecondsAfterJ2000), cs => Cs}).
```

`apps/swarm/src/swarm_geopotential.erl` lines 43–46, `norm`:

```erlang
%% unnormalised from fully normalised: sqrt((2 - delta_0m) (2n+1) (n-m)! / (n+m)!)
norm(N, M) ->
    D = case M of 0 -> 1; _ -> 2 end,
    math:sqrt(D * (2 * N + 1) * fact(N - M) / fact(N + M)).
```

`apps/swarm/src/swarm_geopotential.erl` lines 48–49, `fact`:

```erlang
fact(0) -> 1;
fact(K) -> K * fact(K - 1).
```

`apps/swarm/src/swarm_geopotential.erl` lines 65–115, `field`:

```erlang
%% the field's acceleration at a position in the Earth-fixed frame (for tests)
field(Ref) -> field(Ref, maps:get(cs, run())).

%% Montenbruck and Gill, AccelHarmonic, from degree 2 (C00 and the degree 1 terms are
%% zero in a frame at the centre of mass; the point mass is not counted here).
field({X, Y, Z}, Cs) ->
    Gm = swarm_eigen6s:gm(), Re = swarm_eigen6s:radius(),
    R2 = X * X + Y * Y + Z * Z,
    Rho = Re * Re / R2,
    X0 = Re * X / R2, Y0 = Re * Y / R2, Z0 = Re * Z / R2,
    V00 = Re / math:sqrt(R2),
    %% V and W of degree n and order m, n up to N + 1
    Zonal = lists:foldl(fun(N, Acc) ->
                            Vn = ((2 * N - 1) * Z0 * maps:get({N - 1, 0}, Acc) - (N - 1) * Rho * maps:get({N - 2, 0}, Acc, 0.0)) / N,
                            Acc#{{N, 0} => Vn}
                        end, #{{0, 0} => V00, {1, 0} => Z0 * V00}, lists:seq(2, ?N + 1)),
    W0 = maps:from_list([{{N, 0}, 0.0} || N <- lists:seq(0, ?N + 1)]),
    {V, W} = lists:foldl(
               fun(M, {Va, Wa}) ->
                   Vp = maps:get({M - 1, M - 1}, Va), Wp = maps:get({M - 1, M - 1}, Wa),
                   Vmm = (2 * M - 1) * (X0 * Vp - Y0 * Wp),
                   Wmm = (2 * M - 1) * (X0 * Wp + Y0 * Vp),
                   Va1 = Va#{{M, M} => Vmm}, Wa1 = Wa#{{M, M} => Wmm},
                   {Va2, Wa2} = case M =< ?N of
                       true -> {Va1#{{M + 1, M} => (2 * M + 1) * Z0 * Vmm}, Wa1#{{M + 1, M} => (2 * M + 1) * Z0 * Wmm}};
                       false -> {Va1, Wa1}
                   end,
                   lists:foldl(fun(N, {Vb, Wb}) ->
                                   F = fun(Tab) -> ((2 * N - 1) * Z0 * maps:get({N - 1, M}, Tab)
                                                    - (N + M - 1) * Rho * maps:get({N - 2, M}, Tab)) / (N - M) end,
                                   {Vb#{{N, M} => F(Vb)}, Wb#{{N, M} => F(Wb)}}
                               end, {Va2, Wa2}, lists:seq(M + 2, max(M + 1, ?N + 1)))
               end, {Zonal, W0}, lists:seq(1, ?N + 1)),
    {Ax, Ay, Az} = lists:foldl(
        fun({N, M}, {Ax0, Ay0, Az0}) ->
            {C, S} = maps:get({N, M}, Cs),
            case M of
                0 ->
                    {Ax0 - C * maps:get({N + 1, 1}, V), Ay0 - C * maps:get({N + 1, 1}, W),
                     Az0 + (N + 1) * (-C * maps:get({N + 1, 0}, V))};
                _ ->
                    Fac = 0.5 * (N - M + 1) * (N - M + 2),
                    {Ax0 + 0.5 * (-C * maps:get({N + 1, M + 1}, V) - S * maps:get({N + 1, M + 1}, W))
                         + Fac * (C * maps:get({N + 1, M - 1}, V) + S * maps:get({N + 1, M - 1}, W)),
                     Ay0 + 0.5 * (-C * maps:get({N + 1, M + 1}, W) + S * maps:get({N + 1, M + 1}, V))
                         + Fac * (-C * maps:get({N + 1, M - 1}, W) + S * maps:get({N + 1, M - 1}, V)),
                     Az0 + (N - M + 1) * (-C * maps:get({N + 1, M}, V) - S * maps:get({N + 1, M}, W))}
            end
        end, {0.0, 0.0, 0.0}, [{N, M} || N <- lists:seq(2, ?N), M <- lists:seq(0, N)]),
    K = Gm / (Re * Re),
    {K * Ax, K * Ay, K * Az}.
```

`apps/swarm/src/swarm_geopotential.erl` lines 51–58, `accel`:

```erlang
%% The field's acceleration beyond the point mass at R (J2000 frame) and T seconds
%% after J2000.
accel(R, T) ->
    #{p := P, cs := Cs} = run(),
    G = gmst(T),
    Ref = rot3(G, mul(P, R)),
    Aef = field(Ref, Cs),
    tmul(P, rot3(-G, Aef)).
```

`apps/swarm/src/swarm_geopotential.erl` lines 60–61, `to_fixed`:

```erlang
%% R (J2000 frame) in the Earth-fixed frame at T seconds after J2000
to_fixed(R, T) -> rot3(gmst(T), mul(precession_of_run(), R)).
```

### `apps/swarm/src/swarm_eigen6s.erl`: `gm`, `radius`, `coefficients`

- **Computes:** EIGEN-6S constants and coefficients to degree 8, generated from orekit-data's eigen-6s.gfc.
- **Used for:** the geopotential.
- **Ask PQCF for:** an ICGEM .gfc reader (already requested).
- **Lean could certify:** none (data).

`apps/swarm/src/swarm_eigen6s.erl` lines 11–12, `gm`:

```erlang
%% the field's own constants (its coefficients are defined with them)
gm() -> 0.3986004415e15.
```

`apps/swarm/src/swarm_eigen6s.erl` lines 13–13, `radius`:

```erlang
radius() -> 0.6378136460e7.
```

`apps/swarm/src/swarm_eigen6s.erl` lines 15–58, `coefficients`:

```erlang
%% [{N, M, Cnm, Snm, dCnm/dt, dSnm/dt (per year from 2005.0)}], fully normalised
coefficients() ->
    [{2, 0, -4.841652998200e-04, 0.000000000000e+00, -1.260599397090e-11, 0.000000000000e+00},
     {2, 1, -2.816597716260e-10, 1.442565877230e-09, -1.674842281020e-11, 1.208764002780e-11},
     {2, 2, 2.439358222720e-06, -1.400285261240e-06, 2.638051057350e-13, -3.702071903760e-12},
     {3, 0, 9.572113266740e-07, 0.000000000000e+00, -8.371916309940e-12, 0.000000000000e+00},
     {3, 1, 2.030485226580e-06, 2.481788764680e-07, 1.265931710970e-12, 2.201622514480e-11},
     {3, 2, 9.047966757280e-07, -6.189926345160e-07, 2.214574834650e-12, -6.832404136680e-12},
     {3, 3, 7.212810566300e-07, 1.414377946960e-06, 1.660573624400e-13, 2.258538686310e-12},
     {4, 0, 5.399901672070e-07, 0.000000000000e+00, 1.249094211730e-12, 0.000000000000e+00},
     {4, 1, -5.361522231170e-07, -4.735692957100e-07, -4.065248621780e-12, -1.301166167530e-12},
     {4, 2, 3.505001827550e-07, 6.624790875720e-07, -1.805313136810e-12, 6.539972147520e-12},
     {4, 3, 9.908578067150e-07, -2.009509822410e-07, -7.005893930700e-13, 5.060637711110e-12},
     {4, 4, -1.884926202180e-07, 3.088201698660e-07, -2.815876434450e-12, 4.354477823580e-13},
     {5, 0, 6.868460733560e-08, 0.000000000000e+00, -5.033313127980e-12, 0.000000000000e+00},
     {5, 1, -6.292463994710e-08, -9.436779459240e-08, 1.071097275540e-12, 7.742269661850e-12},
     {5, 2, 6.520793028120e-07, -3.233555013440e-07, -6.655644476460e-12, 2.864600878150e-12},
     {5, 3, -4.518471975700e-07, -2.149591272650e-07, 5.317462382790e-12, 4.019482646260e-12},
     {5, 4, -2.953280189980e-07, 4.980936726570e-08, 2.561722485020e-12, 3.614636039190e-12},
     {5, 5, 1.748070330990e-07, -6.693727446820e-07, -1.334985786640e-12, 2.407282716570e-12},
     {6, 0, -1.499532569130e-07, 0.000000000000e+00, -7.738308893500e-12, 0.000000000000e+00},
     {6, 1, -7.591865660420e-08, 2.651082517480e-08, -5.118562671880e-12, 6.268303727160e-12},
     {6, 2, 4.865271349790e-08, -3.737947673900e-07, -6.729210096860e-12, 4.105696488280e-12},
     {6, 3, 5.724236709570e-08, 8.948992713650e-09, 2.193164848090e-12, 9.223564775420e-12},
     {6, 4, -8.601342708250e-08, -4.714236236240e-07, 5.268429035440e-12, -3.369984941200e-12},
     {6, 5, -2.671644979810e-07, -5.364925256300e-07, 2.000193021490e-12, -2.551947074220e-13},
     {6, 6, 9.472007921220e-09, -2.373864294470e-07, 3.409749991160e-12, 1.176631031820e-12},
     {7, 0, 9.051443599600e-08, 0.000000000000e+00, -4.914097244440e-12, 0.000000000000e+00},
     {7, 1, 2.808835952410e-07, 9.512811977080e-08, -1.517886397000e-12, 1.063290507090e-11},
     {7, 2, 3.304081631740e-07, 9.299652873600e-08, -8.021004460140e-12, 8.235818365370e-12},
     {7, 3, 2.504545148010e-07, -2.171184556640e-07, 8.406042722670e-13, 8.949309792250e-12},
     {7, 4, -2.749963465720e-07, -1.240542596290e-07, 3.316607228150e-12, 1.906089354780e-12},
     {7, 5, 1.646362488290e-09, 1.792327674990e-08, -1.952725261650e-12, 3.734173671070e-13},
     {7, 6, -3.588043567000e-07, 1.517983328620e-07, 1.625653342700e-12, -1.629904801640e-12},
     {7, 7, 1.522756098260e-09, 2.410749968420e-08, 7.638726757180e-13, -3.459998191230e-13},
     {8, 0, 4.948447991570e-08, 0.000000000000e+00, -9.157019537910e-14, 0.000000000000e+00},
     {8, 1, 2.315843338470e-08, 5.889608359550e-08, -5.403774400240e-12, 4.726169291030e-12},
     {8, 2, 8.001685878950e-08, 6.528319493840e-08, -2.689858809250e-13, 6.832957581900e-12},
     {8, 3, -1.937208610390e-08, -8.596593719980e-08, 1.922457709320e-12, 7.804091037940e-12},
     {8, 4, -2.443594215280e-07, 6.980920583320e-08, 3.873300250070e-12, 1.817945029750e-12},
     {8, 5, -2.569972197720e-08, 8.920271248680e-08, 2.279292730050e-12, 8.257444979090e-13},
     {8, 6, -6.596569241010e-08, 3.089431357770e-07, -1.759927729010e-12, 3.314046062790e-13},
     {8, 7, 6.725416399290e-08, 7.486749856750e-08, 9.666108857320e-13, -6.531842279140e-13},
     {8, 8, -1.240290828900e-07, 1.205445690810e-07, -1.539363448160e-12, -1.024215401490e-12}].
```


## 4. The Earth's orientation and time

### `apps/swarm/src/swarm_perturb.erl`: `pole_of`

- **Computes:** the mean pole of date in the J2000 frame (IAU 1976 precession's third row).
- **Used for:** the zonal modes' axis.
- **Ask PQCF for:** precession models (already requested).
- **Lean could certify:** the implemented polynomials are the published ones.

`apps/swarm/src/swarm_perturb.erl` lines 142–151, `pole_of`:

```erlang
%% The Earth's pole (the mean pole of date, IAU 1976 precession) in the J2000 frame at an
%% epoch, seconds after J2000 (2000-01-01T12:00 TT): the third row of the precession
%% matrix R3(-z) R2(theta) R3(-zeta), (sin theta cos zeta, -sin theta sin zeta, cos theta).
%% Nutation (up to 9") and polar motion (under 1") are left out.
pole_of(SecondsAfterJ2000) ->
    T = SecondsAfterJ2000 / (36525 * 86400),
    As = math:pi() / (180 * 3600),
    Zeta = (2306.2181 * T + 0.30188 * T * T + 0.017998 * T * T * T) * As,
    Theta = (2004.3109 * T - 0.42665 * T * T - 0.041833 * T * T * T) * As,
    {math:sin(Theta) * math:cos(Zeta), -math:sin(Theta) * math:sin(Zeta), math:cos(Theta)}.
```

### `apps/swarm/src/swarm_geopotential.erl`: `gmst`, `frac`, `precession`

- **Computes:** Greenwich mean sidereal time (IAU 2006, from the Earth rotation angle); the IAU 1976 precession matrix.
- **Used for:** the geopotential's Earth-fixed frame.
- **Ask PQCF for:** ERA, GMST, precession, nutation, polar motion, UT1 (already requested).
- **Lean could certify:** the polynomials are the published ones; the precession's third row is pole_of/1.

`apps/swarm/src/swarm_geopotential.erl` lines 117–124, `gmst`:

```erlang
%% Greenwich mean sidereal time (IAU 2006) at T seconds after J2000: the Earth rotation
%% angle and the precession in right ascension
gmst(T) ->
    Du = T / 86400,
    Era = 2 * math:pi() * frac(0.7790572732640 + 1.00273781191135448 * Du),
    Tc = T / (36525 * 86400),
    As = math:pi() / (180 * 3600),
    Era + (0.014506 + 4612.156534 * Tc + 1.3915817 * Tc * Tc - 0.00000044 * Tc * Tc * Tc) * As.
```

`apps/swarm/src/swarm_geopotential.erl` lines 126–126, `frac`:

```erlang
frac(X) -> X - math:floor(X).
```

`apps/swarm/src/swarm_geopotential.erl` lines 128–136, `precession`:

```erlang
%% IAU 1976 precession, J2000 to the mean equator and equinox of date: R3(-z) R2(theta) R3(-zeta)
%% (its third row is swarm_perturb:pole_of/1)
precession(T) ->
    Tc = T / (36525 * 86400),
    As = math:pi() / (180 * 3600),
    Zeta = (2306.2181 * Tc + 0.30188 * Tc * Tc + 0.017998 * Tc * Tc * Tc) * As,
    Zz = (2306.2181 * Tc + 1.09468 * Tc * Tc + 0.018203 * Tc * Tc * Tc) * As,
    Theta = (2004.3109 * Tc - 0.42665 * Tc * Tc - 0.041833 * Tc * Tc * Tc) * As,
    mmul(r3(-Zz), mmul(r2(Theta), r3(-Zeta))).
```

### `apps/swarm_api/src/swarm_runs.erl`: `epoch_after_j2000`

- **Computes:** seconds from 2000-01-01T12:00 to a run's epoch (calendar arithmetic; leap seconds and TT − UTC ignored).
- **Used for:** the run's epoch for the pole and the geopotential.
- **Ask PQCF for:** time scales (UTC, TAI, TT, UT1) and conversions with leap seconds.
- **Lean could certify:** conversions are inverse to each other; leap-second table as data.

`apps/swarm_api/src/swarm_runs.erl` lines 567–571, `epoch_after_j2000`:

```erlang
%% seconds from J2000 (2000-01-01T12:00, TT taken as UTC: a minute off, nothing for the pole)
epoch_after_j2000(<<Y:4/binary, "-", Mo:2/binary, "-", D:2/binary, "T", H:2/binary, ":", Mi:2/binary, ":", Se:2/binary, "Z">>) ->
    I = fun binary_to_integer/1,
    calendar:datetime_to_gregorian_seconds({{I(Y), I(Mo), I(D)}, {I(H), I(Mi), I(Se)}})
        - calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}).
```


## 5. The atmosphere and drag

### `apps/swarm/src/swarm_perturb.erl`: `drag`, `density`, `ballistic`

- **Computes:** drag deceleration ½ρv²B along −v; an exponential atmosphere by altitude bands (Vallado's table 8-4); each satellite's B within ±10% from its id.
- **Used for:** the modes j2_drag, zonal_drag, geopotential_drag.
- **Ask PQCF for:** atmosphere models (exponential bands; NRLMSISE-00 or JB2008 with space weather), drag with the atmosphere's rotation.
- **Lean could certify:** continuity of the band model at its band edges (or the known discontinuities stated); the drag acceleration's direction and sign.

`apps/swarm/src/swarm_perturb.erl` lines 191–196, `drag`:

```erlang
drag(R, V, Dt, B) ->
    H = (swarm_orbit:norm(R) - swarm_orbit:earth_radius()) / 1000,
    Rho = density(H),
    Vn = swarm_orbit:norm(V),
    Dv = 0.5 * Rho * Vn * Vn * B * Dt,
    swarm_orbit:sub(V, swarm_orbit:scale(Dv / Vn, V)).
```

`apps/swarm/src/swarm_perturb.erl` lines 198–207, `density`:

```erlang
%% kg/m^3 at altitude H km
density(H) ->
    Bands = [{1000, 3.019e-15, 268.00}, {900, 5.245e-15, 181.05}, {800, 1.170e-14, 124.64},
             {700, 3.614e-14, 88.667}, {600, 1.454e-13, 71.835}, {500, 6.967e-13, 63.822},
             {450, 1.585e-12, 60.828}, {400, 3.725e-12, 58.515}, {350, 9.518e-12, 53.298},
             {300, 2.418e-11, 53.628}],
    case [{H0, R0, Sc} || {H0, R0, Sc} <- Bands, H >= H0] of
        [{H0, R0, Sc} | _] -> R0 * math:exp(-(H - H0) / Sc);
        [] -> {_, R0, Sc} = lists:last(Bands), R0 * math:exp(-(H - 300) / Sc)
    end.
```

`apps/swarm/src/swarm_perturb.erl` lines 209–211, `ballistic`:

```erlang
%% a satellite's B = Cd A / m: the base within +-10%, fixed by its id
ballistic(Id) when is_binary(Id) -> ?B0 * (1 + 0.1 * (erlang:phash2(Id, 2001) - 1000) / 1000);
ballistic(_) -> ?B0.
```


## 6. Integrators

### `apps/swarm/src/swarm_perturb.erl`: `perturb`, `substep`, `kdk`, `kick`

- **Computes:** Wisdom–Holman splitting: the exact Kepler motion between half kicks of the perturbing forces, composed to fourth order (Yoshida, 1990); a burn's difference from the coast kept and added back.
- **Used for:** every perturbed coast.
- **Ask PQCF for:** symplectic splitting integrators (kick-drift-kick, Yoshida composition) with a user Kepler drift and force.
- **Lean could certify:** the Yoshida coefficients satisfy the order conditions (w0 + 2w1 = 1, w0³ + 2w1³ = 0).

`apps/swarm/src/swarm_perturb.erl` lines 55–82, `perturb`:

```erlang
%% The coasting step's result {R1, V1} (from {R0, V0} over Dt seconds), perturbed.
perturb(Mode, Id, S0, S1, Dt) ->
    case timed(Mode) of
        true -> error({perturbation_needs_time, Mode});
        false -> perturb(Mode, Id, S0, S1, Dt, 0.0)
    end.

%% ... starting T0 seconds after the run's start (its epoch: set_epoch/1)
perturb(none, _, _, R1V1, _, _) -> R1V1;
perturb(Mode, Id, {R0, V0}, {R1, V1}, Dt, T0)
  when Mode =:= j2; Mode =:= j2_drag; Mode =:= zonal; Mode =:= zonal_drag; Mode =:= geopotential;
       Mode =:= geopotential_drag ->
    %% the state given may carry a burn's thrust (a burn step): its difference from plain
    %% coasting is kept and added back. (Drag applied to the velocity at the end only, as
    %% at first, made the result depend on the step's length: a day at 450 km in 30 s or
    %% 300 s steps ended 16 m apart.)
    {ok, Rc, Vc, _} = swarm_orbit:propagate(R0, V0, Dt),
    {Tr, Tv} = {swarm_orbit:sub(R1, Rc), swarm_orbit:sub(V1, Vc)},
    B = ballistic(Id),
    K = max(1, ceil(abs(Dt) / ?MAX_STEP_S)),
    H = Dt / K,
    %% the absolute time (seconds after J2000) of the step's start
    Abs = case timed(Mode) of
        true -> swarm_geopotential:epoch() + T0;
        false -> 0.0
    end,
    {R2, V2} = lists:foldl(fun(I, S) -> substep(Mode, S, H, B, Abs + (I - 1) * H) end, {R0, V0}, lists:seq(1, K)),
    {swarm_orbit:add(R2, Tr), swarm_orbit:add(V2, Tv)}.
```

`apps/swarm/src/swarm_perturb.erl` lines 91–94, `substep`:

```erlang
%% (T: the substep's start, seconds after J2000; each kick at its own time)
substep(Mode, S, H, B, T) ->
    {S1, _} = lists:foldl(fun(W, {Acc, Ti}) -> {kdk(Mode, Acc, W * H, B, Ti), Ti + W * H} end, {S, T}, [?W1, ?W0, ?W1]),
    S1.
```

`apps/swarm/src/swarm_perturb.erl` lines 96–98, `kdk`:

```erlang
kdk(Mode, {R, V}, H, B, T) ->
    {ok, Ra, Va, _} = swarm_orbit:propagate(R, kick(Mode, R, V, H / 2, B, T), H),
    {Ra, kick(Mode, Ra, Va, H / 2, B, T + H)}.
```

`apps/swarm/src/swarm_perturb.erl` lines 100–111, `kick`:

```erlang
%% the perturbing forces' change of velocity over H seconds at R, at time T
kick(Mode, R, V, H, B, T) ->
    A = case Mode of
            _ when Mode =:= zonal; Mode =:= zonal_drag -> zonal_accel(R, pole());
            _ when Mode =:= geopotential; Mode =:= geopotential_drag -> swarm_geopotential:accel(R, T);
            _ -> j2_accel(R)
        end,
    V1 = swarm_orbit:add(V, swarm_orbit:scale(H, A)),
    case Mode of
        _ when Mode =:= j2_drag; Mode =:= zonal_drag; Mode =:= geopotential_drag -> drag(R, V1, H, B);
        _ -> V1
    end.
```

### `apps/swarm/src/swarm_physics.erl`: `rk4`, `accel`, `direction`, `burn`, `coast`

- **Computes:** RK4 of position, velocity and mass under gravity and thrust (mass flow T/(Isp g0)) along prograde, retrograde, radial, normal; burn steps, coasting between them.
- **Used for:** every burn.
- **Ask PQCF for:** Runge–Kutta (and adaptive) integrators for user ODEs, float and arbitrary precision.
- **Lean could certify:** the RK4 tableau's order conditions; thrust directions orthonormal (with the RTN frame).

`apps/swarm/src/swarm_physics.erl` lines 176–185, `rk4`:

```erlang
%% One RK4 step of y = (r, v, m) under gravity and thrust along Dir.
rk4(#{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = St, H, T, Mdot, Dir) ->
    F = fun({Ri, Vi, Mi}) -> {Vi, accel(Ri, Vi, Mi, T, Dir), -Mdot} end,
    Y = {R, V, M},
    K1 = F(Y),
    K2 = F(step(Y, K1, H / 2)),
    K3 = F(step(Y, K2, H / 2)),
    K4 = F(step(Y, K3, H)),
    {R1, V1, M1} = combine(Y, K1, K2, K3, K4, H),
    St#{pos_m := R1, vel_mps := V1, mass_kg := M1, propellant_kg := P - (M - M1)}.
```

`apps/swarm/src/swarm_physics.erl` lines 187–189, `accel`:

```erlang
accel(R, V, M, T, Dir) ->
    G = swarm_orbit:scale(-swarm_orbit:mu() / math:pow(swarm_orbit:norm(R), 3), R),
    swarm_orbit:add(G, swarm_orbit:scale(T / M, direction(Dir, R, V))).
```

`apps/swarm/src/swarm_physics.erl` lines 191–197, `direction`:

```erlang
direction(prograde, _R, V) -> swarm_orbit:unit(V);
direction(retrograde, _R, V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(V));
direction(radial_out, R, _V) -> swarm_orbit:unit(R);
direction(radial_in, R, _V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(R));
direction(normal, R, V) -> swarm_orbit:unit(swarm_orbit:cross(R, V));
direction(antinormal, R, V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(swarm_orbit:cross(R, V)));
direction(Other, _, _) -> throw({failed, {unknown_direction, Other}}).
```

`apps/swarm/src/swarm_physics.erl` lines 149–166, `burn`:

```erlang
burn(From, To, _B, St, D) when To =< From -> {St, D};
burn(From, To, #{thrust_n := T, isp_s := Isp, direction := Dir} = B, St, D) ->
    Mdot = T / (Isp * ?G0),
    Dt = min(?BURN_STEP_S, (To - From) / ?NS),
    #{propellant_kg := P} = St,
    case P =< 0.0 of
        true ->
            coast(From, To, St, D#{why := propellant_exhausted});
        false ->
            H = min(Dt, P / Mdot),                       %% the last step uses what is left
            St1 = perturbed(St, rk4(St, H, T, Mdot, Dir), H, From),
            Next = From + round(H * ?NS),
            D1 = D#{rk4_steps := maps:get(rk4_steps, D) + 1, burn_s := maps:get(burn_s, D) + H},
            case H < Dt of
                true -> {St2, D2} = coast(Next, To, St1, D1), {St2, D2#{why := propellant_exhausted}};
                false -> burn(Next, To, B, St1, D1)
            end
    end.
```

`apps/swarm/src/swarm_physics.erl` lines 138–147, `coast`:

```erlang
coast(From, To, St, D) when To =< From -> {St, D};
coast(From, To, #{pos_m := R, vel_mps := V} = St, D) ->
    Dt = (To - From) / ?NS,
    case swarm_orbit:propagate(R, V, Dt) of
        {ok, R1a, V1a, It} ->
            {Mode, Id} = case get(swarm_perturb_ctx) of undefined -> {none, null}; C -> C end,
            {R1, V1} = swarm_perturb:perturb(Mode, Id, {R, V}, {R1a, V1a}, Dt, From / ?NS),
            {St#{pos_m := R1, vel_mps := V1}, D#{kepler_iterations := maps:get(kepler_iterations, D) + It}};
        {error, Why} -> throw({failed, Why})
    end.
```


## 7. Sun, shadow, power and heat

### `apps/swarm/src/swarm_power.erl`: `advance`, `segment`, `in_sun`, `sun`

- **Computes:** the Sun's direction as a circle in the equatorial plane over a year (a simplification: no obliquity, no eccentricity); the Earth's shadow as a cylinder; battery energy and a lumped thermal balance over segments.
- **Used for:** every satellite's power and temperature.
- **Ask PQCF for:** a Sun ephemeris (and Moon), shadow models (cylinder, cone with penumbra), solar flux.
- **Lean could certify:** the shadow test's geometry (a point is in the cylinder iff ...).

`apps/swarm/src/swarm_power.erl` lines 42–50, `advance`:

```erlang
advance(#{from_ns := From, to_ns := To, pos_m := R0, vel_mps := V0, power := P, thermal := Th} = Req) ->
    Burn = maps:get(burn, Req, undefined),
    Total = (To - From) / ?NS,
    N = max(1, ceil(Total / ?SEG_S)),
    Dt = Total / N,
    lists:foldl(fun(I, Acc) -> segment(I, Dt, From, R0, V0, Burn, P, Th, Acc) end,
                #{battery_wh => float(maps:get(battery_wh, P)), temp_k => float(maps:get(temp_k, Th)),
                  sunlit_s => 0.0, eclipse_s => 0.0, propulsion_wh => 0.0, exhausted => false},
                lists:seq(0, N - 1)).
```

`apps/swarm/src/swarm_power.erl` lines 52–83, `segment`:

```erlang
segment(_I, Dt, _From, _R0, _V0, _Burn, _P, _Th, Acc) when Dt =< 0.0 -> Acc;
segment(I, Dt, From, R0, V0, Burn, P, Th, Acc) ->
    S0 = From + round(I * Dt * ?NS),
    S1 = From + round((I + 1) * Dt * ?NS),
    Mid = (S0 + S1) div 2,
    {ok, Rm, _, _} = swarm_orbit:propagate(R0, V0, (Mid - From) / ?NS),
    Lit = in_sun(Rm, sun(Mid)),
    {PropW, BurnFrac} = case Burn of
        #{start_ns := Bs, end_ns := Be, thrust_n := T, isp_s := Isp} = B ->
            Frac = max(0, min(Be, S1) - max(Bs, S0)) / ?NS / Dt,
            {T * Isp * ?G0 / (2 * maps:get(efficiency, B, 0.5)) * Frac, Frac};
        undefined -> {0.0, 0.0}
    end,
    Payload = case maps:get(shed_payload_during_burn, P, true) of
        true -> maps:get(payload_w, P) * (1 - BurnFrac);
        false -> maps:get(payload_w, P)
    end,
    Load = maps:get(housekeeping_w, P) + Payload + PropW,
    Solar = case Lit of true -> maps:get(solar_w, P); false -> 0.0 end,
    E0 = maps:get(battery_wh, Acc),
    E1 = E0 + (Solar - Load) * Dt / 3600,
    Cap = float(maps:get(capacity_wh, P)),
    Qin = (case Lit of true -> maps:get(absorbed_solar_w, Th); false -> 0.0 end) + Load,
    G = maps:get(conductance_w_per_k, Th),
    Teq = maps:get(env_temp_k, Th) + Qin / G,
    T0 = maps:get(temp_k, Acc),
    T1 = Teq + (T0 - Teq) * math:exp(-Dt * G / maps:get(heat_capacity_j_per_k, Th)),
    Acc#{battery_wh := min(Cap, max(0.0, E1)), temp_k := T1,
         sunlit_s := maps:get(sunlit_s, Acc) + (case Lit of true -> Dt; false -> 0.0 end),
         eclipse_s := maps:get(eclipse_s, Acc) + (case Lit of true -> 0.0; false -> Dt end),
         propulsion_wh := maps:get(propulsion_wh, Acc) + PropW * Dt / 3600,
         exhausted := maps:get(exhausted, Acc) orelse E1 =< 0.0}.
```

`apps/swarm/src/swarm_power.erl` lines 85–88, `in_sun`:

```erlang
%% Cylindrical shadow: behind the Earth and within its radius of the Sun line.
in_sun(R, S) ->
    D = swarm_orbit:dot(R, S),
    D >= 0.0 orelse swarm_orbit:norm(swarm_orbit:sub(R, swarm_orbit:scale(D, S))) > swarm_orbit:earth_radius().
```

`apps/swarm/src/swarm_power.erl` lines 90–93, `sun`:

```erlang
%% The Sun's direction at a simulation time: once around per year, equatorial.
sun(Ns) ->
    A = 2 * math:pi() * (Ns / ?NS) / ?YEAR_S,
    {math:cos(A), math:sin(A), 0.0}.
```


## 8. Relative motion

### `apps/swarm/src/swarm_relative.erl`: `frame`, `to_rtn`, `from_rtn`, `rate`, `mean_motion`, `curv_pos`, `curv_position`, `to_curv`, `from_curv`, `hcw`, `prop`, `pco`, `centres`

- **Computes:** the RTN frame of a reference orbit and the rotating frame's rate; Cartesian ↔ RTN and curvilinear (along the arc) relative states; Hill–Clohessy–Wiltshire propagation; passive-safety ellipse (PCO) and centres.
- **Used for:** formations, the train's relative positions.
- **Ask PQCF for:** relative-motion frames and transformations, HCW and its J2 extensions (Schweighart–Sedwick, Gim–Alfriend).
- **Lean could certify:** RTN orthonormal; to_rtn ∘ from_rtn = identity; HCW's solution satisfies its ODE.

`apps/swarm/src/swarm_relative.erl` lines 32–36, `frame`:

```erlang
%% {Ur, Ut, Un}, the unit vectors of the chief's RTN frame
frame(Rc, Vc) ->
    Ur = swarm_orbit:unit(Rc),
    Un = swarm_orbit:unit(swarm_orbit:cross(Rc, Vc)),
    {Ur, swarm_orbit:cross(Un, Ur), Un}.
```

`apps/swarm/src/swarm_relative.erl` lines 48–57, `to_rtn`:

```erlang
%% The deputy relative to the chief: {Rho, RhoDot}, both {x, y, z} in RTN (m, m/s),
%% the velocity as seen in the rotating frame.
to_rtn({Rc, Vc}, {Rd, Vd}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    W = rate(Rc, Vc),
    Dr = swarm_orbit:sub(Rd, Rc),
    Dv = swarm_orbit:sub(Vd, Vc),
    {X, Y, Z} = {swarm_orbit:dot(Dr, Ur), swarm_orbit:dot(Dr, Ut), swarm_orbit:dot(Dr, Un)},
    {Vx, Vy, Vz} = {swarm_orbit:dot(Dv, Ur), swarm_orbit:dot(Dv, Ut), swarm_orbit:dot(Dv, Un)},
    {{X, Y, Z}, {Vx + W * Y, Vy - W * X, Vz}}.
```

`apps/swarm/src/swarm_relative.erl` lines 59–65, `from_rtn`:

```erlang
%% The deputy's inertial state from its relative one (the inverse of to_rtn/2).
from_rtn({Rc, Vc}, {X, Y, Z}, {Xd, Yd, Zd}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    W = rate(Rc, Vc),
    Comb = fun(A, B, C) -> swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(A, Ur), swarm_orbit:scale(B, Ut)),
                                           swarm_orbit:scale(C, Un)) end,
    {swarm_orbit:add(Rc, Comb(X, Y, Z)), swarm_orbit:add(Vc, Comb(Xd - W * Y, Yd + W * X, Zd))}.
```

`apps/swarm/src/swarm_relative.erl` lines 38–41, `rate`:

```erlang
%% the frame's rate of turn about N, rad/s
rate(Rc, Vc) ->
    R = swarm_orbit:norm(Rc),
    swarm_orbit:norm(swarm_orbit:cross(Rc, Vc)) / (R * R).
```

`apps/swarm/src/swarm_relative.erl` lines 43–46, `mean_motion`:

```erlang
%% the mean motion of the chief's orbit, rad/s
mean_motion({Rc, Vc}) ->
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(Rc, Vc)),
    math:sqrt(swarm_orbit:mu() / (A * A * A)).
```

`apps/swarm/src/swarm_relative.erl` lines 110–115, `curv_pos`:

```erlang
curv_pos({Rc, Vc}, {Rd, _}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    Rcn = swarm_orbit:norm(Rc), Rdn = swarm_orbit:norm(Rd),
    Phi = math:atan2(swarm_orbit:dot(Rd, Ut), swarm_orbit:dot(Rd, Ur)),
    Beta = math:asin(max(-1.0, min(1.0, swarm_orbit:dot(Rd, Un) / Rdn))),
    {Rdn - Rcn, Rcn * Phi, Rcn * Beta}.
```

`apps/swarm/src/swarm_relative.erl` lines 30–30, `curv_position`:

```erlang
curv_position(Chief, Dep) -> curv_pos(Chief, Dep).
```

`apps/swarm/src/swarm_relative.erl` lines 104–108, `to_curv`:

```erlang
to_curv(Chief, Dep) ->
    P0 = curv_pos(Chief, Dep),
    Pp = curv_pos(prop(Chief, ?H), prop(Dep, ?H)),
    Pm = curv_pos(prop(Chief, -?H), prop(Dep, -?H)),
    {P0, swarm_orbit:scale(1 / (2 * ?H), swarm_orbit:sub(Pp, Pm))}.
```

`apps/swarm/src/swarm_relative.erl` lines 119–126, `from_curv`:

```erlang
%% The deputy's inertial state from curvilinear coordinates: the point of the
%% chief's orbit y metres along it (the chief's motion shifted by y / v), with the
%% radial and cross-track offsets and the relative velocity in that point's frame.
from_curv({Rc, Vc} = Chief, {X, Y, Z}, {Xd, Yd, Zd}) ->
    V = swarm_orbit:norm(Vc),
    Here = prop(Chief, Y / V),
    _ = Rc,
    from_rtn(Here, {X, 0.0, Z}, {Xd, Yd, Zd}).
```

`apps/swarm/src/swarm_relative.erl` lines 67–76, `hcw`:

```erlang
%% Clohessy-Wiltshire: the relative state T seconds after {Rho0, RhoDot0}.
hcw(N, {{X0, Y0, Z0}, {Xd0, Yd0, Zd0}}, T) ->
    S = math:sin(N * T), C = math:cos(N * T),
    X = (4 - 3 * C) * X0 + S / N * Xd0 + 2 / N * (1 - C) * Yd0,
    Y = 6 * (S - N * T) * X0 + Y0 - 2 / N * (1 - C) * Xd0 + (4 * S - 3 * N * T) / N * Yd0,
    Z = C * Z0 + S / N * Zd0,
    Xd = 3 * N * S * X0 + C * Xd0 + 2 * S * Yd0,
    Yd = 6 * N * (C - 1) * X0 - 2 * S * Xd0 + (4 * C - 3) * Yd0,
    Zd = -N * S * Z0 + C * Zd0,
    {{X, Y, Z}, {Xd, Yd, Zd}}.
```

`apps/swarm/src/swarm_relative.erl` lines 117–117, `prop`:

```erlang
prop({R, V}, T) -> {ok, R1, V1, _} = swarm_orbit:propagate(R, V, T), {R1, V1}.
```

`apps/swarm/src/swarm_relative.erl` lines 78–83, `pco`:

```erlang
%% A projected circular orbit: along-track place Yc, radius Rho, phase Alpha;
%% its relative state at time T (seconds, phase 0 at T = 0).
pco(N, Yc, Rho, Alpha, T) ->
    Th = N * T + Alpha,
    C = math:cos(Th), S = math:sin(Th),
    {{Rho / 2 * C, Yc - Rho * S, Rho * C}, {-Rho / 2 * N * S, -Rho * N * C, -Rho * N * S}}.
```

`apps/swarm/src/swarm_relative.erl` lines 85–88, `centres`:

```erlang
%% {x_c, y_c}: the radial offset of the deputy's mean orbit (its drift) and the
%% along-track centre of its motion
centres(N, {{X, Y, _}, {Xd, Yd, _}}) ->
    {4 * X + 2 * Yd / N, Y - 2 * Xd / N}.
```

### `apps/swarm/src/swarm_formation.erl`: `target`, `error`, `predicted_separation`, `min_separation`, `min_separation_pair`, `pair_min`, `pairs_min`, `golden`, `interpolate`, `mod2pi`, `rereference`

- **Computes:** the helix targets of a formation's members; their errors; the least separation between members over an interval (golden-section search and interpolation); re-expressing targets relative to a new reference.
- **Used for:** formation control and safety.
- **Ask PQCF for:** golden-section and other 1-D minimisers; interpolation.
- **Lean could certify:** the golden-section bracketing invariant.

`apps/swarm/src/swarm_formation.erl` lines 45–57, `target`:

```erlang
%% The member's target relative state T seconds after the formation's epoch. In the
%% orbit's plane an ellipse around its along-track place (rho, phase alpha); out of
%% it a cross-track oscillation of its own (rho_z, phase beta; by default rho and
%% alpha: a projected circular orbit). With beta = alpha + pi/2 (a helix, as
%% TanDEM-X flies) the radial and cross-track motions are never zero together, so
%% two such satellites sharing an along-track place cannot meet ("E/I-vector
%% separation"): a reconfiguration needs this.
target(N, #{yc := Yc, rho := Rho, alpha := A} = M, T) ->
    Th = N * T + A,
    Rz = maps:get(rho_z, M, Rho),
    Tz = N * T + maps:get(beta, M, A),
    {{Rho / 2 * math:cos(Th), Yc - Rho * math:sin(Th), Rz * math:cos(Tz)},
     {-Rho / 2 * N * math:sin(Th), -Rho * N * math:cos(Th), -Rz * N * math:sin(Tz)}}.
```

`apps/swarm/src/swarm_formation.erl` lines 59–66, `error`:

```erlang
%% how far the member is from its target, T seconds after the formation's epoch
error(N, Rel, M, T) ->
    {{X, Y, Z}, _} = Rel,
    {{Xt, Yt, Zt}, _} = target(N, M, T),
    {Xc, Ycm} = swarm_relative:centres(N, Rel),
    #{position_m => math:sqrt((X - Xt) * (X - Xt) + (Y - Yt) * (Y - Yt) + (Z - Zt) * (Z - Zt)),
      rtn_m => {X - Xt, Y - Yt, Z - Zt},
      drift_xc_m => Xc, place_error_m => Ycm - maps:get(yc, M)}.
```

`apps/swarm/src/swarm_formation.erl` lines 167–192, `predicted_separation`:

```erlang
%% Where the members will be over the next Horizon seconds, from their relative
%% states now ([{Id, Rel}], Clohessy-Wiltshire) and the burns planned for them
%% ([{Id, [{Tau_s, Dv_rtn}]}], impulses), the reference at the origin: the least
%% distance between any two, refined as in min_separation/3, and the pair.
%% -> {Min_m, {IdA, IdB}}
predicted_separation(N, Rels, Planned, Horizon) -> predicted_separation(N, Rels, Planned, Horizon, all).

%% Only the pairs with at least one of Only (a list of ids) in them: a new burn changes
%% nothing between two others.
predicted_separation(N, Rels, Planned, Horizon, Only) ->
    Track = fun(Id, Rel) ->
                Imp = proplists:get_value(Id, Planned, []),
                fun(T) ->
                    P0 = element(1, swarm_relative:hcw(N, Rel, T)),
                    lists:foldl(fun({Tb, Dv}, Acc) when Tb < T ->
                                        swarm_orbit:add(Acc, element(1, swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb)));
                                   (_, Acc) -> Acc
                                end, P0, Imp)
                end
            end,
    Named = [{reference, fun(_) -> {0.0, 0.0, 0.0} end} | [{Id, Track(Id, Rel)} || {Id, Rel} <- Rels]],
    Step = 2 * math:pi() / N / 72,
    In = fun(X) -> Only =:= all orelse lists:member(X, Only) end,
    lists:min([{infinity, none} | [{pair_min(Fa, Fb, 0.0, Horizon, Step), {A, B}}
                                    || {I, {A, Fa}} <- lists:enumerate(Named), {J, {B, Fb}} <- lists:enumerate(Named), I < J,
                                       In(A) orelse In(B)]]).
```

`apps/swarm/src/swarm_formation.erl` lines 147–155, `min_separation`:

```erlang
%% The least distance between any two of the targets (the reference included, at
%% the origin) over one orbit: each pair sampled every 1/72 of it and every local
%% minimum refined (golden section within a sample on each side), so a closer
%% approach between samples is not missed.
min_separation(N, Members, _) ->
    Period = 2 * math:pi() / N,
    Pos = fun(M, T) -> element(1, target(N, M, T)) end,
    Tracks = [fun(_) -> {0.0, 0.0, 0.0} end | [fun(T) -> Pos(M, T) end || M <- Members]],
    pairs_min(Tracks, 0.0, Period, Period / 72).
```

`apps/swarm/src/swarm_formation.erl` lines 157–165, `min_separation_pair`:

```erlang
%% the same, with the two that come closest: {Min_m, {A, B}}, a member's id (its `sat`)
%% or `reference`
min_separation_pair(N, Members) ->
    Period = 2 * math:pi() / N,
    Pos = fun(M, T) -> element(1, target(N, M, T)) end,
    Named = [{reference, fun(_) -> {0.0, 0.0, 0.0} end} | [{maps:get(sat, M, I), fun(T) -> Pos(M, T) end}
                                                          || {I, M} <- lists:enumerate(Members)]],
    lists:min([{pair_min(Fa, Fb, 0.0, Period, Period / 72), {A, B}}
               || {I, {A, Fa}} <- lists:enumerate(Named), {J, {B, Fb}} <- lists:enumerate(Named), I < J]).
```

`apps/swarm/src/swarm_formation.erl` lines 198–209, `pair_min`:

```erlang
%% the least distance of two tracks over [From, To]: samples every Step, each local
%% minimum refined by golden-section search within a step on each side
pair_min(Fa, Fb, From, To, Step) ->
    D = fun(T) -> swarm_orbit:norm(swarm_orbit:sub(Fa(T), Fb(T))) end,
    K = max(2, ceil((To - From) / Step)),
    Ts = [From + (To - From) * I / K || I <- lists:seq(0, K)],
    Ds = [D(T) || T <- Ts],
    S = lists:zip(Ts, Ds),
    H = (To - From) / K,
    Minima = [T || {{_, D0}, {T, D1}, {_, D2}} <- lists:zip3(S, tl(S) ++ [lists:last(S)], tl(tl(S)) ++ [lists:last(S), lists:last(S)]),
                   D1 =< D0, D1 =< D2],
    lists:min(Ds ++ [golden(D, max(From, T - H), min(To, T + H), 40) || T <- Minima]).
```

`apps/swarm/src/swarm_formation.erl` lines 194–196, `pairs_min`:

```erlang
pairs_min(Tracks, From, To, Step) ->
    lists:min([pair_min(Fa, Fb, From, To, Step)
               || {I, Fa} <- lists:enumerate(Tracks), {J, Fb} <- lists:enumerate(Tracks), I < J]).
```

`apps/swarm/src/swarm_formation.erl` lines 211–218, `golden`:

```erlang
golden(F, A, B, 0) -> F((A + B) / 2);
golden(F, A, B, K) ->
    Phi = 0.6180339887498949,
    C = B - Phi * (B - A), E = A + Phi * (B - A),
    case F(C) < F(E) of
        true -> golden(F, A, E, K - 1);
        false -> golden(F, C, B, K - 1)
    end.
```

`apps/swarm/src/swarm_formation.erl` lines 137–145, `interpolate`:

```erlang
%% Targets on the way from From to To (the same satellites), S from 0 to 1: the
%% along-track places and the ellipses' sizes change gradually; the phases are To's.
interpolate(From, To, S0) ->
    S = max(0.0, min(1.0, S0)),
    [begin
         #{yc := Y0, rho := R0} = F = hd([F0 || #{sat := I} = F0 <- From, I =:= Id]),
         Z0 = maps:get(rho_z, F, R0), Z1 = maps:get(rho_z, T, R1),
         T#{yc := Y0 + (Y1 - Y0) * S, rho := R0 + (R1 - R0) * S, rho_z => Z0 + (Z1 - Z0) * S}
     end || #{sat := Id, yc := Y1, rho := R1} = T <- To].
```

`apps/swarm/src/swarm_formation.erl` lines 111–114, `mod2pi`:

```erlang
mod2pi(X) ->
    P = 2 * math:pi(),
    Y = math:fmod(X, P),
    case Y < 0 of true -> Y + P; false -> Y end.
```

`apps/swarm/src/swarm_formation.erl` lines 118–135, `rereference`:

```erlang
%% The members' targets relative to another member, NewChief, which becomes the
%% reference: in the linear relative motion the difference of two projected
%% circular orbits is again one (yc' = yc - yc_new, rho' e^i alpha' = rho e^i alpha -
%% rho_new e^i alpha_new), so the formation keeps its shape and needs no burn for it.
%% The old reference is not among the members (it is lost).
rereference(Members, NewChief) ->
    [#{yc := Yn, rho := Rn, alpha := An} = Nm] = [M || #{sat := S} = M <- Members, S =:= NewChief],
    {Rzn, Bn} = {maps:get(rho_z, Nm, Rn), maps:get(beta, Nm, An)},
    Diff = fun(R1, A1, R2, A2) ->
               Cx = R1 * math:cos(A1) - R2 * math:cos(A2),
               Cy = R1 * math:sin(A1) - R2 * math:sin(A2),
               {math:sqrt(Cx * Cx + Cy * Cy), math:atan2(Cy, Cx)}
           end,
    [begin
         {R1, A1} = Diff(R, A, Rn, An),
         {Rz1, B1} = Diff(maps:get(rho_z, M, R), maps:get(beta, M, A), Rzn, Bn),
         M#{yc := Y - Yn, rho := R1, alpha := A1, rho_z => Rz1, beta => B1}
     end || #{sat := S, yc := Y, rho := R, alpha := A} = M <- Members, S =/= NewChief].
```


## 9. Estimation (navigation)

### `apps/swarm/src/swarm_navfilter.erl`: `lsq`, `householder`, `upper_solve`, `rtr_inv`, `transpose`, `mat_mul`, `dot`, `norm`, `covariance`, `fit`, `fit_physics`, `fit_physics_cov`, `gauss_newton`, `chain`, `step`, `impulses`, `impulses_state`, `kick`, `member_chain`, `bump`, `memo`, `sq`, `vec`, `pos`, `xpos`, `xvel`

- **Computes:** linear least squares by Householder QR with column-wise singularity, back substitution, (RᵀR)⁻¹ for the covariance; Gauss–Newton fits of a relative orbit through measured positions with the engine's physics and known impulses.
- **Used for:** formation managers' navigation (dgnss, gnss).
- **Ask PQCF for:** QR (Householder), triangular solves, covariance of least squares, Gauss–Newton/Levenberg–Marquardt, float and arbitrary precision.
- **Lean could certify:** QᵀQ = I and A = QR for given matrices (per-result certificates over ℚ); the normal equations' solution.

`apps/swarm/src/swarm_navfilter.erl` lines 59–76, `lsq`:

```erlang
%% Least squares min |A x - b|, Rows [{ARow, B}], by Householder QR of A itself:
%% {ok, X, R} (R the n x n upper triangle, rows) | singular. (The normal equations A'A x
%% = A'b, solved before, square A's condition number; with positions in metres and
%% velocities in m/s in one state the columns differ by some thousand times.)
lsq([{A0, _} | _] = Rows) ->
    N = length(A0),
    %% columns of [A | b]
    Cols0 = transpose([A ++ [B] || {A, B} <- Rows]),
    Cols = householder(Cols0, 1, N),
    R = [[lists:nth(I, C) || C <- lists:sublist(Cols, N)] || I <- lists:seq(1, N)],
    Qb = lists:sublist(lists:last(Cols), N),
    %% singular: a diagonal entry negligible against its own column's size (the columns'
    %% scales differ by orders of magnitude)
    Sizes = [norm(C) || C <- lists:sublist(Cols0, N)],
    case lists:any(fun({I, Ri}) -> abs(lists:nth(I, Ri)) =< 1.0e-12 * lists:nth(I, Sizes) end, lists:enumerate(R)) of
        true -> singular;
        false -> {ok, upper_solve(R, Qb), R}
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 81–97, `householder`:

```erlang
%% column K's reflection applied to columns K.. (each a list over all rows)
householder(Cols, K, N) when K > N -> Cols;
householder(Cols, K, N) ->
    {Done, [Ck | Rest]} = lists:split(K - 1, Cols),
    {Top, X} = lists:split(K - 1, Ck),
    Alpha = case hd(X) >= 0 of true -> -norm(X); false -> norm(X) end,
    V = [hd(X) - Alpha | tl(X)],
    Vv = dot(V, V),
    Reflect = fun(C) ->
                  {Ct, Cb} = lists:split(K - 1, C),
                  S = 2 * dot(V, Cb) / Vv,
                  Ct ++ [Ci - S * Vi || {Ci, Vi} <- lists:zip(Cb, V)]
              end,
    case Vv == 0 of
        true -> householder(Cols, K + 1, N);
        false -> householder(Done ++ [Top ++ [Alpha | [0.0 || _ <- tl(X)]] | [Reflect(C) || C <- Rest]], K + 1, N)
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 101–108, `upper_solve`:

```erlang
%% R x = B, R upper triangular (rows)
upper_solve(R, B) ->
    N = length(R),
    lists:foldl(fun(I, Xs) ->
                    Ri = lists:nth(I, R),
                    S = lists:sum([lists:nth(J, Ri) * X || {J, X} <- lists:zip(lists:seq(I + 1, N), Xs)]),
                    [(lists:nth(I, B) - S) / lists:nth(I, Ri) | Xs]
                end, [], lists:seq(N, 1, -1)).
```

`apps/swarm/src/swarm_navfilter.erl` lines 110–114, `rtr_inv`:

```erlang
%% (R'R)^-1 = R^-1 R^-T: the inverse's columns by solving R x = e_i
rtr_inv(R) ->
    N = length(R),
    Inv = transpose([upper_solve(R, [case J of I -> 1.0; _ -> 0.0 end || J <- lists:seq(1, N)]) || I <- lists:seq(1, N)]),
    [[dot(Ri, Rj) || Rj <- Inv] || Ri <- Inv].
```

`apps/swarm/src/swarm_navfilter.erl` lines 78–79, `transpose`:

```erlang
transpose([[] | _]) -> [];
transpose(M) -> [[hd(R) || R <- M] | transpose([tl(R) || R <- M])].
```

`apps/swarm/src/swarm_navfilter.erl` lines 197–199, `mat_mul`:

```erlang
mat_mul(A, B) ->
    Bt = transpose(B),
    [[dot(Ra, Cb) || Cb <- Bt] || Ra <- A].
```

`apps/swarm/src/swarm_navfilter.erl` lines 116–116, `dot`:

```erlang
dot(A, B) -> lists:sum([X * Y || {X, Y} <- lists:zip(A, B)]).
```

`apps/swarm/src/swarm_navfilter.erl` lines 99–99, `norm`:

```erlang
norm(X) -> math:sqrt(dot(X, X)).
```

`apps/swarm/src/swarm_navfilter.erl` lines 181–195, `covariance`:

```erlang
%% the estimate's covariance now (see fit_physics_cov/5); null when the fit is singular
covariance(Resid, X, R0, NowOf, Est) ->
    Cols = [[(A - B) / Hi || {A, B} <- lists:zip(Resid(bump(X, I, Hi)), R0)] || {I, Hi} <- lists:enumerate(?H)],
    case lsq([{[lists:nth(J, C) || C <- Cols], 0.0} || J <- lists:seq(1, length(R0))]) of
        {ok, _, Rm} ->
            Dof = max(1, length(R0) - 6),
            S2 = lists:sum([E * E || E <- R0]) / Dof,
            P0 = [[S2 * V || V <- Row] || Row <- rtr_inv(Rm)],
            %% the transition from the state at the window's start to now
            E0 = vec(element(1, Est), element(2, Est)),
            Phi = transpose([[(A - B) / Hi || {A, B} <- lists:zip(vec(element(1, Ei), element(2, Ei)), E0)]
                             || {I, Hi} <- lists:enumerate(?H), Ei <- [NowOf(bump(X, I, Hi))]]),
            mat_mul(mat_mul(Phi, P0), transpose(Phi));
        singular -> null
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 19–41, `fit`:

```erlang
%% Obs: [{T_s, {X, Y, Z}}] (curvilinear, metres), Imp: [{T_s, {Dvx, Dvy, Dvz}}], Now_s
%% -> {ok, {Pos, Vel}, ResidualRms_m} | insufficient | {inconsistent, ResidualRms_m}
fit(N, Obs, Imp, Now) when length(Obs) >= 8 ->
    T0 = lists:min([T || {T, _} <- Obs]),
    Basis = [{{1.0, 0.0, 0.0}, {0.0, 0.0, 0.0}}, {{0.0, 1.0, 0.0}, {0.0, 0.0, 0.0}}, {{0.0, 0.0, 1.0}, {0.0, 0.0, 0.0}},
             {{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}}, {{0.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}, {{0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}}],
    Rows = lists:append([begin
                             Cols = [pos(swarm_relative:hcw(N, B, T - T0)) || B <- Basis],
                             {Ix, Iy, Iz} = impulses(N, Imp, T0, T),
                             [{[element(1, C) || C <- Cols], X - Ix}, {[element(2, C) || C <- Cols], Y - Iy},
                              {[element(3, C) || C <- Cols], Z - Iz}]
                         end || {T, {X, Y, Z}} <- Obs]),
    case lsq(Rows) of
        {ok, X0, _} ->
            Res = math:sqrt(lists:sum([sq(dot(A, X0) - B) || {A, B} <- Rows]) / length(Rows)),
            [A1, A2, A3, A4, A5, A6] = X0,
            put(swarm_navfilter_x0, {T0, {{A1, A2, A3}, {A4, A5, A6}}}),
            {P, V} = swarm_relative:hcw(N, {{A1, A2, A3}, {A4, A5, A6}}, Now - T0),
            {Ip, Iv} = impulses_state(N, Imp, T0, Now),
            {ok, {swarm_orbit:add(P, Ip), swarm_orbit:add(V, Iv)}, Res};
        singular -> insufficient
    end;
fit(_, _, _, _) -> insufficient.
```

`apps/swarm/src/swarm_navfilter.erl` lines 119–139, `fit_physics`:

```erlang
%% -- with the simulation's own physics -------------------------------------------------
%%
%% The linear (CW) model leaves out J2: with no navigation error at all a formation
%% planned from the CW fit reached 46 m (exact states: 21 m). fit_physics/5 fits the
%% member's relative state at the window's start with the same force model the
%% satellites move by (swarm_orbit + swarm_perturb, Mode): the reference from its
%% measured state at that time, the member from the relative state being fitted, both
%% propagated to every measurement (the member's own burns as impulses in its frame),
%% Gauss-Newton from the CW fit's state (numerical Jacobian). Drag at the nominal
%% ballistic coefficient (the manager does not know each satellite's own). (A seventh
%% parameter for the difference of the two satellites' drag was tried: once the drag
%% was made independent of the step it changed nothing but the cost, and was removed.)
%%
%% Obs: [{T_s, Pos, ChiefRV}] (the reference's measured inertial state with each),
%% Imp as fit/4, Now_s, N the mean motion (for the CW start)
%% -> {ok, {Pos, Vel}, ResidualRms_m} | insufficient
fit_physics(Mode, N, Obs, Imp, Now) ->
    case fit_physics_cov(Mode, N, Obs, Imp, Now) of
        {ok, Est, Rms, _} -> {ok, Est, Rms};
        Other -> Other
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 141–175, `fit_physics_cov`:

```erlang
%% fit_physics/5 with the estimate's covariance: {ok, {Pos, Vel}, ResidualRms_m, Cov}
%% (Cov 6x6, rows, in the curvilinear frame now: the fit's (J'J)^-1 scaled by its residual
%% variance, carried from the window's start to now by the fit's own propagation,
%% linearised numerically). The measurements' errors are taken as independent; they are
%% not (each satellite's error is correlated in time), so it can understate.
fit_physics_cov(Mode, N, Obs, Imp, Now) ->
    Obs2 = [{T, P} || {T, P, _} <- Obs],
    case fit(N, Obs2, Imp, Now) of
        {ok, _, _} ->
            {T0, {P0, V0}} = get(swarm_navfilter_x0),
            Sorted = lists:keysort(1, Obs),
            {_, _, Ch0} = hd([O || {T, _, _} = O <- Sorted, T =:= T0]),
            Times = [T || {T, _, _} <- Sorted],
            %% the reference's track is the same for every member of a formation (same
            %% measurement times and states): computed once (kept in the caller's process)
            Chief = memo({chief, Ch0, Times, Mode}, fun() -> chain(Mode, Ch0, T0, Times, []) end),
            Meas = [P || {_, P, _} <- Sorted],
            Resid = fun(X) ->
                        Dep = member_chain(Mode, swarm_relative:from_curv(Ch0, xpos(X), xvel(X)), T0, Times, Imp),
                        lists:append([[A - B || {A, B} <- lists:zip(tuple_to_list(swarm_relative:curv_position(C, D)),
                                                                     tuple_to_list(M))]
                                      || {C, D, M} <- lists:zip3(Chief, Dep, Meas)])
                    end,
            X = gauss_newton(Resid, vec(P0, V0), 4),
            R = Resid(X),
            Rms = math:sqrt(lists:sum([E * E || E <- R]) / length(R)),
            [ChNow] = memo({chief_now, Ch0, Now, Mode}, fun() -> chain(Mode, Ch0, T0, [Now], []) end),
            NowOf = fun(Xa) ->
                        [DepNow] = member_chain(Mode, swarm_relative:from_curv(Ch0, xpos(Xa), xvel(Xa)), T0, [Now], Imp),
                        swarm_relative:to_curv(ChNow, DepNow)
                    end,
            Est = NowOf(X),
            {ok, Est, Rms, covariance(Resid, X, R, NowOf, Est)};
        Other -> Other
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 232–249, `gauss_newton`:

```erlang
%% Gauss-Newton with a forward-difference Jacobian
gauss_newton(_, X, 0) -> X;
gauss_newton(F, X, K) ->
    R0 = F(X),
    H = ?H,
    Cols = [[(A - B) / Hi || {A, B} <- lists:zip(F(bump(X, I, Hi)), R0)] || {I, Hi} <- lists:enumerate(H)],
    Rows = [{[lists:nth(J, C) || C <- Cols], -Rj} || {J, Rj} <- lists:enumerate(R0)],
    case lsq(Rows) of
        {ok, D, _} ->
            X1 = [Xi + Di || {Xi, Di} <- lists:zip(X, D)],
            %% converged: under a centimetre and 0.01 mm/s (far below the measurements' errors)
            {Dp, Rest} = lists:split(3, D),
            case lists:max([abs(Di) || Di <- Dp]) < 0.01 andalso lists:max([abs(Di) || Di <- lists:sublist(Rest, 3)]) < 1.0e-5 of
                true -> X1;
                false -> gauss_newton(F, X1, K - 1)
            end;
        singular -> X
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 209–213, `chain`:

```erlang
%% the states at the given times (ascending), from S at T0
chain(Mode, S, T0, Times, _) ->
    {_, _, Out} = lists:foldl(fun(T, {Tp, Sp, Acc}) -> S1 = step(Mode, Sp, T - Tp), {T, S1, [S1 | Acc]} end,
                              {T0, S, []}, Times),
    lists:reverse(Out).
```

`apps/swarm/src/swarm_navfilter.erl` lines 203–207, `step`:

```erlang
%% one coasting step with the run's perturbations (step-independent: swarm_perturb)
step(_, {R, V}, Dt) when Dt == 0 -> {R, V};
step(Mode, {R, V}, Dt) ->
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    swarm_perturb:perturb(Mode, null, {R, V}, {R1, V1}, Dt).
```

`apps/swarm/src/swarm_navfilter.erl` lines 45–50, `impulses`:

```erlang
%% the position the impulses after T0 have added by T
impulses(N, Imp, T0, T) ->
    lists:foldl(fun({Tb, Dv}, Acc) when Tb > T0, Tb < T ->
                        swarm_orbit:add(Acc, pos(swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb)));
                   (_, Acc) -> Acc
                end, {0.0, 0.0, 0.0}, Imp).
```

`apps/swarm/src/swarm_navfilter.erl` lines 52–57, `impulses_state`:

```erlang
impulses_state(N, Imp, T0, T) ->
    lists:foldl(fun({Tb, Dv}, {Ap, Av}) when Tb > T0, Tb < T ->
                        {P, V} = swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb),
                        {swarm_orbit:add(Ap, P), swarm_orbit:add(Av, V)};
                   (_, Acc) -> Acc
                end, {{0.0, 0.0, 0.0}, {0.0, 0.0, 0.0}}, Imp).
```

`apps/swarm/src/swarm_navfilter.erl` lines 227–230, `kick`:

```erlang
kick({R, V}, {Dr, Dt, Dn}) ->
    {Ur, Ut, Un} = swarm_relative:frame(R, V),
    {R, swarm_orbit:add(V, swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(Dr, Ur), swarm_orbit:scale(Dt, Ut)),
                                           swarm_orbit:scale(Dn, Un)))}.
```

`apps/swarm/src/swarm_navfilter.erl` lines 215–225, `member_chain`:

```erlang
%% the same with the member's own burns as impulses in its own frame (radial, along-track, normal)
member_chain(Mode, S, T0, Times, Imp) ->
    Events = lists:sort([{T, obs} || T <- Times] ++ [{Tb, {imp, Dv}} || {Tb, Dv} <- Imp, Tb > T0]),
    {_, _, Out} = lists:foldl(fun({T, What}, {Tp, Sp, Acc}) ->
                                  S1 = step(Mode, Sp, T - Tp),
                                  case What of
                                      obs -> {T, S1, [S1 | Acc]};
                                      {imp, Dv} -> {T, kick(S1, Dv), Acc}
                                  end
                              end, {T0, S, []}, [E || {T, _} = E <- Events, T =< lists:max(Times)]),
    lists:reverse(Out).
```

`apps/swarm/src/swarm_navfilter.erl` lines 251–251, `bump`:

```erlang
bump(X, I, H) -> [case J of I -> Xj + H; _ -> Xj end || {J, Xj} <- lists:enumerate(X)].
```

`apps/swarm/src/swarm_navfilter.erl` lines 253–265, `memo`:

```erlang
%% a small cache in the process dictionary (the last few keys only)
memo(Key, F) ->
    K = {?MODULE, erlang:phash2(Key)},
    case get(K) of
        undefined ->
            V = F(),
            Keys = case get({?MODULE, keys}) of undefined -> []; L -> L end,
            [erase(Old) || Old <- lists:nthtail(min(length(Keys), 8), Keys)],
            put({?MODULE, keys}, [K | lists:sublist(Keys, 8)]),
            put(K, V),
            V;
        V -> V
    end.
```

`apps/swarm/src/swarm_navfilter.erl` lines 117–117, `sq`:

```erlang
sq(X) -> X * X.
```

`apps/swarm/src/swarm_navfilter.erl` lines 177–177, `vec`:

```erlang
vec({A, B, C}, {D, E, F}) -> [A, B, C, D, E, F].
```

`apps/swarm/src/swarm_navfilter.erl` lines 43–43, `pos`:

```erlang
pos({P, _}) -> P.
```

`apps/swarm/src/swarm_navfilter.erl` lines 200–200, `xpos`:

```erlang
xpos([A, B, C | _]) -> {A, B, C}.
```

`apps/swarm/src/swarm_navfilter.erl` lines 201–201, `xvel`:

```erlang
xvel([_, _, _, D, E, F]) -> {D, E, F}.
```

### `apps/swarm/src/swarm_nav.erl`: `draw`, `measure`, `sigma`

- **Computes:** Gaussian measurement errors (seeded, deterministic per key) added to true states.
- **Used for:** simulated GNSS-like measurements.
- **Ask PQCF for:** seeded normal deviates (reproducible streams).
- **Lean could certify:** none needed beyond the generator's specification.

`apps/swarm/src/swarm_nav.erl` lines 46–51, `draw`:

```erlang
%% two vectors of independent standard normal values, fixed by Key
draw(Key) ->
    S0 = rand:seed_s(exsss, {erlang:phash2(Key), erlang:phash2({Key, 1}), erlang:phash2({Key, 2})}),
    {L, _} = lists:foldl(fun(_, {Acc, S}) -> {X, S1} = rand:normal_s(S), {[X | Acc], S1} end, {[], S0}, lists:seq(1, 6)),
    [A, B, C, D, E, F] = L,
    {{A, B, C}, {D, E, F}}.
```

`apps/swarm/src/swarm_nav.erl` lines 32–44, `measure`:

```erlang
%% The state of satellite Id at the time Now ({R, V}) as navigation gives it
measure(exact, _, _, RV) -> RV;
measure(Mode, Id, Now, {R, V}) ->
    #{abs_m := Am, abs_mps := Av, rel_m := Rm, rel_mps := Rv} = sigma(Mode),
    B = Now div ?BUCKET_NS,
    %% the common part carries the absolute error; with the own part the total is
    %% about the absolute sigma, and the difference of two satellites' errors has
    %% the relative one (two own parts: rel / sqrt 2 each)
    Own = math:sqrt(0.5),
    {Cr, Cv} = draw({common, B}),
    {Or, Ov} = draw({Id, B}),
    {swarm_orbit:add(R, swarm_orbit:add(swarm_orbit:scale(Am, Cr), swarm_orbit:scale(Rm * Own, Or))),
     swarm_orbit:add(V, swarm_orbit:add(swarm_orbit:scale(Av, Cv), swarm_orbit:scale(Rv * Own, Ov)))}.
```

`apps/swarm/src/swarm_nav.erl` lines 28–30, `sigma`:

```erlang
sigma(exact) -> none;
sigma(dgnss) -> #{abs_m => 1.0, abs_mps => 0.01, rel_m => 0.1, rel_mps => 0.0001};
sigma(gnss) -> #{abs_m => 5.0, abs_mps => 0.05, rel_m => 1.0, rel_mps => 0.001}.
```


## 10. Collision probability

### `apps/swarm/src/swarm_pc.erl`: `pc`, `plane`, `required_miss`, `cov_rtn`, `outer`, `add`, `mul`, `zero`

- **Computes:** the collision probability: the combined covariance projected on the encounter plane, the 2-D Gaussian integrated over the hard-body disc; the miss distance that brings it under a threshold.
- **Used for:** decisions by probability.
- **Ask PQCF for:** Pc (Foster/Alfano 2-D integrals), encounter-plane projection, the inverse (required miss).
- **Lean could certify:** the projection's algebra; bounds of the numerical integral's error.

`apps/swarm/src/swarm_pc.erl` lines 50–60, `pc`:

```erlang
%% the probability, from the two states at the closest approach, the combined
%% covariance and the hard-body radius
pc(A, B, Cov, Hbr, _) ->
    {{M1, M2}, {{A11, A12}, {_, A22}}} = plane(A, B, Cov, x),
    Det = A11 * A22 - A12 * A12,
    case Det =< 1.0e-12 of
        true -> case swarm_orbit:norm(swarm_orbit:sub(element(1, B), element(1, A))) < Hbr of true -> 1.0; false -> 0.0 end;
        false ->
            Q = (A22 * M1 * M1 - 2 * A12 * M1 * M2 + A11 * M2 * M2) / Det,
            min(1.0, Hbr * Hbr / (2 * math:sqrt(Det)) * math:exp(-Q / 2))
    end.
```

`apps/swarm/src/swarm_pc.erl` lines 32–46, `plane`:

```erlang
%% the encounter plane at the closest approach: {M2, C2}, the miss and the covariance
%% in it, from the two states at that time and the combined covariance
plane({Ra, Va}, {Rb, Vb}, Cov, _) ->
    Miss = swarm_orbit:sub(Rb, Ra),
    U = swarm_orbit:unit(swarm_orbit:sub(Vb, Va)),
    Perp = swarm_orbit:sub(Miss, swarm_orbit:scale(swarm_orbit:dot(Miss, U), U)),
    E1 = case swarm_orbit:norm(Perp) > 1.0e-9 of
             true -> swarm_orbit:unit(Perp);
             false -> swarm_orbit:unit(swarm_orbit:cross(U, case abs(element(3, U)) < 0.9 of
                                                                true -> {0.0, 0.0, 1.0};
                                                                false -> {1.0, 0.0, 0.0} end))
         end,
    E2 = swarm_orbit:cross(U, E1),
    Q = fun(A, B) -> swarm_orbit:dot(A, mul(Cov, B)) end,
    {{swarm_orbit:dot(Miss, E1), swarm_orbit:dot(Miss, E2)}, {{Q(E1, E1), Q(E1, E2)}, {Q(E2, E1), Q(E2, E2)}}}.
```

`apps/swarm/src/swarm_pc.erl` lines 62–73, `required_miss`:

```erlang
%% the least miss for which the probability is at most Thr whatever the miss's
%% direction in the plane (the worst direction is along the covariance's major axis):
%% d = s1 sqrt(2 ln(R^2 / (2 s1 s2 Thr)))
required_miss({{A11, A12}, {_, A22}}, Hbr, Thr) ->
    Tr = A11 + A22, Det = A11 * A22 - A12 * A12,
    L1 = Tr / 2 + math:sqrt(max(0.0, Tr * Tr / 4 - Det)),
    L2 = max(1.0e-12, Tr / 2 - math:sqrt(max(0.0, Tr * Tr / 4 - Det))),
    Arg = Hbr * Hbr / (2 * math:sqrt(L1 * L2) * Thr),
    case Arg =< 1.0 of
        true -> 0.0;
        false -> math:sqrt(L1) * math:sqrt(2 * math:log(Arg))
    end.
```

`apps/swarm/src/swarm_pc.erl` lines 24–28, `cov_rtn`:

```erlang
%% A diagonal covariance in a body's radial / along-track / normal frame ({Sr, St, Sn},
%% 1-sigma metres), in the inertial frame: sum of s_i^2 u_i u_i'
cov_rtn({R, V}, {Sr, St, Sn}) ->
    {Ur, Ut, Un} = swarm_relative:frame(R, V),
    lists:foldl(fun({S, U}, Acc) -> add(Acc, outer(S * S, U)) end, zero(), [{Sr, Ur}, {St, Ut}, {Sn, Un}]).
```

`apps/swarm/src/swarm_pc.erl` lines 30–30, `outer`:

```erlang
outer(K, {A, B, C}) -> [[K * A * A, K * A * B, K * A * C], [K * B * A, K * B * B, K * B * C], [K * C * A, K * C * B, K * C * C]].
```

`apps/swarm/src/swarm_pc.erl` lines 22–22, `add`:

```erlang
add(A, B) -> [[X + Y || {X, Y} <- lists:zip(Ra, Rb)] || {Ra, Rb} <- lists:zip(A, B)].
```

`apps/swarm/src/swarm_pc.erl` lines 48–48, `mul`:

```erlang
mul(M, {X, Y, Z}) -> list_to_tuple([A * X + B * Y + C * Z || [A, B, C] <- M]).
```

`apps/swarm/src/swarm_pc.erl` lines 20–20, `zero`:

```erlang
zero() -> [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]].
```

### `apps/swarm_api/src/swarm_conj.erl`: `sigma_rtn`, `sq`

- **Computes:** the along-track uncertainty growing with the time to the encounter: sqrt(σ² + (g t)²).
- **Used for:** the growing-uncertainty option.
- **Ask PQCF for:** covariance propagation (linear, along the state transition) rather than this model.
- **Lean could certify:** none for the formula itself.

`apps/swarm_api/src/swarm_conj.erl` lines 305–308, `sigma_rtn`:

```erlang
%% the object's sigma (radial, along-track, normal) predicted Left seconds before its encounter
sigma_rtn(#{sigma_rtn := {Sr, St, Sn}, growth_mps := G}, Left) when G > 0 ->
    {Sr, math:sqrt(St * St + sq(G * max(0.0, Left))), Sn};
sigma_rtn(#{sigma_rtn := S}, _) -> S.
```

`apps/swarm_api/src/swarm_conj.erl` lines 310–310, `sq`:

```erlang
sq(X) -> X * X.
```


## 11. Closest approach and screening

### `apps/swarm/src/swarm_conjunction.erl`: `closest`, `closest_traj`, `local_minima`, `inner`, `refine`, `golden`, `base`, `rel_speed_from`, `radial_band`, `distance_at`

- **Computes:** the closest approach of two trajectories: samples, every local minimum refined by golden-section search; perigee and apogee radii of an orbit (the screening's radial filter).
- **Used for:** all screening and planning.
- **Ask PQCF for:** time of closest approach (TCA) finding, radial/apsis filters.
- **Lean could certify:** the radial band contains the orbit (perigee ≤ r ≤ apogee from the conic).

`apps/swarm/src/swarm_conjunction.erl` lines 31–37, `closest`:

```erlang
%% #{tca_s, miss_m, rel_speed_mps}
%% The bodies move as the satellites do (advance/2: with the run's perturbations; two-body
%% motion predicted the passes of a J2 run with the Earth's flattening left out). The
%% samples are taken walking forward, each from the one before; a minimum is refined
%% from the sample before it.
closest({_, _} = A, {_, _} = B, From, To, Step) when To > From, Step > 0 ->
    closest_traj(trajectory(A, From, To, Step), trajectory(B, From, To, Step)).
```

`apps/swarm/src/swarm_conjunction.erl` lines 47–59, `closest_traj`:

```erlang
%% the closest approach of two bodies from their trajectories (the same samples)
closest_traj({From, H, La}, {From, H, Lb}) ->
    {Sa, Sb} = {list_to_tuple(La), list_to_tuple(Lb)},
    N = tuple_size(Sa),
    To = From + H * (N - 1),
    Samples = [{From + H * (I - 1), swarm_orbit:norm(swarm_orbit:sub(element(1, element(I, Sa)), element(1, element(I, Sb))))}
               || I <- lists:seq(1, N)],
    At = {From, H, Sa, Sb},
    Minima = local_minima(Samples),
    Refined = [refine(At, T, H, From, To) || {T, D} <- Minima, D < ?REFINE_M],
    {Tca, Miss} = lists:foldl(fun({T, D}, {_, BD}) when D < BD -> {T, D}; (_, Acc) -> Acc end,
                              hd(lists:keysort(2, Samples)), Refined),
    #{tca_s => Tca, miss_m => Miss, rel_speed_mps => rel_speed_from(At, Tca, H, From)}.
```

`apps/swarm/src/swarm_conjunction.erl` lines 146–149, `local_minima`:

```erlang
local_minima([_] = L) -> L;
local_minima([{_, D0} = F, {_, D1} | _] = L) ->
    First = [F || D0 =< D1],
    First ++ inner(L).
```

`apps/swarm/src/swarm_conjunction.erl` lines 151–154, `inner`:

```erlang
inner([{_, A}, {_, B} = M, {_, C} = N | Rest]) when B =< A, B =< C -> [M | inner([M, N | Rest])];
inner([_, M, N | Rest]) -> inner([M, N | Rest]);
inner([{_, A}, {_, B} = L]) when B =< A -> [L];
inner(_) -> [].
```

`apps/swarm/src/swarm_conjunction.erl` lines 68–73, `refine`:

```erlang
%% the least distance within one sample on each side of T, from the sample before
refine(At, T, H, From, To) ->
    Lo = max(From, T - H), Hi = min(To, T + H),
    {Base, {Sa, Sb}} = base(At, Lo, H, From),
    D = fun(X) -> swarm_orbit:norm(swarm_orbit:sub(element(1, advance(Sa, X - Base)), element(1, advance(Sb, X - Base)))) end,
    golden(D, Lo, Hi, ?GOLDEN_ITER).
```

`apps/swarm/src/swarm_conjunction.erl` lines 156–163, `golden`:

```erlang
golden(D, Lo, Hi, 0) -> T = (Lo + Hi) / 2, {T, D(T)};
golden(D, Lo, Hi, K) ->
    X1 = Hi - ?PHI * (Hi - Lo),
    X2 = Lo + ?PHI * (Hi - Lo),
    case D(X1) < D(X2) of
        true -> golden(D, Lo, X2, K - 1);
        false -> golden(D, X1, Hi, K - 1)
    end.
```

`apps/swarm/src/swarm_conjunction.erl` lines 75–78, `base`:

```erlang
%% the sample at or before X: {its time, {A's state, B's state}}
base({From, H, Sa, Sb}, X, _, _) ->
    K = min(tuple_size(Sa) - 1, max(0, floor((X - From) / H + 1.0e-9))),
    {From + H * K, {element(K + 1, Sa), element(K + 1, Sb)}}.
```

`apps/swarm/src/swarm_conjunction.erl` lines 80–83, `rel_speed_from`:

```erlang
rel_speed_from(At, T, H, From) ->
    {Base, {Sa, Sb}} = base(At, T, H, From),
    {_, Va} = advance(Sa, T - Base), {_, Vb} = advance(Sb, T - Base),
    swarm_orbit:norm(swarm_orbit:sub(Va, Vb)).
```

`apps/swarm/src/swarm_conjunction.erl` lines 129–141, `radial_band`:

```erlang
%% Perigee and apogee radius of the orbit through {R, V}, metres.
radial_band(R, V) ->
    Mu = swarm_orbit:mu(),
    Rn = swarm_orbit:norm(R),
    E = swarm_orbit:dot(V, V) / 2 - Mu / Rn,
    Hm = swarm_orbit:norm(swarm_orbit:cross(R, V)),
    case E < 0 of
        true ->
            A = -Mu / (2 * E),
            Ecc = math:sqrt(max(0.0, 1 + 2 * E * Hm * Hm / (Mu * Mu))),
            {A * (1 - Ecc), A * (1 + Ecc)};
        false -> {Hm * Hm / (2 * Mu), infinity}      %% not bound: any radius beyond perigee
    end.
```

`apps/swarm/src/swarm_conjunction.erl` lines 143–144, `distance_at`:

```erlang
distance_at(A, B, T) ->
    swarm_orbit:norm(swarm_orbit:sub(element(1, advance(A, T)), element(1, advance(B, T)))).
```

### `apps/swarm/src/swarm_screen.erl`: `segments_min`, `step`, `encounters`, `pair`

- **Computes:** the least distance between two bodies moving linearly over a step (the closest point of two segments), within a spatial grid.
- **Used for:** catalogue-size screening.
- **Ask PQCF for:** closest approach of two linear motions; spatial hashing.
- **Lean could certify:** the closed-form minimum of the quadratic distance on [0, 1].

`apps/swarm/src/swarm_screen.erl` lines 84–91, `segments_min`:

```erlang
%% the least distance of two points moving uniformly from A0 to A1 and B0 to B1 over the
%% same step
segments_min(A0, A1, B0, B1) ->
    D0 = swarm_orbit:sub(A0, B0),
    W = swarm_orbit:sub(swarm_orbit:sub(A1, A0), swarm_orbit:sub(B1, B0)),
    Ww = swarm_orbit:dot(W, W),
    T = case Ww > 0.0 of true -> max(0.0, min(1.0, -swarm_orbit:dot(D0, W) / Ww)); false -> 0.0 end,
    swarm_orbit:norm(swarm_orbit:add(D0, swarm_orbit:scale(T, W))).
```

`apps/swarm/src/swarm_screen.erl` lines 64–82, `step`:

```erlang
%% the pairs sharing a cell over step K whose paths, as straight segments, come within
%% the margin of each other (the segments' closest distance: a quadratic in the step's
%% fraction; without this test a cell's neighbours 100 km apart were all refined)
step(States, Next, Admit, K, Margin, Acc) ->
    Cells = lists:foldl(
              fun({{Id, Tag, {{Xa, Ya, Za} = P0, _}}, {_, _, {{Xb, Yb, Zb} = P1, _}}}, M) ->
                  Lo = fun(P, Q) -> floor((min(P, Q) - Margin) / ?CELL_M) end,
                  Hi = fun(P, Q) -> floor((max(P, Q) + Margin) / ?CELL_M) end,
                  E = {Id, Tag, P0, P1},
                  lists:foldl(fun(C, M1) -> maps:update_with(C, fun(L) -> [E | L] end, [E], M1) end, M,
                              [{I, J, L} || I <- lists:seq(Lo(Xa, Xb), Hi(Xa, Xb)), J <- lists:seq(Lo(Ya, Yb), Hi(Ya, Yb)),
                                            L <- lists:seq(Lo(Za, Zb), Hi(Za, Zb))])
              end, #{}, lists:zip(States, Next)),
    maps:fold(fun(_, [_, _ | _] = In, A0) ->
                      [{pair(Ia, Ib), K} || {Ia, Ta, A0a, A1a} <- In, {Ib, Tb, B0, B1} <- In, Ia < Ib,
                                            Admit(Ta, Tb) orelse Admit(Tb, Ta),
                                            segments_min(A0a, A1a, B0, B1) < Margin] ++ A0;
                 (_, _, A0) -> A0
              end, Acc, Cells).
```

`apps/swarm/src/swarm_screen.erl` lines 96–102, `encounters`:

```erlang
%% consecutive steps (gaps of at most 3) as one encounter
encounters([]) -> [];
encounters([K | Ks]) ->
    {Cur, Rest} = lists:foldl(fun(X, {[H | _] = C, R}) when X - H =< 3 -> {[X | C], R};
                                 (X, {C, R}) -> {[X], [lists:reverse(C) | R]}
                              end, {[K], []}, Ks),
    lists:reverse([lists:reverse(Cur) | Rest]).
```

`apps/swarm/src/swarm_screen.erl` lines 93–94, `pair`:

```erlang
pair(A, B) when A < B -> {A, B};
pair(A, B) -> {B, A}.
```


## 12. Maneuver planning and burn physics

### `apps/swarm/src/swarm_avoid.erl`: `search`, `grow`, `bisect`, `whole`, `burn_s`, `propellant`, `predict`, `miss_after`, `against`, `cluster_min`

- **Computes:** the least Δv clearing a target: doubling then bisection; burn duration M Δv / T; propellant by Tsiolkovsky; the miss after a burn (a planned burn integrated, its coast screened).
- **Used for:** collision avoidance planning.
- **Ask PQCF for:** root finding (bisection, Brent), the rocket equation.
- **Lean could certify:** bisection's bracketing invariant; Tsiolkovsky's formula from the mass-flow ODE.

`apps/swarm/src/swarm_avoid.erl` lines 230–235, `search`:

```erlang
%% The least dv in (0, MaxDv] with F(dv) >= Target: doubling, then bisection.
search(F, Target, MaxDv) ->
    case grow(F, Target, ?DV0, MaxDv) of
        {ok, Lo, Hi} -> {ok, bisect(F, Target, Lo, Hi, ?BISECT)};
        error -> error
    end.
```

`apps/swarm/src/swarm_avoid.erl` lines 237–243, `grow`:

```erlang
grow(F, Target, Dv, MaxDv) ->
    D = min(Dv, MaxDv),
    case F(D) >= Target of
        true -> {ok, D / 2, D};
        false when D >= MaxDv -> error;
        false -> grow(F, Target, Dv * 2, MaxDv)
    end.
```

`apps/swarm/src/swarm_avoid.erl` lines 245–251, `bisect`:

```erlang
bisect(_, _, _, Hi, 0) -> Hi;
bisect(F, Target, Lo, Hi, K) ->
    Mid = (Lo + Hi) / 2,
    case F(Mid) >= Target of
        true -> bisect(F, Target, Lo, Mid, K - 1);
        false -> bisect(F, Target, Mid, Hi, K - 1)
    end.
```

`apps/swarm/src/swarm_avoid.erl` lines 286–292, `whole`:

```erlang
whole(_, _, _, _, _, 0) -> error;
whole(MissAfter, Dir, Dv, Target, MaxDv, K) ->
    case MissAfter(Dir, Dv) >= Target of
        true -> {ok, Dv};
        false when Dv >= MaxDv -> error;
        false -> whole(MissAfter, Dir, min(MaxDv, Dv * 1.25), Target, MaxDv, K - 1)
    end.
```

`apps/swarm/src/swarm_avoid.erl` lines 294–294, `burn_s`:

```erlang
burn_s(#{mass_kg := M, thrust_n := T}, Dv) -> M * Dv / T.
```

`apps/swarm/src/swarm_avoid.erl` lines 296–297, `propellant`:

```erlang
%% Tsiolkovsky: what the burn uses
propellant(#{mass_kg := M, isp_s := Isp}, Dv) -> M * (1 - math:exp(-Dv / (Isp * 9.80665))).
```

`apps/swarm/src/swarm_avoid.erl` lines 253–266, `predict`:

```erlang
%% The satellite after its burn: {BurnEnd_s, {R, V}} (the burn integrated by the
%% physics), the burn starting Delay seconds from now (coasting until then).
predict(S, Dir, Dv, Step) -> predict(S, Dir, Dv, Step, 0.0).

predict(#{mass_kg := M, propellant_kg := P, thrust_n := T, isp_s := Isp} = S, Dir, Dv, _Step, Delay) ->
    D0 = burn_s(S, Dv),
    {R0, V0} = swarm_conjunction:advance({maps:get(pos_m, S), maps:get(vel_mps, S)}, Delay),
    Res = swarm_physics:advance(#{sat_id => <<"plan">>, state_version => 0, from_ns => 0, to_ns => max(1, round(D0 * 1.0e9)),
                                  state => #{pos_m => R0, vel_mps => V0,
                                             mass_kg => M, propellant_kg => P},
                                  burn => #{start_ns => 0, end_ns => max(1, round(D0 * 1.0e9)), thrust_n => T,
                                            isp_s => Isp, direction => Dir}}),
    #{state := #{pos_m := R1, vel_mps := V1}} = Res,
    {Delay + D0, {R1, V1}}.
```

`apps/swarm/src/swarm_avoid.erl` lines 268–270, `miss_after`:

```erlang
%% the satellite's least distance from the object after its burn
miss_after(S, ObjTraj, Dir, Dv, Step, Delay) ->
    maps:get(miss_m, against(predict(S, Dir, Dv, Step, Delay), ObjTraj)).
```

`apps/swarm/src/swarm_avoid.erl` lines 272–284, `against`:

```erlang
%% the closest approach of a body at state RV, D seconds from now, to another body's
%% trajectory (swarm_conjunction:trajectory/4 from now): the body carried (coasting) to
%% the trajectory's sample at or before D and compared with it from there, sample by
%% sample. Back, not forward: carried to the next sample, a closest approach between D
%% and it was missed. (A burn ends two steps before the closest approach, so none falls
%% in the stretch carried back over.)
against({D, RV}, {From, Hs, States}) ->
    K = min(length(States) - 2, max(0, floor((D - From) / Hs + 1.0e-9))),
    Tk = From + K * Hs,
    Rest = lists:nthtail(K, States),
    %% (trajectory/4 takes its state as at time 0: the body is at Tk already)
    {_, _, Own} = swarm_conjunction:trajectory(swarm_conjunction:advance(RV, Tk - D), 0.0, (length(Rest) - 1) * Hs, Hs),
    swarm_conjunction:closest_traj({Tk, Hs, Own}, {Tk, Hs, Rest}).
```

`apps/swarm/src/swarm_avoid.erl` lines 301–314, `cluster_min`:

```erlang
%% The least distance between any two satellites of the cluster over the
%% horizon, sampled every Step from the latest burn end ({Delay, {R, V}} each).
%% each satellite's trajectory once, from the last burn's end on, the pairs compared
%% sample by sample (advanced from its start to every sample, as at first, a plan took
%% minutes with the perturbations on)
cluster_min(Moved, H, Step) ->
    T0 = lists:max([D || {_, {D, _}} <- Moved] ++ [D || {_, D, _} <- Moved]),
    States = [case X of {Id, {D, RV}} -> {Id, D, RV}; {Id, D, RV} -> {Id, D, RV} end || X <- Moved],
    N = max(1, floor((H - T0) / Step)),
    Trajs = [{Id, [R || {R, _} <- element(3, swarm_conjunction:trajectory(swarm_conjunction:advance(RV, T0 - D),
                                                                            0.0, N * Step, Step))]}
             || {Id, D, RV} <- States],
    lists:min([infinity | [swarm_orbit:norm(swarm_orbit:sub(A, B))
                           || {IA, Ta} <- Trajs, {IB, Tb} <- Trajs, IA < IB, {A, B} <- lists:zip(Ta, Tb)]]).
```

### `apps/swarm/src/sat_rules.erl`: `checks`

- **Computes:** the Safety Validator's figures: Δv by Tsiolkovsky, kinetic jet power T Isp g0 / (2η), the burn's energy.
- **Used for:** every burn's approval.
- **Ask PQCF for:** the rocket equation and jet power (same as above).
- **Lean could certify:** the formulas from their definitions.

`apps/swarm/src/sat_rules.erl` lines 43–61, `checks`:

```erlang
checks(_Req, St, Dur, P) ->
    #{sim_ns := Now, mass_kg := M, propellant_kg := Prop, thrust_n := T, isp_s := Isp} = St,
    Mdot = T / (Isp * ?G0),
    Used = Mdot * Dur,
    Dv = case M - Used > 0 of
        true -> Isp * ?G0 * math:log(M / (M - Used));
        false -> infinity
    end,
    PowerW = T * Isp * ?G0 / (2 * maps:get(efficiency, P)),
    EnergyWh = PowerW * Dur / 3600,
    Reject = [R || {R, true} <- [
        {delta_v_exceeds_limit, Dv =:= infinity orelse Dv > maps:get(max_delta_v_mps, P)},
        {burn_too_long, Dur > maps:get(max_burn_s, P)},
        {propellant_reserve, Prop - Used < maps:get(min_propellant_reserve_kg, P)},
        {insufficient_power, maps:get(battery_wh, St, 0.0) - EnergyWh < maps:get(battery_min_wh, P)},
        {thermal_envelope, not in_range(maps:get(temp_k, St, null), maps:get(temp_min_k, P), maps:get(temp_max_k, P))},
        {conflicting_burn, overlaps(maps:get(active_burn, St, undefined), Now)},
        {propulsion_fault, maps:get(propulsion, St, ok) =/= ok}]],
    {Reject, #{delta_v_mps => Dv, propellant_kg => Used, electrical_power_w => PowerW, energy_wh => EnergyWh}}.
```

### `apps/swarm/src/sat_entity.erl`: `altitude_km`, `sk_decision`

- **Computes:** mean altitude from the orbital energy (semi-major axis − Earth radius); station-keeping's Δv ≈ v Δa / 2a.
- **Used for:** station keeping, readings.
- **Ask PQCF for:** Gauss's variational equations / the vis-viva relation.
- **Lean could certify:** the first-order relation from vis-viva.

`apps/swarm/src/sat_entity.erl` lines 200–202, `altitude_km`:

```erlang
altitude_km(#sat{pos_m = R, vel_mps = V}) ->
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    (A - swarm_orbit:earth_radius()) / 1000.0.
```

`apps/swarm/src/sat_entity.erl` lines 182–194, `sk_decision`:

```erlang
%% What a station-keeping version decides: none, or {Direction, Seconds}.
sk_decision(#{target_alt_km := Target} = G, P, S) ->
    Tol = maps:get(tolerance_km, G, 0.5),
    Alt = altitude_km(S),
    case abs(Alt - Target) > Tol of
        false -> none;
        true ->
            A = swarm_orbit:norm(S#sat.pos_m),
            Dv = swarm_orbit:norm(S#sat.vel_mps) * abs(Target - Alt) * 1000.0 / (2 * A),
            Dur = max(maps:get(min_burn_s, P), min(maps:get(max_burn_s, P),
                      round(maps:get(gain, P) * Dv * S#sat.mass_kg / S#sat.thrust_n))),
            {case Alt < Target of true -> prograde; false -> retrograde end, Dur}
    end.
```

### `apps/swarm_api/src/swarm_conj.erl`: `debris`, `begin_return`, `next_phase`, `period`

- **Computes:** debris placed to pass a satellite at a given miss and angle; the return to the slot's timing (the drift's effective start weighted by each burn's sign; drift back over whole orbits; the orbital period).
- **Used for:** the collision scenario.
- **Ask PQCF for:** (control logic; its formulas: the period, linearised along-track drift 3Δv t).
- **Lean could certify:** the linearised drift from HCW.

`apps/swarm_api/src/swarm_conj.erl` lines 358–372, `debris`:

```erlang
%% At Tca the object is Miss metres radially above the satellite, its velocity the
%% satellite's turned by Angle about the radial and Speed times as fast: an
%% elliptical orbit of another period, so the two meet closely once, not at the
%% same crossing point on every orbit (as an object of the same period would). Placed
%% with the motion the bodies really have (swarm_conjunction:advance/2, the run's
%% perturbations): placed by two-body motion, under J2 an object planned to pass at 3 km
%% passed at 17 to 361 km.
debris({R, V}, Tca, Miss, Angle, Speed) ->
    {Rt, Vt0} = swarm_conjunction:advance({R, V}, float(Tca)),
    Vt = swarm_orbit:scale(Speed, Vt0),
    U = swarm_orbit:unit(Rt),
    Vo = swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(math:cos(Angle), Vt),
                                         swarm_orbit:scale(math:sin(Angle), swarm_orbit:cross(U, Vt))),
                         swarm_orbit:scale(swarm_orbit:dot(U, Vt) * (1 - math:cos(Angle)), U)),
    swarm_conjunction:advance({swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)), Vo}, -float(Tca)).
```

`apps/swarm_api/src/swarm_conj.erl` lines 849–865, `begin_return`:

```erlang
begin_return(Now, #{references := Refs} = Ev, Since) ->
    Burns = [E || #{entity_ids := [Id], sim_time_ns := T, payload := #{type := burn, status := accepted} = P} = E
                    <- ese_events:since(0, [command_decided], 1_000_000), is_map_key(Id, Refs),
                    max(T, maps:get(start_ns, P, T)) >= maps:get(Id, Since)],
    Nets = maps:from_list(
             [{Id, #{sign => Sg, d => abs(Net), tbar => Tbar, phase => 0, next_at => Now}}
              || {Id, Bs} <- maps:to_list(maps:groups_from_list(fun(#{entity_ids := [I]}) -> I end, Burns)),
                 Net <- [lists:sum([sign(maps:get(direction, P)) * maps:get(duration_s, P) || #{payload := P} <- Bs])],
                 abs(Net) >= 1.0,
                 Sg <- [case Net > 0 of true -> 1; false -> -1 end],
                 %% from each burn's start: a burn planned ahead starts after its command was
                 %% accepted (taken from the acceptance, the drift back lasted too long and
                 %% every satellite ended ~114 m past its slot). Weighted with each burn's sign:
                 %% the drift is Net * (t - Tbar) only so (burns in both directions)
                 Tbar <- [lists:sum([sign(maps:get(direction, P)) * max(T, maps:get(start_ns, P, T)) * maps:get(duration_s, P)
                                     || #{sim_time_ns := T, payload := P} <- Bs]) / Net]]),
    note(Ev#{return := #{state => running, t_stop => Now, sats => Nets}, return_status => returning}, returning, Now).
```

`apps/swarm_api/src/swarm_conj.erl` lines 923–938, `next_phase`:

```erlang
%% the phase after the burn that started at First (its pieces one after the other)
next_phase(0, _Now, Id, X, First, D) ->
    %% the drift back starts a whole number of orbits after the burns that started the
    %% drift: then the four burns' oscillations (each leaves an ellipse ~4 dv/n along the
    %% track) cancel. Started as soon as the stop had ended, the satellites came back to
    %% some 50 m from their slots.
    T1 = First + round((D + 120) * ?S),
    Per = round(period(Id) * ?S),
    Tb = round(maps:get(tbar, X)),
    X#{phase := 1, t_stop0 => First, next_at := Tb + Per * ceil((T1 - Tb) / Per)};
next_phase(1, Now, _Id, X, First, _D) ->
    %% drift back as long as it drifted away (from the burns' mean time to the stop)
    Away = maps:get(t_stop0, X, Now) - maps:get(tbar, X),
    X#{phase := 2, next_at := First + round(max(0, Away))};
next_phase(2, _Now, _Id, X, First, D) ->
    X#{phase := 3, next_at := First + round((D + 120) * ?S)}.
```

`apps/swarm_api/src/swarm_conj.erl` lines 940–943, `period`:

```erlang
period(Id) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(ese:whereis(Id)),
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    2 * math:pi() * math:sqrt(A * A * A / swarm_orbit:mu()).
```


## 13. Statistics

### `eagent-swarm-engine/src/ese_metrics.erl`: `hist`, `quantile`, `pct`, `pcts`, `avg`, `bucket`, `index`, `bit_length`

- **Computes:** percentiles from a log-bucketed histogram; averages.
- **Used for:** eSE's metrics.
- **Ask PQCF for:** histogram quantiles, streaming statistics.
- **Lean could certify:** the quantile's bracket (the true value lies in the reported bucket).

`eagent-swarm-engine/src/ese_metrics.erl` lines 167–178, `hist`:

```erlang
hist(H) ->
    {_, C} = persistent_term:get(?KEY),
    Base = (index(H, ?HIST) - 1) * ?BUCKETS,
    Counts = [counters:get(C, Base + B) || B <- lists:seq(1, ?BUCKETS)],
    Total = lists:sum(Counts),
    Upper = fun(B) -> (1 bsl (B - 1)) end,          %% bucket B ends below 2^(B-1) us
    Q = fun(P) -> quantile(Counts, Total * P, 1, 0, Upper) end,
    case Total of
        0 -> #{count => 0};
        _ -> #{count => Total, p50 => Q(0.50), p95 => Q(0.95), p99 => Q(0.99),
               max => Upper(lists:max([B || {B, N} <- lists:enumerate(Counts), N > 0]))}
    end.
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 180–185, `quantile`:

```erlang
quantile([N | Rest], Target, B, Acc, Upper) ->
    case Acc + N >= Target of
        true -> Upper(B);
        false -> quantile(Rest, Target, B + 1, Acc + N, Upper)
    end;
quantile([], _, B, _, Upper) -> Upper(B).
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 198–198, `pct`:

```erlang
pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 196–197, `pcts`:

```erlang
pcts([]) -> #{};
pcts(L) -> #{p50 => pct(L, 50), p95 => pct(L, 95), p99 => pct(L, 99), max => lists:last(L)}.
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 193–194, `avg`:

```erlang
avg([]) -> 0.0;
avg(L) -> lists:sum(L) / length(L).
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 161–162, `bucket`:

```erlang
bucket(Us) when Us < 1 -> 1;
bucket(Us) -> min(?BUCKETS, 1 + bit_length(trunc(Us))).
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 189–191, `index`:

```erlang
index(X, L) -> index(X, L, 1).
index(X, [X | _], I) -> I;
index(X, [_ | T], I) -> index(X, T, I + 1).
```

`eagent-swarm-engine/src/ese_metrics.erl` lines 164–165, `bit_length`:

```erlang
bit_length(0) -> 0;
bit_length(N) -> 1 + bit_length(N bsr 1).
```

### `apps/swarm_api/src/swarm_formations.erl`: `rms`

- **Computes:** root mean square.
- **Used for:** navigation errors.
- **Ask PQCF for:** basic statistics.
- **Lean could certify:** none needed.

`apps/swarm_api/src/swarm_formations.erl` lines 915–916, `rms`:

```erlang
rms([]) -> 0.0;
rms(L) -> math:sqrt(lists:sum([X * X || X <- L]) / length(L)).
```

