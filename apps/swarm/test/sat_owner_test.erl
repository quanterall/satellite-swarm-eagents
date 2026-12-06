-module(sat_owner_test).
-include_lib("eunit/include/eunit.hrl").

-define(SPEC(Id), #{id => Id, shell => <<"S1">>, plane => 3, cluster => 7, sim_ns => 1000,
                    pos_m => {6928000.0, 0.0, 0.0}, vel_mps => {0.0, 7585.0, 0.0},
                    mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}).

owner_test_() ->
    {setup, fun() -> {ok, Apps} = application:ensure_all_started(swarm), Apps end,
     fun(Apps) -> [application:stop(A) || A <- lists:reverse(Apps)] end,
     [fun starts_active_and_registered/0,
      fun telemetry_raises_and_clears_alerts/0,
      fun commands_need_current_version_and_deadline/0,
      fun duplicate_command_has_no_second_effect/0,
      fun advance_commits_physics/0,
      fun acknowledge_keeps_the_objective/0,
      fun one_owner_per_id/0,
      fun telemetry_is_sensors_and_never_late/0,
      fun propulsion_fault_blocks_burns/0,
      fun repeated_step_is_a_no_op/0,
      fun battery_fault_lasts/0,
      fun safe_hold_sheds_payload/0,
      fun invalid_state_holds_safe/0,
      fun crash_restarts_only_that_owner/0,
      fun hot_state_within_cap/0]}.

start(Id) ->
    {ok, Pid} = swarm:start_sat(?SPEC(Id)),
    Pid.

cmd(Pid, Key, Type, Payload) ->
    #{state_version := V, sim_ns := Now} = sat_owner:status(Pid),
    sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => Type,
                             expected_state_version => V, source_epoch => 0,
                             deadline_sim_ns => Now + 60_000_000_000, payload => Payload}).

