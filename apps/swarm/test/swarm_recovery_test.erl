-module(swarm_recovery_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).

recovery_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [{timeout, 30, fun crash_burst_keeps_the_partition/0},
      {timeout, 30, fun crash_loop_is_quarantined_then_released/0},
      {timeout, 30, fun owner_supervisor_loss_loses_nobody/0},
      {timeout, 30, fun ledger_outlives_restarts_and_the_window/0},
      {timeout, 30, fun ledger_forgets_after_the_deadline/0},
      {timeout, 30, fun restored_owner_catches_up/0},
      {timeout, 30, fun silent_owner_is_retried_then_quarantined/0},
      {timeout, 30, fun physics_failure_is_quarantined/0},
      {timeout, 30, fun fenced_clock_stops/0}]}.

setup() ->
    Dir = filename:join(element(2, file:get_cwd()), "_build/test/store_" ++ integer_to_list(erlang:unique_integer([positive]))),
    application:load(swarm),
    application:set_env(ese, store_dir, Dir),
    application:set_env(ese, step_timeout_ms, 300),
    {ok, _} = application:ensure_all_started(swarm),
    Dir.

cleanup(Dir) ->
    catch ese_clock:stop(),
    application:stop(swarm),
    [application:unset_env(ese, K) || K <- [store_dir, step_timeout_ms]],
    file:del_dir_r(Dir).

spec(Id) ->
    {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.2, 0.4),
    #{id => Id, shell => <<"S1">>, plane => 0, cluster => 0, sim_ns => 0, pos_m => R, vel_mps => V,
      mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}.

start(Id) -> {ok, P} = ese:start_entity(spec(Id)), P.

clock() -> {ok, C} = ese_clock:start_link(#{run_id => <<"rec">>, step_ns => 30 * ?S}), unlink(C).

cmd(Pid, Key, Type, Payload) ->
    #{state_version := V, sim_ns := Now, manager_epoch := E} = sat_owner:status(Pid),
    sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => Type, expected_state_version => V,
                             source_epoch => E, deadline_sim_ns => Now + 600 * ?S, payload => Payload}).

%% ids that all fall in partition N
in_partition(N, K) -> lists:sublist([Id || I <- lists:seq(1, 5000), Id <- [<<"p", (integer_to_binary(I))/binary>>],
                                           ese:partition(Id) =:= N], K).

wait_new(Id, Old) -> wait(fun() -> case ese:whereis(Id) of P when is_pid(P) -> P =/= Old andalso is_process_alive(P); _ -> false end end, 200).

%% ten owners of one partition crash within a second: the partition survives, all ten come back
crash_burst_keeps_the_partition() ->
    Ids = in_partition(7, 30),
    Pids = [start(Id) || Id <- Ids],
    {Victims, Others} = lists:split(10, lists:zip(Ids, Pids)),
    Sup = whereis(ese_part_sup:name(7)),
    [exit(P, kill) || {_, P} <- Victims],
    [wait_new(Id, P) || {Id, P} <- Victims],
    ?assertEqual(Sup, whereis(ese_part_sup:name(7))),
    ?assert(lists:all(fun({Id, P}) -> ese:whereis(Id) =/= P end, Victims)),
    ?assertEqual(Others, [{Id, ese:whereis(Id)} || {Id, _} <- Others]),
    ?assertEqual([], ese_keeper:quarantined()).

crash_loop_is_quarantined_then_released() ->
    Id = <<"loop">>,
    P0 = start(Id),
    lists:foldl(fun(_, P) -> exit(P, kill), wait_new(Id, P), ese:whereis(Id) end, P0, lists:seq(1, 3)),
    exit(ese:whereis(Id), kill),
    wait(fun() -> ese_keeper:quarantined() =/= [] end, 200),
    [{Id, {crashed_too_often, killed}, _}] = ese_keeper:quarantined(),
    ?assertEqual([], ets:lookup(ese:members(ese:partition(Id)), Id)),
    {ok, P} = ese_keeper:release(Id),
    ?assertEqual(P, ese:whereis(Id)),
    ?assertEqual([], ese_keeper:quarantined()).

owner_supervisor_loss_loses_nobody() ->
    Ids = in_partition(3, 20),
    Old = [{Id, start(Id)} || Id <- Ids],
    exit(whereis(ese_part_sup:name(3)), kill),
    %% the owners die when the exit signal reaches them, which takes a moment:
    %% wait for the restarted ones, new pids, not for the old ones still running
    [wait_new(Id, P) || {Id, P} <- Old],
    ?assertEqual(20, length([Id || Id <- Ids, is_process_alive(ese:whereis(Id))])),
    ?assertEqual([], ese_keeper:quarantined()).

