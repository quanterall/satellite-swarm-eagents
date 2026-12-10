%% swarm_orbit.erl
%% Two-body orbital mechanics, pure and deterministic (specification §10.3).
%%
%% Frame: an Earth-centred inertial frame, called "ECI-J2000-twobody" in every
%% state and result (§10.4): with two-body motion only, no precession or
%% rotation is modelled, so the frame needs no realization beyond its name.
%% Units: metres, metres per second, seconds (SI). The central body:
%% mu = 3.986004418e14 m^3/s^2 (Earth, IERS), radius 6,378,137 m (WGS-84).
%%
%% The math is PQCF's (github.com/quanterall/pqcf), implemented and certified
%% with Lean 4 there at this project's request: the vectors (pq_vec3) and the
%% two-body motion (pq_kepler: the universal-variable Kepler solution, Curtis
%% algorithms 3.3 and 3.4, on elliptic, parabolic and hyperbolic orbits). This
%% module keeps the engine's constants and its names for them; PQCF's agree
%% with the engine's former own code to 1e-15 at its reference points
%% (docs/requests/PQCF-M1-reference-points.md).
-module(swarm_orbit).

-export([mu/0, earth_radius/0, frame/0,
         propagate/3, circular/4, period/1, energy/2, elements/2]).
-export([add/2, sub/2, scale/2, dot/2, cross/2, norm/1, unit/1]).
-export([keplerian/2]).

-define(MU, 3.986004418e14).
-define(RE, 6378137.0).

mu() -> ?MU.
earth_radius() -> ?RE.
frame() -> <<"ECI-J2000-twobody">>.

%% The state after Dt seconds of two-body motion:
%% {ok, R, V, Iterations} | {error, {no_convergence, Iterations}}.
propagate(R0, V0, Dt) -> pq_kepler:propagate(?MU, R0, V0, Dt).

%% A circular orbit at AltM above the surface, inclination Inc, right ascension
%% of the ascending node Raan and argument of latitude U (radians): {R, V}.
circular(AltM, Inc, Raan, U) -> pq_kepler:circular(?MU, ?RE + AltM, Inc, Raan, U).

%% Classical (osculating) elements of the orbit through {R, V}:
%% {ok, #{a_m, e, i_rad, raan_rad, argp_rad, m_rad}}, angles in [0, 2pi); circular
%% and equatorial orbits: the node from the x axis, the perigee at the node.
%% Bound orbits only ({error, not_bound} otherwise).
keplerian(R, V) -> pq_kepler:keplerian(?MU, R, V).

%% Orbital period (s) of an orbit with semi-major axis A (m).
period(A) when is_float(A), A > 0 -> pq_kepler:period(?MU, A).

%% Specific orbital energy (J/kg).
energy(R, V) -> pq_kepler:energy(?MU, R, V).

%% Classical elements, derived for reporting (§10.3): #{a_m, e, inc_rad} (bound orbits).
elements(R, V) ->
    {ok, #{a_m := A, e := E, i_rad := I}} = keplerian(R, V),
    #{a_m => A, e => E, inc_rad => I}.

%% -- vectors (pq_vec3) -----------------------------------------------------------

add(A, B) -> pq_vec3:add(A, B).
sub(A, B) -> pq_vec3:sub(A, B).
scale(K, A) -> pq_vec3:scale(K, A).
dot(A, B) -> pq_vec3:dot(A, B).
cross(A, B) -> pq_vec3:cross(A, B).
norm(A) -> pq_vec3:norm(A).
unit(A) -> pq_vec3:unit(A).
