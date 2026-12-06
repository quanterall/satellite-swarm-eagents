%% swarm_orbit.erl
%% Two-body orbital mechanics, pure and deterministic (specification §10.3).
%%
%% Frame: an Earth-centred inertial frame, called "ECI-J2000-twobody" in every
%% state and result (§10.4): with two-body motion only, no precession or
%% rotation is modelled, so the frame needs no realization beyond its name.
%% Units: metres, metres per second, seconds (SI). The central body:
%% mu = 3.986004418e14 m^3/s^2 (Earth, IERS), radius 6,378,137 m (WGS-84).
%%
%% propagate/3 is the universal-variable Kepler solution (Curtis, Orbital
%% Mechanics for Engineering Students, algorithms 3.3 and 3.4): exact for the
%% two-body problem on elliptic, parabolic and hyperbolic orbits, solved by
%% Newton's method on the universal anomaly.
-module(swarm_orbit).

-export([mu/0, earth_radius/0, frame/0,
         propagate/3, circular/4, period/1, energy/2, elements/2]).
-export([add/2, sub/2, scale/2, dot/2, cross/2, norm/1, unit/1]).
-export([keplerian/2]).

-define(MU, 3.986004418e14).
-define(RE, 6378137.0).
-define(TOL, 1.0e-12).          %% Newton's step, relative to the universal anomaly
-define(MAX_ITER, 50).

mu() -> ?MU.
earth_radius() -> ?RE.
frame() -> <<"ECI-J2000-twobody">>.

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

clamp(X) -> max(-1.0, min(1.0, X)).
angle(Cos, true) -> math:acos(clamp(Cos));
angle(Cos, false) -> 2 * math:pi() - math:acos(clamp(Cos)).
%% into [0, 2pi); within 1e-9 of 2pi is 0 (rounding, not a different angle)
mod2pi(X) ->
    P = 2 * math:pi(),
    Y = math:fmod(X, P),
    Z = case Y < 0 of true -> Y + P; false -> Y end,
    case Z > P - 1.0e-9 of true -> 0.0; false -> Z end.

%% Orbital period (s) of an orbit with semi-major axis A (m).
period(A) when is_float(A), A > 0 -> 2 * math:pi() * math:sqrt(A * A * A / ?MU).

%% Specific orbital energy (J/kg).
energy(R, V) -> dot(V, V) / 2 - ?MU / norm(R).

%% Classical elements, derived for reporting (§10.3): #{a_m, e, inc_rad}.
elements(R, V) ->
    H = cross(R, V),
    Ev = sub(scale(1.0 / ?MU, cross(V, H)), unit(R)),
    E = energy(R, V),
    #{a_m => -?MU / (2 * E), e => norm(Ev), inc_rad => math:acos(element(3, H) / norm(H))}.

%% -- vectors -------------------------------------------------------------------

add({A, B, C}, {D, E, F}) -> {A + D, B + E, C + F}.
sub({A, B, C}, {D, E, F}) -> {A - D, B - E, C - F}.
scale(K, {A, B, C}) -> {K * A, K * B, K * C}.
dot({A, B, C}, {D, E, F}) -> A * D + B * E + C * F.
cross({A, B, C}, {D, E, F}) -> {B * F - C * E, C * D - A * F, A * E - B * D}.
norm(V) -> math:sqrt(dot(V, V)).
unit(V) -> scale(1.0 / norm(V), V).
