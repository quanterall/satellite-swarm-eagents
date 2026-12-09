%% swarm_perturb.erl
%% Perturbations of the two-body motion, applied to a coasting step (swarm_physics):
%% the Earth's flattening (J2) and atmospheric drag. Pure and deterministic.
%% Switched by the app env swarm perturbations = none (default) | j2 | j2_drag | zonal | zonal_drag.
%%
%% zonal: J2, J3 and J4 about the Earth's pole of the run's epoch (set_epoch/1; IAU 1976
%% precession: the pole has moved about 0.14 degrees from the J2000 axis since 2000). Against Orekit's full force model, leaving out J3-J4 cost about 10 km a day in
%% low orbit and taking J2 about the J2000 axis about 1 km (fidelity-orekit.md). j2 and
%% j2_drag stay as they were: J2 about the J2000 Z axis.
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

-export([enabled/0, perturb/5, density/1, ballistic/1, j2/0, u_rate/2, set_epoch/1, pole/0, pole_of/1,
         zonal_accel/2, zonal_accel/3, zonal_potential/2]).

-define(J2, 1.08262668e-3).
%% J3, J4 (EGM96, unnormalised; J_n = -C_n0)
-define(J3, -2.53265649e-6).
-define(J4, -1.61962159e-6).
-define(B0, 2.2 * 4.0 / 800.0).          %% Cd 2.2, 4 m^2, 800 kg
%% 30 s, the satellites' own step: against PQCF (bench/pqcf_reference, PQCF-004) a day in
%% substeps of 60 s ended 94 cm off, of 30 s 5.9 cm, of 10 s 0.7 mm (fourth order)
-define(MAX_STEP_S, 30.0).

j2() -> ?J2.

enabled() -> application:get_env(swarm, perturbations, none).

%% The coasting step's result {R1, V1} (from {R0, V0} over Dt seconds), perturbed.
perturb(none, _, _, R1V1, _) -> R1V1;
perturb(Mode, Id, {R0, V0}, {R1, V1}, Dt) when Mode =:= j2; Mode =:= j2_drag; Mode =:= zonal; Mode =:= zonal_drag ->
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
    A = case Mode of
            _ when Mode =:= zonal; Mode =:= zonal_drag -> zonal_accel(R, pole());
            _ -> j2_accel(R)
        end,
    V1 = swarm_orbit:add(V, swarm_orbit:scale(H, A)),
    case Mode of
        _ when Mode =:= j2_drag; Mode =:= zonal_drag -> drag(R, V1, H, B);
        _ -> V1
    end.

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

%% the zonal part of the force potential U at R (a = grad U; the energy is v^2/2 - mu/r - U)
zonal_potential(R, K) ->
    Rn = swarm_orbit:norm(R), Re = swarm_orbit:earth_radius(), Mu = swarm_orbit:mu(),
    U = swarm_orbit:dot(R, K) / Rn,
    -Mu / Rn * lists:sum([Jn * math:pow(Re / Rn, N) * P
                          || {N, Jn, P} <- [{2, ?J2, (3 * U * U - 1) / 2}, {3, ?J3, (5 * U * U * U - 3 * U) / 2},
                                            {4, ?J4, (35 * U * U * U * U - 30 * U * U + 3) / 8}]]).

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

%% the run's epoch (seconds after J2000) fixes the pole for the run (it moves 50" a year:
%% over a run of days, nothing)
set_epoch(SecondsAfterJ2000) -> persistent_term:put({?MODULE, pole}, pole_of(SecondsAfterJ2000)).

pole() -> persistent_term:get({?MODULE, pole}, {0.0, 0.0, 1.0}).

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
