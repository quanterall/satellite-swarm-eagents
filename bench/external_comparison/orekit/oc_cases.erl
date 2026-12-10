%% oc_cases.erl: the cases of the Orekit comparison, and the engine's answer to each.
%% The engine steps 30 s, as the satellites do; one simulated day. The orbits are the PQCF
%% gate's (bench/pqcf_reference/pr_check.erl): 400, 600 and 1,200 km; equatorial, 0.9 rad,
%% polar, retrograde 2.6 rad; drag at 470 km, within one band of the density table (the
%% band from 450 km: Orekit's exponential atmosphere has one band, as PQCF-007 does).
%% Writes Dir/cases.txt (for OrekitPropagate) and Dir/engine.txt (id x y z vx vy vz).
-module(oc_cases).
-export([main/1]).

%% the formation case (as PQCF-003): a member 1 km from its reference on a helix, J2
-define(FORM_M, #{yc => -1000.0, rho => 200.0, alpha => 0.7, beta => 0.7 + math:pi() / 2}).

-define(DAY, 86400.0).

%% after Orekit: the formation member's position relative to its reference, in the
%% curvilinear frame, in each; Dir/formation.txt: id error_m
main(["post", Dir]) -> main(["post", Dir, "orekit.txt"]);
main(["post", Dir, RefFile]) ->
    Read = fun(F) -> {ok, B} = file:read_file(filename:join(Dir, F)),
                     maps:from_list([{hd(W), [binary_to_float(X) || X <- tl(W)]}
                                     || L <- binary:split(B, <<"\n">>, [global]), W <- [binary:split(L, <<" ">>, [global, trim_all])], W =/= []])
           end,
    St = fun(M, K) -> [X, Y, Z, U, V, W] = maps:get(K, M), {{X, Y, Z}, {U, V, W}} end,
    {Eng, Ore} = {Read("engine.txt"), Read(RefFile)},
    Rel = fun(M) -> swarm_relative:curv_position(St(M, <<"form_ref-600-0.90">>), St(M, <<"form_member-600-0.90">>)) end,
    E = swarm_orbit:norm(swarm_orbit:sub(Rel(Eng), Rel(Ore))),
    ok = file:write_file(filename:join(Dir, "formation.txt"), io_lib:format("formation-600-0.90 ~.9e~n", [E]));
%% the fidelity cases (fidelity.sh): 400, 550 and 800 km at 0.9 rad, a day; the engine with
%% J2 and with J2 and drag. Dir/fidelity_cases.txt (id state seconds), Dir/engine_fidelity.txt
%% (id model state)
main(["fidelity", Dir]) ->
    Cases = [{io_lib:format("leo-~p", [A]), swarm_orbit:circular(A * 1000.0, 0.9, 0.3, 0.0)} || A <- [400, 550, 800]],
    ok = file:write_file(filename:join(Dir, "fidelity_cases.txt"),
                         [io_lib:format("~s ~.9f ~.9f ~.9f ~.12f ~.12f ~.12f ~.1f~n", [Id, X, Y, Z, U, V, W, ?DAY])
                          || {Id, {{X, Y, Z}, {U, V, W}}} <- Cases]),
    %% the zonal modes about the pole of the fidelity epoch (2025-06-01), and the geopotential
    %% modes' Earth orientation from it
    swarm_perturb:set_epoch(float(calendar:datetime_to_gregorian_seconds({{2025, 6, 1}, {0, 0, 0}})
                                  - calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}))),
    ok = file:write_file(filename:join(Dir, "engine_fidelity.txt"),
                         [[Id, " ", atom_to_list(M), " ", tl(state_line("", engine(M, S)))]
                          || {Id, S} <- Cases, M <- [j2, j2_drag, zonal, zonal_drag, geopotential, geopotential_drag]]);
