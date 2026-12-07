%% pr_check.erl: the engine's orbital physics against an independent reference, PQCF's
%% Taylor-series integrator in arbitrary precision (pq_jet, github.com/quanterall/pqcf;
%% pure Erlang, used here from a PQCF checkout, not a dependency of the engine).
%%
%% Over one simulated day at 600 km (inclination 0.9 rad), positions compared:
%%   A  two-body: the engine's Kepler propagation (swarm_orbit:propagate/3), in one step
%%      and in 30 s steps as the satellites take them, against the reference
%%   B  J2: the engine's model (two-body plus J2's secular drift, swarm_perturb, 30 s
%%      steps) against the full J2 force integrated by the reference: what the model
%%      leaves out (J2's short-period oscillations), for one satellite
%%   C  the same for a formation: a member on a helix 1 km from the reference, its
%%      position relative to the reference (what the formation's manager controls)
%% Writes a JSON report.
-module(pr_check).
-export([main/1]).

-define(MU, 3.986004418e14).
-define(RE, 6378137.0).
-define(J2, 1.08262668e-3).
-define(DAY, 86400.0).

main([Out]) ->
    {Rc, Vc} = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    %% an elliptical orbit too (e ~ 0.01)
    Ve = swarm_orbit:scale(1.005, Vc),
    A = [two_body(Name, S) || {Name, S} <- [{circular, {Rc, Vc}}, {elliptical, {Rc, Ve}}]],
    B = j2_single({Rc, Vc}),
    C = j2_formation({Rc, Vc}),
    Report = #{digits => 20, day_s => ?DAY, two_body => A, j2_one_satellite => B, j2_formation => C},
    ok = file:write_file(Out, json:encode(Report)),
    io:format("~s~n", [json:format(Report)]).

%% -- the reference ---------------------------------------------------------------------

r2() -> {add, [{mul, [{sym, x}, {sym, x}]}, {mul, [{sym, y}, {sym, y}]}, {mul, [{sym, z}, {sym, z}]}]}.

%% two-body, and with J2: a = -mu r / r^3 (1 + 3/2 J2 (Re/r)^2 (1 - 5 z^2/r^2)) for x, y,
%% (3 - 5 z^2/r^2) for z
rhs(J2) ->
    R3 = {pow, r2(), {rat, -3, 2}},
    case J2 of
        false ->
            [{sym, vx}, {sym, vy}, {sym, vz},
             {mul, [-?MU, {sym, x}, R3]}, {mul, [-?MU, {sym, y}, R3]}, {mul, [-?MU, {sym, z}, R3]}];
        true ->
            K = 1.5 * ?J2 * ?RE * ?RE,
            Inv2 = {pow, r2(), -1},
            Z2r2 = {mul, [{sym, z}, {sym, z}, Inv2]},
            Fxy = {add, [1, {mul, [K, Inv2, {add, [1, {mul, [-5, Z2r2]}]}]}]},
            Fz = {add, [1, {mul, [K, Inv2, {add, [3, {mul, [-5, Z2r2]}]}]}]},
            [{sym, vx}, {sym, vy}, {sym, vz},
             {mul, [-?MU, {sym, x}, R3, Fxy]}, {mul, [-?MU, {sym, y}, R3, Fxy]}, {mul, [-?MU, {sym, z}, R3, Fz]}]
    end.

%% the state after T seconds by the reference, as floats
reference(J2, {{X, Y, Z}, {U, V, W}}, T) ->
    {ok, Ys} = pq_jet:integrate(rhs(J2), t, [x, y, z, vx, vy, vz], 0, [X, Y, Z, U, V, W], T, #{digits => 20}),
    [A, B, C, D, E, F] = [pq_mp:to_float(Q) || Q <- Ys],
    {{A, B, C}, {D, E, F}}.

%% -- the engine's ----------------------------------------------------------------------

engine(Mode, {R, V}, T, Step) ->
    lists:foldl(fun(_, {R0, V0}) ->
                    {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, Step),
                    swarm_perturb:perturb(Mode, null, {R0, V0}, {R1, V1}, Step)
                end, {R, V}, lists:seq(1, round(T / Step))).

dist({A, _}, {B, _}) -> swarm_orbit:norm(swarm_orbit:sub(A, B)).

%% -- the checks --------------------------------------------------------------------------

two_body(Name, S) ->
    Ref = reference(false, S, ?DAY),
    {ok, R1, V1, _} = swarm_orbit:propagate(element(1, S), element(2, S), ?DAY),
    Steps = engine(none, S, ?DAY, 30.0),
    #{orbit => Name, one_step_m => dist({R1, V1}, Ref), steps_30s_m => dist(Steps, Ref)}.

%% the error over the day, every 2 h: J2's short-period terms, and how a model of the secular
%% drift from the osculating state drifts along the track
j2_single(S) ->
    Ts = [7200.0 * K || K <- lists:seq(1, 12)],
    Rows = [begin
                Ref = reference(true, S, T),
                Eng = engine(j2, S, T, 30.0),
                {Rr, Rt, Rn} = rtn(Ref, element(1, Eng)),
                #{t_h => T / 3600, total_m => dist(Eng, Ref), radial_m => Rr, along_m => Rt, normal_m => Rn}
            end || T <- Ts],
    #{every_2h => Rows, two_body_alone_after_a_day_m => dist(engine(none, S, ?DAY, 30.0), reference(true, S, ?DAY))}.

j2_formation({Rc, Vc} = Chief) ->
    N = swarm_perturb:u_rate(j2, Chief),
    M = #{yc => -1000.0, rho => 200.0, alpha => 0.7, beta => 0.7 + math:pi() / 2},
    {Rho, RhoD} = swarm_formation:target(N, M, 0.0),
    Dep = swarm_relative:from_curv({Rc, Vc}, Rho, RhoD),
    Ts = [7200.0 * K || K <- lists:seq(1, 12)],
    Rows = [begin
                Pr = swarm_relative:curv_position(reference(true, Chief, T), reference(true, Dep, T)),
                Pe = swarm_relative:curv_position(engine(j2, Chief, T, 30.0), engine(j2, Dep, T, 30.0)),
                {Dx, Dy, Dz} = swarm_orbit:sub(Pe, Pr),
                #{t_h => T / 3600, relative_m => swarm_orbit:norm({Dx, Dy, Dz}), radial_m => Dx, along_m => Dy, normal_m => Dz}
            end || T <- Ts],
    #{member => M, every_2h => Rows}.

%% B's position in A's radial / along-track / normal frame, relative to A
rtn({Ra, Va}, Rb) ->
    {Ur, Ut, Un} = swarm_relative:frame(Ra, Va),
    D = swarm_orbit:sub(Rb, Ra),
    {swarm_orbit:dot(D, Ur), swarm_orbit:dot(D, Ut), swarm_orbit:dot(D, Un)}.
