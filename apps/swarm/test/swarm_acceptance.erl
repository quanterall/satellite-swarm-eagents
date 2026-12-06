%% swarm_acceptance.erl
%% The Phase 0 acceptance tests (specification §20.2) as one scenario, run at
%% a given population (1,000 for Phase 0). run/1 returns, for each test, pass or
%% fail with its evidence; run it from swarm_acceptance_test (eunit) or
%% bench/acceptance (a report).
%%
%%   1 create_and_stop     the population and its managers start, and stopping
%%                         the application leaves none of their processes
%%   2 ids_and_membership  unique ids, a state version each, every satellite a
%%                         child of its existing cluster manager at epoch 1
%%   3 station_keeping     shell S1 brought to 560 km ± 0.5 km by the satellites'
%%     formation           own procedure; shell S2's clusters each brought to one
%%                         altitude band (radial formation) from their managers'
%%                         formation goal
%%   4 propulsion_fault    a thruster fails: an alert, the cluster manager's
%%                         incident with an analysis, no burn approved afterwards
%%   5 commands            stale, expired and duplicate commands: refused, or
%%                         answered without a second effect
%%   6 recovery            an owner killed mid-run is back, caught up with the
%%                         clock, and no other owner was touched
%%   7 metrics             a snapshot with every process class; memory per
%%                         satellite and command latency recorded
%%   8 replay              the whole scenario run again from scratch ends in the
%%                         same states (DET-001, within §23.2's tolerances)
-module(swarm_acceptance).
-export([run/1]).

-define(S, 1_000_000_000).

run(Opts) ->
    N = maps:get(n, Opts, 1000),
    Hours = maps:get(hours, Opts, 24),
    T0 = erlang:monotonic_time(millisecond),
    {First, Evidence} = scenario(N, Hours),
    {Second, _} = scenario(N, Hours),
    Replay = compare(First, Second),
    Tests = Evidence ++ [{replay, Replay}],
    #{population => N, simulated_hours => Hours, wall_s => (erlang:monotonic_time(millisecond) - T0) / 1000,
      passed => length([x || {_, #{pass := true}} <- Tests]), total => length(Tests),
      tests => maps:from_list(Tests)}.

%% -- the scenario -------------------------------------------------------------------

scenario(N, Hours) ->
    application:load(swarm),
    application:set_env(swarm, model_backend, {fake, 5}),
    {ok, _} = application:ensure_all_started(swarm),
    P0 = erlang:system_info(process_count),
    {ok, Prov} = swarm_provision:run(#{target => N, planes_per_shell => 12, alt_jitter_km => 1.5,
                                       sat => #{mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0,
                                                temp_k => 290.0, thrust_n => 0.1, isp_s => 1500.0}}),
    Ids = lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)]),
    Membership = membership(Ids),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"acceptance">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),                                   %% every cluster has an aggregate
    %% a goal's deadline is when it must be delivered (within the command horizon,
    %% 1 h), not how long the objective lasts
    Deadline = 3600 * ?S,
    {ok, SK} = swarm_mgr:run_goal(<<"s-S1">>, #{goal_id => <<"sk-560">>, deadline_sim_ns => Deadline,
                                                payload => #{goal_type => station_keeping, target_alt_km => 560.0,
                                                             tolerance_km => 0.5}}, 30_000),
    {ok, FM} = swarm_mgr:run_goal(<<"s-S2">>, #{goal_id => <<"formation">>, deadline_sim_ns => Deadline,
                                                payload => #{goal_type => formation, tolerance_km => 0.3}}, 30_000),
    %% a satellite of shell S3: its thruster fails at 1 h
    Faulty = hd([Id || Id <- Ids, binary:match(Id, <<"sat-S3-">>) =/= nomatch]),
    Victim = hd([Id || Id <- Ids, binary:match(Id, <<"sat-S4-">>) =/= nomatch]),
    Steps = Hours * 120,
    ok = run_steps(119, fun(_) -> ok end),                            %% to 1 h
    ok = sat_owner:inject_fault(swarm:whereis(Faulty), propulsion),
    FaultEv = fault_evidence(Faulty, 4),
    Cmds = commands(lists:nth(N div 2, Ids)),
    Recov = recovery(Victim, Ids),
    _ = run_steps(Steps - 119 - 4 - 2, fun(_) -> ok end),
    SKEv = station_keeping(SK, Ids),
    FMEv = formation(FM),
    FaultEnd = fault_end(Faulty, FaultEv),
    Metrics = metrics(N),
    Final = lists:sort([{Id, sat_owner:physics_state(swarm:whereis(Id))} || Id <- Ids]),
    Quarantined = swarm_keeper:quarantined(),
    swarm_clock:stop(),
    application:stop(swarm),
    P1 = erlang:system_info(process_count),
    Create = #{pass => maps:get(satellites, Prov) =:= N andalso P1 =< P0,
               satellites => maps:get(satellites, Prov), managers => maps:get(clusters, Prov) + maps:get(planes, Prov)
                                                                        + maps:get(shells, Prov) + 1,
               provision_ms => maps:get(ms, Prov), processes_before => P0, processes_after_stop => P1,
               quarantined_during_run => length(Quarantined)},
    {Final, [{create_and_stop, Create}, {ids_and_membership, Membership}, {station_keeping, SKEv},
             {formation, FMEv}, {propulsion_fault, FaultEnd}, {commands, Cmds}, {recovery, Recov},
             {metrics, Metrics}]}.