main([Dir]) ->
    Orbits = [{Alt, Inc, swarm_orbit:circular(Alt * 1000.0, Inc, 0.3, 0.0)}
              || Alt <- [400, 600, 1200], Inc <- [0.0, 0.9, math:pi() / 2, 2.6]],
    Drag = {450.0e3, 1.585e-12, 60.828e3},
    Chief = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    Cases = [{id(M, A, I), M, S, none} || M <- [two_body, j2], {A, I, S} <- Orbits]
            ++ [{id(j2_drag, 470, 0.9), j2_drag, swarm_orbit:circular(470000.0, 0.9, 0.3, 0.0), Drag}]
            %% a burn under J2 (as PQCF-008): 600 s at 0.05 N, Isp 1,500 s, 800 kg, along the velocity;
            %% compared at the burn's end and after a day
            ++ [{id(j2_burn, 600, 0.9) ++ "-" ++ integer_to_list(round(T)), {j2_burn, T}, swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0), burn}
                || T <- [600.0, ?DAY]]
            %% a formation member and its reference (as PQCF-003), J2
            ++ [{id(form_ref, 600, 0.9), j2, Chief, none}, {id(form_member, 600, 0.9), j2, member(Chief), none}],
    ok = file:write_file(filename:join(Dir, "cases.txt"),
                         [case_line(Id, M, S, Atm) || {Id, M, S, Atm} <- Cases]),
    ok = file:write_file(filename:join(Dir, "engine.txt"),
                         [state_line(Id, engine(M, S)) || {Id, M, S, _} <- Cases]).

id(M, A, I) -> io_lib:format("~s-~p-~.2f", [M, A, float(I)]).

member({Rc, Vc} = Chief) ->
    N = swarm_perturb:u_rate(j2, Chief),
    {Rho, RhoD} = swarm_formation:target(N, ?FORM_M, 0.0),
    swarm_relative:from_curv({Rc, Vc}, Rho, RhoD).

engine({j2_burn, T}, {R, V}) ->
    application:set_env(swarm, perturbations, j2),
    Burn = #{start_ns => 0, end_ns => 600 * 1000000000, thrust_n => 0.05, isp_s => 1500.0, direction => prograde},
    St = lists:foldl(fun(K, St0) ->
                         #{status := ok, state := St1} =
                             swarm_physics:advance(#{sat_id => null, state_version => 1, from_ns => (K - 1) * 30000000000,
                                                     to_ns => K * 30000000000, state => St0, burn => Burn}),
                         maps:merge(St0, St1)
                     end, #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0}, lists:seq(1, round(T / 30))),
    application:unset_env(swarm, perturbations),
    {maps:get(pos_m, St), maps:get(vel_mps, St)};
engine(M, S) ->
    Mode = case M of two_body -> none; Other -> Other end,
    %% each step with its start's time from the epoch (the geopotential modes' Earth turns under it)
    lists:foldl(fun(K, {R0, V0}) ->
                    {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, 30.0),
                    swarm_perturb:perturb(Mode, null, {R0, V0}, {R1, V1}, 30.0, (K - 1) * 30.0)
                end, S, lists:seq(1, round(?DAY / 30))).

case_line(Id, {j2_burn, T}, {{X, Y, Z}, {U, V, W}}, burn) ->
    io_lib:format("~s j2_burn ~.9f ~.9f ~.9f ~.12f ~.12f ~.12f ~.1f 0.05 1500.0 600.0~n", [Id, X, Y, Z, U, V, W, T]);
case_line(Id, M, {{X, Y, Z}, {U, V, W}}, Atm) ->
    Extra = case Atm of none -> ""; {H0, Rho0, Hs} -> io_lib:format(" ~.6e ~.3f ~.3f", [Rho0, H0, Hs]) end,
    io_lib:format("~s ~s ~.9f ~.9f ~.9f ~.12f ~.12f ~.12f ~.1f~s~n", [Id, M, X, Y, Z, U, V, W, ?DAY, Extra]).

state_line(Id, {{X, Y, Z}, {U, V, W}}) ->
    io_lib:format("~s ~.6f ~.6f ~.6f ~.9f ~.9f ~.9f~n", [Id, X, Y, Z, U, V, W]).