starts_active_and_registered() ->
    Pid = start(<<"sat-a">>),
    ?assertEqual(Pid, swarm:whereis(<<"sat-a">>)),
    ?assertMatch(#{lifecycle := active, state_version := 0, alerts := []}, sat_owner:status(Pid)).

telemetry_raises_and_clears_alerts() ->
    Pid = start(<<"sat-b">>),
    ok = sat_owner:telemetry_sync(Pid, #{sim_ns => 2000, battery_wh => 100.0, temp_k => 400.0}),
    ?assertMatch(#{lifecycle := degraded, alerts := [battery_low, temp_high], state_version := 1},
                 sat_owner:status(Pid)),
    ok = sat_owner:telemetry_sync(Pid, #{sim_ns => 3000, battery_wh => 3000.0}),
    ?assertMatch(#{lifecycle := degraded, alerts := [temp_high]}, sat_owner:status(Pid)),
    ok = sat_owner:telemetry_sync(Pid, #{sim_ns => 4000, temp_k => 300.0}),
    ?assertMatch(#{lifecycle := active, alerts := []}, sat_owner:status(Pid)).

commands_need_current_version_and_deadline() ->
    Pid = start(<<"sat-c">>),
    #{state_version := V} = sat_owner:status(Pid),
    Stale = #{command_id => <<"c1">>, idempotency_key => <<"c1">>, type => set_goal,
              expected_state_version => V + 5, source_epoch => 0, deadline_sim_ns => 0, payload => #{}},
    {rejected, #{reason_codes := Rs}} = sat_owner:command(Pid, Stale),
    ?assertEqual([stale_state_version, command_expired], Rs),
    {accepted, #{state_version := V1}} = cmd(Pid, <<"c2">>, set_goal, #{}),
    ?assertEqual(V + 1, V1),
    ?assertMatch(#{last_command := {<<"c2">>, accepted}}, sat_owner:status(Pid)),
    %% an obsolete manager epoch is refused once a newer one was seen
    {accepted, _} = sat_owner:command(Pid, #{command_id => <<"c3">>, idempotency_key => <<"c3">>,
                                             type => set_goal, expected_state_version => V1,
                                             source_epoch => 4, deadline_sim_ns => 10_000_000, payload => #{}}),
    {rejected, #{reason_codes := [obsolete_epoch]}} =
        sat_owner:command(Pid, #{command_id => <<"c4">>, idempotency_key => <<"c4">>, type => set_goal,
                                 expected_state_version => V1 + 1, source_epoch => 3,
                                 deadline_sim_ns => 10_000_000, payload => #{}}).

%% an acknowledge goal is answered and leaves the objective as it is
acknowledge_keeps_the_objective() ->
    Pid = start(<<"sat-ack">>),
    {accepted, _} = cmd(Pid, <<"g1">>, set_goal, #{goal_type => station_keeping, target_alt_km => 560.0}),
    {accepted, _} = cmd(Pid, <<"g2">>, set_goal, #{goal_type => acknowledge}),
    #{objective := #{goal_type := station_keeping}} = sat_owner:status(Pid).

duplicate_command_has_no_second_effect() ->
    Pid = start(<<"sat-d">>),
    Burn = #{direction => prograde, duration_s => 60},
    {accepted, First} = cmd(Pid, <<"burn-1">>, burn, Burn),
    #{active_burn := #{start_ns := 1000, end_ns := End}, state_version := V1} = sat_owner:physics_state(Pid),
    ?assertEqual(1000 + 60_000_000_000, End),
    %% the same key again, even with the new version, returns the first outcome and schedules nothing
    ?assertEqual({duplicate, First}, cmd(Pid, <<"burn-1">>, burn, Burn)),
    ?assertMatch(#{active_burn := #{end_ns := End}, state_version := V1}, sat_owner:physics_state(Pid)).

%% the orbit and propellant change only by a checked physics result
advance_commits_physics() ->
    Pid = start(<<"sat-h">>),
    {accepted, _} = cmd(Pid, <<"b">>, burn, #{direction => prograde, duration_s => 120}),
    #{state_version := V0} = sat_owner:status(Pid),
    gen_server:cast(Pid, {advance, 60_000_000_000, 1, self(), r1}),
    receive {advanced, r1, _, ok} -> ok after 1000 -> error(no_answer) end,
    #{sim_ns := 60_000_000_000, state_version := V1, propellant_kg := P1, active_burn := #{}} =
        sat_owner:physics_state(Pid),
    ?assertEqual(V0 + 1, V1),
    ?assert(P1 < 40.0),
    gen_server:cast(Pid, {advance, 180_000_000_000, 1, self(), r2}),
    receive {advanced, r2, _, ok} -> ok after 1000 -> error(no_answer) end,
    #{propellant_kg := P2, active_burn := undefined} = sat_owner:physics_state(Pid),
    %% 120 s at 0.05 N, Isp 1500 s
    ?assert(abs((40.0 - P2) - 0.05 / (1500 * 9.80665) * 120) < 1.0e-9),
    %% an older clock epoch is refused, a step back in time too
    gen_server:cast(Pid, {advance, 200_000_000_000, 0, self(), r3}),
    receive {advanced, r3, _, stale_clock} -> ok after 1000 -> error(no_answer) end,
    gen_server:cast(Pid, {advance, 100_000_000_000, 1, self(), r4}),
    receive {advanced, r4, _, behind} -> ok after 1000 -> error(no_answer) end.

invalid_state_holds_safe() ->
    Pid = start(<<"sat-e">>),
    ok = sat_owner:inject_fault(Pid, invalid_state),
    ?assertMatch(#{lifecycle := safe_hold}, sat_owner:status(Pid)),
    {rejected, #{reason_codes := [safe_hold]}} = cmd(Pid, <<"b">>, burn, #{direction => prograde, duration_s => 10}),
    %% resume is essential, but has no effect while the state is invalid
    {accepted, _} = cmd(Pid, <<"r1">>, resume, #{}),
    ?assertMatch(#{lifecycle := safe_hold}, sat_owner:status(Pid)),
    ok = sat_owner:inject_fault(Pid, clear),
    ?assertMatch(#{lifecycle := safe_hold}, sat_owner:status(Pid)),     %% stays until resumed
    {accepted, _} = cmd(Pid, <<"r2">>, resume, #{}),
    ?assertMatch(#{lifecycle := active}, sat_owner:status(Pid)).

%% one live owner per satellite id; a dead one is replaced
one_owner_per_id() ->
    Pid = start(<<"sat-u">>),
    ?assertMatch({error, {already_running, _}}, swarm:start_sat(?SPEC(<<"sat-u">>))),
    ?assertEqual(Pid, swarm:whereis(<<"sat-u">>)).

%% telemetry is sensors only, and a late sample never overwrites newer state
telemetry_is_sensors_and_never_late() ->
    Pid = start(<<"sat-t">>),
    #{pos_m := R0, propellant_kg := P0} = sat_owner:physics_state(Pid),
    ok = sat_owner:telemetry_sync(Pid, #{sim_ns => 5000, battery_wh => 2500.0,
                                         pos_m => {1.0, 2.0, 3.0}, propellant_kg => 1.0}),
    #{pos_m := R0, propellant_kg := P0} = sat_owner:physics_state(Pid),
    %% the readings changed; the owner's simulation time did not (only the physics moves it)
    #{battery_wh := 2500.0, sim_ns := 1000} = sat_owner:status(Pid),
    {ignored, stale} = sat_owner:telemetry_sync(Pid, #{sim_ns => 4000, battery_wh => 100.0}),
    #{battery_wh := 2500.0} = sat_owner:status(Pid).

%% a thruster fault: an alert, a degraded satellite, and no burn approved
propulsion_fault_blocks_burns() ->
    Pid = start(<<"sat-p">>),
    ok = sat_owner:inject_fault(Pid, propulsion),
    #{lifecycle := degraded, alerts := [propulsion_fault]} = sat_owner:status(Pid),
    {rejected, #{reason_codes := [propulsion_fault]}} = cmd(Pid, <<"pb">>, burn, #{direction => prograde, duration_s => 10}),
    #{active_burn := undefined} = sat_owner:physics_state(Pid),
    ok = sat_owner:inject_fault(Pid, clear),
    {accepted, _} = cmd(Pid, <<"pb2">>, burn, #{direction => prograde, duration_s => 10}).

%% safe hold turns the payload off: more energy left than the same satellite active
safe_hold_sheds_payload() ->
    A = start(<<"sat-sh-a">>), H = start(<<"sat-sh-h">>),
    #{state_version := V, manager_epoch := E} = sat_owner:status(H),
    {accepted, _} = sat_owner:command(H, #{command_id => <<"c-sh">>, idempotency_key => <<"k-sh">>, type => safe_hold,
                                           expected_state_version => V, source_epoch => E, deadline_sim_ns => 600_000_000_000}),
    [begin [gen_server:cast(P, {advance, K * 30_000_000_000, 1, self(), K}) || P <- [A, H]],
           [receive {advanced, K, _, _} -> ok after 1000 -> error(no_answer) end || _ <- [A, H]] end
     || K <- lists:seq(1, 40)],
    #{battery_wh := BA} = sat_owner:status(A),
    #{battery_wh := BH, lifecycle := safe_hold} = sat_owner:status(H),
    ?assert(BH > BA).

%% failed battery cells: the satellite stays below its battery limit, through the physics
battery_fault_lasts() ->
    Pid = start(<<"sat-bf">>),
    ok = sat_owner:inject_fault(Pid, battery),
    [begin gen_server:cast(Pid, {advance, K * 30_000_000_000, 1, self(), K}),
           receive {advanced, K, _, _} -> ok after 1000 -> error(no_answer) end end || K <- lists:seq(1, 20)],
    #{alerts := Alerts, battery_wh := B} = sat_owner:status(Pid),
    ?assert(lists:member(battery_low, Alerts)),
    ?assert(B =< 200.0).

%% a repeated step to the same time changes nothing
repeated_step_is_a_no_op() ->
    Pid = start(<<"sat-r">>),
    gen_server:cast(Pid, {advance, 30_000_000_000, 1, self(), a}),
    receive {advanced, a, _, ok} -> ok after 1000 -> error(no_answer) end,
    St = sat_owner:physics_state(Pid),
    gen_server:cast(Pid, {advance, 30_000_000_000, 1, self(), b}),
    receive {advanced, b, _, ok} -> ok after 1000 -> error(no_answer) end,
    ?assertEqual(St, sat_owner:physics_state(Pid)).

crash_restarts_only_that_owner() ->
    Others = [{Id, swarm:whereis(Id)} || Id <- [<<"sat-a">>, <<"sat-b">>, <<"sat-c">>]],
    Pid = start(<<"sat-f">>),
    N = swarm:count(),
    exit(Pid, kill),
    wait(fun() -> case swarm:whereis(<<"sat-f">>) of P when is_pid(P) -> P =/= Pid; _ -> false end end, 100),
    New = swarm:whereis(<<"sat-f">>),
    ?assertNotEqual(Pid, New),
    ?assertMatch(#{lifecycle := active, state_version := 0}, sat_owner:status(New)),
    ?assertEqual(Others, [{Id, swarm:whereis(Id)} || {Id, _} <- Others]),
    ?assertEqual(N, swarm:count()).

hot_state_within_cap() ->
    Pid = start(<<"sat-g">>),
    [{accepted, _} = cmd(Pid, <<"k", (integer_to_binary(I))/binary>>, set_goal, #{}) || I <- lists:seq(1, 40)],
    ?assert(byte_size(sat_owner:hot_state(Pid)) =< 8192).

wait(_, 0) -> ok;
wait(F, N) -> case F() of true -> ok; false -> receive after 10 -> wait(F, N - 1) end end.