run_steps(0, _) -> ok;
run_steps(K, F) -> {ok, T} = swarm_clock:step(1), F(T), run_steps(K - 1, F).

%% -- 2 ------------------------------------------------------------------------------

membership(Ids) ->
    Bad = [Id || Id <- Ids,
                 #{cluster_mgr := M, manager_epoch := E, state_version := V} <- [sat_owner:status(swarm:whereis(Id))],
                 not (is_integer(V) andalso E =:= 1 andalso is_pid(swarm_mgr:whereis(M)))],
    #{pass => length(lists:usort(Ids)) =:= length(Ids) andalso Bad =:= [], satellites => length(Ids),
      unique_ids => length(lists:usort(Ids)), without_valid_membership => length(Bad)}.

%% -- 3 ------------------------------------------------------------------------------

station_keeping(GoalCounts, Ids) ->
    S1 = [Id || Id <- Ids, binary:match(Id, <<"sat-S1-">>) =/= nomatch],
    Alts = [alt(Id) || Id <- S1],
    Off = [A || A <- Alts, abs(A - 560.0) > 0.5 + 0.05],
    Ecc = lists:max([ecc(Id) || Id <- S1]),
    #{pass => maps:get(accepted, GoalCounts) =:= length(S1) andalso Off =:= [],
      satellites => length(S1), goal => GoalCounts, target_km => 560.0, tolerance_km => 0.5,
      altitude_min_km => lists:min(Alts), altitude_max_km => lists:max(Alts),
      outside_tolerance => length(Off), eccentricity_max => Ecc,
      note => <<"mean altitude: semi-major axis minus the Earth's radius; checked within the tolerance plus 50 m">>}.

formation(GoalCounts) ->
    Clusters = [Id || {Id, _} <- ets:tab2list(swarm_managers), binary:match(Id, <<"c-S2-">>) =/= nomatch],
    Spreads = [Max - Min || Cl <- Clusters,
                            #{latest := {_, #{alt_min_km := Min, alt_max_km := Max}, _}} <- [swarm_mgr:info(Cl)]],
    #{pass => maps:get(accepted, GoalCounts) > 0 andalso Spreads =/= [] andalso lists:max(Spreads) =< 2 * 0.3 + 0.1,
      goal => GoalCounts, clusters => length(Clusters), spread_max_km => lists:max(Spreads),
      spread_mean_km => lists:sum(Spreads) / length(Spreads),
      note => <<"radial formation: each cluster's mean altitudes within 0.3 km of the cluster's mean, so a spread of at most 0.6 km (checked with 0.1 km margin)">>}.

%% mean altitude: semi-major axis minus the Earth's radius, as the procedure uses
alt(Id) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(Id)),
    (-swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)) - swarm_orbit:earth_radius()) / 1000.0.

ecc(Id) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(Id)),
    maps:get(e, swarm_orbit:elements(R, V)).

%% -- 4 ------------------------------------------------------------------------------

fault_evidence(Id, K) ->
    _ = run_steps(K, fun(_) -> ok end),
    #{alerts := Alerts, lifecycle := L, cluster_mgr := M} = sat_owner:status(swarm:whereis(Id)),
    #{alerts => Alerts, lifecycle => L, cluster => M}.

fault_end(Id, #{alerts := Alerts, lifecycle := L, cluster := M}) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = sat_owner:command(Pid, #{command_id => <<"after-fault">>, idempotency_key => <<"after-fault">>,
                                   type => burn, expected_state_version => V, source_epoch => 1,
                                   deadline_sim_ns => Now + 60 * ?S, payload => #{direction => prograde, duration_s => 60}}),
    Incident = case swarm_mgr:info(M) of
        #{incident := I} when is_map(I) -> I;
        #{last_incident := I} when is_map(I) -> I;
        _ -> undefined
    end,
    #{active_burn := Burn} = sat_owner:physics_state(Pid),
    Analysed = is_map(Incident) andalso maps:get(analysis, Incident, pending) =/= pending,
    #{pass => lists:member(propulsion_fault, Alerts) andalso L =:= degraded andalso Analysed
              andalso element(1, Cmd) =:= rejected andalso Burn =:= undefined,
      satellite => Id, alerts => Alerts, lifecycle => L, cluster_incident => Incident =/= undefined,
      analysis_path => case Incident of #{path := P} -> P; _ -> null end,
      burn_after_fault => element(1, Cmd), reasons => maps:get(reason_codes, element(2, Cmd), []),
      burning_at_end => Burn =/= undefined}.

