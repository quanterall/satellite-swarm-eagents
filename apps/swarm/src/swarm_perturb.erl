%% swarm_perturb.erl
%% Perturbations of the two-body motion, applied to a coasting step (swarm_physics):
%% the Earth's flattening (J2) and atmospheric drag. Pure and deterministic.
%% Switched by the app env swarm perturbations = none (default) | j2 | j2_drag.
%%
%% J2, secular, first order: over a step Dt the orbit plane turns about the Earth's
%% axis at the nodal regression rate, and the satellite advances along its orbit at
%% the J2-corrected rate (the sum of the apsidal and mean-anomaly rates beyond n),
%% both as rotations of the two-body result. Short-period terms are left out:
%%   dOmega/dt = -3/2 n J2 (Re/p)^2 cos i
%%   du/dt - n = 3/4 n J2 (Re/p)^2 [(5 cos^2 i - 1) + sqrt(1 - e^2) (3 cos^2 i - 1)]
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

j2() -> ?J2.

enabled() -> application:get_env(swarm, perturbations, none).

%% The coasting step's result {R1, V1} (from {R0, V0} over Dt seconds), perturbed.
perturb(none, _, _, R1V1, _) -> R1V1;
perturb(j2_drag, Id, {R0, V0}, {R1, V1}, Dt) ->
    %% drag kick-drift-kick: half its change of velocity before the step's motion, half
    %% after. Applied to the velocity at the end only (as at first), the position did not
    %% feel it during the step and the result depended on the step's length (a day at
    %% 450 km in 30 s or 300 s steps: 16 m apart). The state given may carry a burn's
    %% thrust (a burn step): its difference from plain coasting is kept and added back.
    B = ballistic(Id),
    {ok, Rc, Vc, _} = swarm_orbit:propagate(R0, V0, Dt),
    {Tr, Tv} = {swarm_orbit:sub(R1, Rc), swarm_orbit:sub(V1, Vc)},
    {ok, Ra, Va, _} = swarm_orbit:propagate(R0, drag(R0, V0, Dt / 2, B), Dt),
    {R2, V2} = j2_step({R0, V0}, {swarm_orbit:add(Ra, Tr), swarm_orbit:add(Va, Tv)}, Dt),
    {R2, drag(R2, V2, Dt / 2, B)};
perturb(Mode, _Id, {R0, V0}, {R1, V1}, Dt) when Mode =:= j2 ->
    j2_step({R0, V0}, {R1, V1}, Dt).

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

j2_step({R0, V0}, {R1, V1}, Dt) ->
    Mu = swarm_orbit:mu(), Re = swarm_orbit:earth_radius(),
    H = swarm_orbit:cross(R0, V0),
    E = swarm_orbit:energy(R0, V0),
    A = -Mu / (2 * E),
    N = math:sqrt(Mu / (A * A * A)),
    Hn = swarm_orbit:norm(H),
    P = Hn * Hn / Mu,
    Ecc2 = max(0.0, 1 - P / A),
    CosI = element(3, H) / Hn,
    K = N * ?J2 * (Re / P) * (Re / P),
    DOmega = -1.5 * K * CosI * Dt,
    DU = 0.75 * K * ((5 * CosI * CosI - 1) + math:sqrt(1 - Ecc2) * (3 * CosI * CosI - 1)) * Dt,
    %% along the orbit (about its normal), then the plane about the Earth's axis
    Nrm = swarm_orbit:unit(swarm_orbit:cross(R1, V1)),
    {Ra, Va} = {rotate(R1, Nrm, DU), rotate(V1, Nrm, DU)},
    Z = {0.0, 0.0, 1.0},
    {rotate(Ra, Z, DOmega), rotate(Va, Z, DOmega)}.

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

%% Rodrigues: V turned by Angle about the unit axis K
rotate(V, K, Angle) ->
    C = math:cos(Angle), S = math:sin(Angle),
    swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(C, V), swarm_orbit:scale(S, swarm_orbit:cross(K, V))),
                    swarm_orbit:scale(swarm_orbit:dot(K, V) * (1 - C), K)).