%% exactly-once over restarts, and beyond the 16 recent commands
ledger_outlives_restarts_and_the_window() ->
    Id = <<"ledger">>,
    P0 = start(Id),
    {accepted, First} = cmd(P0, <<"burn-1">>, burn, #{direction => prograde, duration_s => 30}),
    [{accepted, _} = cmd(P0, <<"g", (integer_to_binary(I))/binary>>, set_goal, #{}) || I <- lists:seq(1, 20)],
    {duplicate, First} = cmd(P0, <<"burn-1">>, burn, #{direction => prograde, duration_s => 30}),
    exit(P0, kill),
    wait_new(Id, P0),
    P1 = ese:whereis(Id),
    {duplicate, First} = cmd(P1, <<"burn-1">>, burn, #{direction => prograde, duration_s => 30}),
    %% and the restored state still has the burn the command started
    #{active_burn := #{direction := prograde}} = sat_owner:physics_state(P1).

ledger_forgets_after_the_deadline() ->
    Id = <<"forget">>,
    P = start(Id),
    Env = #{command_id => <<"k">>, idempotency_key => <<"k">>, type => set_goal, source_epoch => 0,
            deadline_sim_ns => 60 * ?S, payload => #{}},
    {accepted, _} = sat_owner:command(P, Env),
    clock(),
    {ok, _} = ese_clock:step(10),                       %% 300 s: past the deadline, pruned (every 10 steps)
    ?assertEqual(none, ese_store:outcome(Id, <<"k">>)),
    %% the same command now: refused as expired, not executed again
    exit(P, kill), wait_new(Id, P),
    {rejected, #{reason_codes := [command_expired]}} = sat_owner:command(ese:whereis(Id), Env).

%% REC-002: a crashed owner restores its snapshot and catches up through the
%% physics; it ends within 1 m of an identical twin that never crashed (§23.2)
restored_owner_catches_up() ->
    application:set_env(ese, snapshot_interval_s, 120),
    A = start(<<"twin-a">>), B = start(<<"twin-b">>),
    [{accepted, _} = cmd(P, <<"b">>, burn, #{direction => prograde, duration_s => 200}) || P <- [A, B]],
    clock(),
    {ok, _} = ese_clock:step(7),                        %% 210 s; snapshot at 120 s
    exit(A, kill), wait_new(<<"twin-a">>, A),
    {ok, _} = ese_clock:step(5),                        %% 360 s
    #{pos_m := Ra, propellant_kg := Pa, sim_ns := T} = sat_owner:physics_state(ese:whereis(<<"twin-a">>)),
    #{pos_m := Rb, propellant_kg := Pb, sim_ns := T} = sat_owner:physics_state(B),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(Ra, Rb)) < 1.0),
    ?assert(abs(Pa - Pb) < 1.0e-6),
    application:unset_env(ese, snapshot_interval_s).

silent_owner_is_retried_then_quarantined() ->
    [start(Id) || Id <- [<<"s1">>, <<"s2">>, <<"quiet">>]],
    clock(),
    ok = sys:suspend(ese:whereis(<<"quiet">>)),
    {ok, _} = ese_clock:step(1),
    #{stats := #{last_step := #{quarantined := [<<"quiet">>], advanced := 2, owners := 3}}} = ese_clock:info(),
    [{<<"quiet">>, {step, step_not_completed}, _}] = ese_keeper:quarantined(),
    %% the clock went on without it, explicitly; the others are at the new time
    #{sim_ns := 30000000000} = sat_owner:physics_state(ese:whereis(<<"s1">>)),
    sys:resume(ese:whereis(<<"quiet">>)).

physics_failure_is_quarantined() ->
    P = start(<<"bad">>), start(<<"good">>),
    %% mass_kg (element 7 of sat_entity's state, element 4 of ese_owner's): no valid physics input
    sys:replace_state(P, fun(O) -> setelement(4, O, setelement(7, element(4, O), -1.0)) end),
    clock(),
    {ok, _} = ese_clock:step(1),
    [{<<"bad">>, {step, failed}, _}] = ese_keeper:quarantined(),
    #{sim_ns := 30000000000} = sat_owner:physics_state(ese:whereis(<<"good">>)).

fenced_clock_stops() ->
    P = start(<<"newer">>),
    gen_server:cast(P, {advance, 0, 9, self(), seen}),             %% the owner has seen epoch 9
    receive {advanced, seen, _, _} -> ok end,
    clock(),                                                        %% epoch 1
    ?assertEqual({error, fenced}, ese_clock:step(1)),
    #{sim_ns := 0} = ese_clock:now().

wait(_, 0) -> error(timeout);
wait(F, N) -> case F() of true -> ok; false -> receive after 20 -> wait(F, N - 1) end end.