%% -- 5 ------------------------------------------------------------------------------

commands(Id) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, sim_ns := Now} = sat_owner:status(Pid),
    Env = fun(Key, Ver, Dl) -> #{command_id => Key, idempotency_key => Key, type => burn, expected_state_version => Ver,
                                 source_epoch => 1, deadline_sim_ns => Dl,
                                 payload => #{direction => normal, duration_s => 30}} end,
    {rejected, #{reason_codes := Stale}} = sat_owner:command(Pid, Env(<<"stale">>, V - 1, Now + 60 * ?S)),
    {rejected, #{reason_codes := Expired}} = sat_owner:command(Pid, Env(<<"expired">>, V, Now - 1)),
    First = sat_owner:command(Pid, Env(<<"once">>, V, Now + 600 * ?S)),
    Again = sat_owner:command(Pid, Env(<<"once">>, V, Now + 600 * ?S)),
    {ok, _} = swarm_clock:step(2),
    #{propellant_kg := P1} = sat_owner:physics_state(Pid),
    Third = sat_owner:command(Pid, Env(<<"once">>, V, Now + 600 * ?S)),
    #{propellant_kg := P2} = sat_owner:physics_state(Pid),
    #{pass => lists:member(stale_state_version, Stale) andalso lists:member(command_expired, Expired)
              andalso element(1, First) =:= accepted andalso element(1, Again) =:= duplicate
              andalso element(1, Third) =:= duplicate andalso P1 == P2,
      stale => Stale, expired => Expired, first => element(1, First), repeated => element(1, Again),
      repeated_after_steps => element(1, Third), propellant_unchanged_by_repeat => P1 == P2}.

%% -- 6 ------------------------------------------------------------------------------

recovery(Id, Ids) ->
    Others = [{O, swarm:whereis(O)} || O <- lists:sublist(Ids, 200), O =/= Id],
    Old = swarm:whereis(Id),
    exit(Old, kill),
    wait(fun() -> case swarm:whereis(Id) of P when is_pid(P) -> P =/= Old andalso is_process_alive(P); _ -> false end end),
    {ok, _} = swarm_clock:step(1),
    #{sim_ns := T} = swarm_clock:now(),
    #{sim_ns := Ts} = sat_owner:physics_state(swarm:whereis(Id)),
    Changed = [O || {O, P} <- Others, swarm:whereis(O) =/= P],
    #{pass => Ts =:= T andalso Changed =:= [] andalso not lists:keymember(Id, 1, swarm_keeper:quarantined()),
      satellite => Id, caught_up_with_clock => Ts =:= T, unrelated_owners_changed => length(Changed)}.

%% -- 7 ------------------------------------------------------------------------------

metrics(N) ->
    #{classes := C, node := Node, latency_us := L} = swarm_metrics:snapshot(),
    Classes = [owners, cluster_managers, plane_managers, shell_managers, orchestrator, steppers, safety_shards,
               model_gate, clock],
    Missing = [K || K <- Classes, maps:get(count, maps:get(K, C, #{}), 0) =:= 0],
    #{pass => Missing =:= [],
      memory_total_bytes => maps:get(memory_total, Node), memory_per_satellite_bytes => maps:get(memory_total, Node) / N,
      owner_memory_bytes => maps:get(memory_bytes, maps:get(owners, C)),
      command_latency_us => maps:get(command_us, L), advance_latency_us => maps:get(advance_us, L),
      classes_without_samples => Missing}.

%% -- 8 ------------------------------------------------------------------------------

compare(A, B) ->
    Same = length([x || {X, Y} <- lists:zip(A, B), X =:= Y]),
    Dist = [swarm_orbit:norm(swarm_orbit:sub(maps:get(pos_m, Sa), maps:get(pos_m, Sb))) || {{_, Sa}, {_, Sb}} <- lists:zip(A, B)],
    Prop = [abs(maps:get(propellant_kg, Sa) - maps:get(propellant_kg, Sb)) || {{_, Sa}, {_, Sb}} <- lists:zip(A, B)],
    MaxD = lists:max([0.0 | Dist]), MaxP = lists:max([0.0 | Prop]),
    #{pass => length(A) =:= length(B) andalso MaxD =< 1.0 andalso MaxP =< 1.0e-6,
      satellites => length(A), bit_identical => Same, position_diff_max_m => MaxD, propellant_diff_max_kg => MaxP,
      tolerance => #{position_m => 1.0, propellant_kg => 1.0e-6}}.

wait(F) -> wait(F, 200).
wait(_, 0) -> error(timeout);
wait(F, K) -> case F() of true -> ok; false -> receive after 20 -> wait(F, K - 1) end end.
