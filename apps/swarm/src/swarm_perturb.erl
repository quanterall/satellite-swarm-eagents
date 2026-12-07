%% swarm_perturb.erl
%% Perturbations of the two-body motion, applied to a coasting step (swarm_physics):
%% the Earth's flattening (J2) and atmospheric drag. Pure and deterministic.
%% Switched by the app env swarm perturbations = none (default) | j2 | j2_drag.
%%
%% J2, the full force of the Earth's flattening (not only its secular drift):
%%   a = -mu r / |r|^3 * 3/2 J2 (Re/|r|)^2 * (x (1 - 5 z^2/r^2), y (1 - 5 z^2/r^2), z (3 - 5 z^2/r^2))
%% integrated with the exact two-body motion by splitting (Wisdom-Holman, kick-drift-
%% kick): over each substep of at most ?MAX_STEP_S seconds, half the perturbing
%% forces' change of velocity, the exact Kepler motion, the other half. A first model
%% applied J2's secular rates to the osculating orbit; checked against PQCF's
%% arbitrary-precision integration of the full force (bench/pqcf_reference) it ran 57 km
%% behind along the track after two hours and 820 km after a day (the osculating
%% semi-major axis differs by kilometres from the mean one that sets the motion).
%%
%% Drag: an exponential atmosphere by altitude (the bands of Vallado's table,
%% "Fundamentals of Astrodynamics and Applications", 4th ed., table 8-4), the
%% deceleration 1/2 rho v^2 B along -v, B = Cd A / m, the atmosphere's own rotation
%% ignored. Each satellite's B differs by up to +-10% (from its id), so satellites
%% flying together drift apart as real ones do (differential drag).
-module(swarm_perturb).

-export([enabled/0, perturb/5, density/1, ballistic/1, j2/0, u_rate/2]).

-define(J2, 1.08262668e-3).
-define(B0, 2.2 * 4.0 / 800.0).          %% Cd 2.2, 4 m^2, 800 kg
%% 30 s, the satellites' own step: against PQCF (bench/pqcf_reference, PQCF-004) a day in
%% substeps of 60 s ended 94 cm off, of 30 s 5.9 cm, of 10 s 0.7 mm (fourth order)
-define(MAX_STEP_S, 30.0).

j2() -> ?J2.

enabled() -> application:get_env(swarm, perturbations, none).

%% The coasting step's result {R1, V1} (from {R0, V0} over Dt seconds), perturbed.
perturb(none, _, _, R1V1, _) -> R1V1;
perturb(Mode, Id, {R0, V0}, {R1, V1}, Dt) when Mode =:= j2; Mode =:= j2_drag ->
    %% the state given may carry a burn's thrust (a burn step): its difference from plain
    %% coasting is kept and added back. (Drag applied to the velocity at the end only, as
    %% at first, made the result depend on the step's length: a day at 450 km in 30 s or
    %% 300 s steps ended 16 m apart.)
    {ok, Rc, Vc, _} = swarm_orbit:propagate(R0, V0, Dt),
    {Tr, Tv} = {swarm_orbit:sub(R1, Rc), swarm_orbit:sub(V1, Vc)},
    B = ballistic(Id),
    K = max(1, ceil(abs(Dt) / ?MAX_STEP_S)),
    H = Dt / K,
    {R2, V2} = lists:foldl(fun(_, S) -> substep(Mode, S, H, B) end, {R0, V0}, lists:seq(1, K)),
    {swarm_orbit:add(R2, Tr), swarm_orbit:add(V2, Tv)}.

%% a substep of H seconds, fourth order (Yoshida, 1990): three kick-drift-kick steps
%% of H w1, H w0, H w1. (Second order, one kick-drift-kick of up to 60 s, left 268 m a
%% day along the track against PQCF's reference, and a satellite stepping 1 s and one
%% stepping 60 s drifted apart by metres in twenty minutes.)
-define(W1, 1.3512071919596578).                  %% 1 / (2 - 2^(1/3))
-define(W0, -1.7024143839193153).                 %% -2^(1/3) / (2 - 2^(1/3))

substep(Mode, S, H, B) ->
    lists:foldl(fun(W, Acc) -> kdk(Mode, Acc, W * H, B) end, S, [?W1, ?W0, ?W1]).

kdk(Mode, {R, V}, H, B) ->
    {ok, Ra, Va, _} = swarm_orbit:propagate(R, kick(Mode, R, V, H / 2, B), H),
    {Ra, kick(Mode, Ra, Va, H / 2, B)}.

%% the perturbing forces' change of velocity over H seconds at R
kick(Mode, R, V, H, B) ->
    V1 = swarm_orbit:add(V, swarm_orbit:scale(H, j2_accel(R))),
    case Mode of
        j2_drag -> drag(R, V1, H, B);
        j2 -> V1
    end.

%% the acceleration of the Earth's flattening beyond the point mass
j2_accel({X, Y, Z} = R) ->
    R2 = swarm_orbit:dot(R, R), Rn = math:sqrt(R2), Re = swarm_orbit:earth_radius(),
    K = -swarm_orbit:mu() / (R2 * Rn) * 1.5 * ?J2 * Re * Re / R2,
    Z2 = Z * Z / R2,
    {K * X * (1 - 5 * Z2), K * Y * (1 - 5 * Z2), K * Z * (3 - 5 * Z2)}.

%% The rate at which a satellite advances along its orbit (its argument of
%% latitude), rad/s: the mean motion, and with J2 its secular correction. A
%% formation's targets move at this rate: at the two-body mean motion they would
%% lag the satellites' natural motion by ~0.07% (about a metre an orbit at 200 m).
u_rate(none, {R, V}) -> n_of(R, V);
u_rate(_, {R, V}) ->
    {N, K, CosI, Ecc2} = j2_terms(R, V),
    N + 0.75 * K * ((5 * CosI * CosI - 1) + math:sqrt(1 - Ecc2) * (3 * CosI * CosI - 1)).

n_of(R, V) ->
    Mu = swarm_orbit:mu(),
    A = -Mu / (2 * swarm_orbit:energy(R, V)),
    math:sqrt(Mu / (A * A * A)).

j2_terms(R0, V0) ->
    Mu = swarm_orbit:mu(), Re = swarm_orbit:earth_radius(),
    H = swarm_orbit:cross(R0, V0),
    A = -Mu / (2 * swarm_orbit:energy(R0, V0)),
    N = math:sqrt(Mu / (A * A * A)),
    Hn = swarm_orbit:norm(H),
    P = Hn * Hn / Mu,
    {N, N * ?J2 * (Re / P) * (Re / P), element(3, H) / Hn, max(0.0, 1 - P / A)}.

drag(R, V, Dt, B) ->
    H = (swarm_orbit:norm(R) - swarm_orbit:earth_radius()) / 1000,
    Rho = density(H),
    Vn = swarm_orbit:norm(V),
    Dv = 0.5 * Rho * Vn * Vn * B * Dt,
    swarm_orbit:sub(V, swarm_orbit:scale(Dv / Vn, V)).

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

%% a satellite's B = Cd A / m: the base within +-10%, fixed by its id
ballistic(Id) when is_binary(Id) -> ?B0 * (1 + 0.1 * (erlang:phash2(Id, 2001) - 1000) / 1000);
ballistic(_) -> ?B0.
