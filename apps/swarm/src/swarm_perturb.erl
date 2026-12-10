%% swarm_perturb.erl
%% Perturbations of the two-body motion, applied to a coasting step (swarm_physics):
%% the Earth's flattening (J2) and atmospheric drag. Pure and deterministic.
%% Switched by the app env swarm perturbations = none (default) | j2 | j2_drag | zonal | zonal_drag
%% | geopotential | geopotential_drag.
%%
%% geopotential: the Earth's field to degree and order 8 (EIGEN-6S) in the Earth-fixed
%% frame, the Earth turning under the orbit (swarm_geopotential). Its force depends on
%% the time, so a step needs its start: perturb/6, with the simulation time of the step's
%% start (seconds since the run's start; the run's epoch is set_epoch/1). perturb/5
%% refuses these modes: a prediction made without the time would face the wrong
%% longitudes.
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

-export([enabled/0, perturb/5, perturb/6, timed/1, density/1, ballistic/1, j2/0, u_rate/2, set_epoch/1, pole/0, pole_of/1,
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

%% does the mode's force depend on the time (the Earth's rotation)?
timed(Mode) -> Mode =:= geopotential orelse Mode =:= geopotential_drag.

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
    %% each substep PQCF's Yoshida composition of kick-drift-kick (pq_integrators): the drift
    %% the exact Kepler motion, the kick the mode's forces at the kick's own time
    Drift = fun({R, V}, Hd, _) -> {ok, Rd, Vd, _} = swarm_orbit:propagate(R, V, Hd), {Rd, Vd} end,
    Kick = fun({R, V}, Hk, T) -> {R, kick(Mode, R, V, Hk, B, T)} end,
    {R2, V2} = lists:foldl(fun(I, S) -> pq_integrators:yoshida4(Drift, Kick, S, H, Abs + (I - 1) * H) end,
                           {R0, V0}, lists:seq(1, K)),
    {swarm_orbit:add(R2, Tr), swarm_orbit:add(V2, Tv)}.

%% A substep of H seconds is fourth order (Yoshida, 1990; pq_integrators:yoshida4): three
%% kick-drift-kick steps of H w1, H w0, H w1. (Second order, one kick-drift-kick of up to
%% 60 s, left 268 m a day along the track against PQCF's reference, and a satellite
%% stepping 1 s and one stepping 60 s drifted apart by metres in twenty minutes.)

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

%% The zonal terms J2-J4 about the unit axis K (PQCF's pq_zonal, certified for every
%% degree and any axis there): the acceleration beyond the point mass, and the potential
%% (a = grad U; the energy is v^2/2 - mu/r - U). The engine's constants: its mu and radius,
%% J2-J4 of EGM96 (unnormalised).
zonal_accel(R, K) -> zonal_accel(R, K, [2, 3, 4]).

zonal_accel(R, K, Degrees) ->
    pq_zonal:accel(swarm_orbit:mu(), swarm_orbit:earth_radius(), maps:with(Degrees, js()), K, R).

zonal_potential(R, K) ->
    pq_zonal:potential(swarm_orbit:mu(), swarm_orbit:earth_radius(), js(), K, R).

js() -> #{2 => ?J2, 3 => ?J3, 4 => ?J4}.

%% The Earth's pole (the mean pole of date, IAU 1976 precession) in the J2000 frame at an
%% epoch, seconds after J2000: the third row of PQCF's precession matrix (pq_frames:prec76,
%% certified there). Nutation (up to 9") and polar motion (under 1") are left out here.
pole_of(SecondsAfterJ2000) ->
    {_, _, Row3} = pq_frames:prec76(SecondsAfterJ2000 / (36525 * 86400)),
    Row3.

%% the run's epoch (seconds after J2000) fixes the pole for the run (it moves 50" a year:
%% over a run of days, nothing)
set_epoch(SecondsAfterJ2000) ->
    persistent_term:put({?MODULE, pole}, pole_of(SecondsAfterJ2000)),
    swarm_geopotential:set_epoch(SecondsAfterJ2000).

pole() -> persistent_term:get({?MODULE, pole}, {0.0, 0.0, 1.0}).

%% the acceleration of the Earth's flattening beyond the point mass (J2 about Z)
j2_accel(R) ->
    pq_zonal:accel(swarm_orbit:mu(), swarm_orbit:earth_radius(), #{2 => ?J2}, {0.0, 0.0, 1.0}, R).

%% The rate at which a satellite advances along its orbit (its argument of
%% latitude), rad/s: the mean motion, and with J2 its secular correction. A
%% formation's targets move at this rate: at the two-body mean motion they would
%% lag the satellites' natural motion by ~0.07% (about a metre an orbit at 200 m).
u_rate(none, {R, V}) -> pq_zonal:u_rate(swarm_orbit:mu(), swarm_orbit:earth_radius(), 0.0, R, V);
u_rate(_, {R, V}) -> pq_zonal:u_rate(swarm_orbit:mu(), swarm_orbit:earth_radius(), ?J2, R, V).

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
