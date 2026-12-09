-module(swarm_hierarchy_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).
-define(CFG, #{target => 1000, planes_per_shell => 10, cluster_size => 10}).

hierarchy_test_() ->
    {foreach, fun() -> {ok, _} = application:ensure_all_started(swarm) end,
     fun(_) -> catch swarm_clock:stop(), application:stop(swarm) end,
     [fun provisions_the_tree/0,
      fun same_scenario_same_constellation/0,
      fun goal_reaches_everyone_once/0,
      fun fanout_limit_still_completes/0,
      fun obsolete_epoch_is_refused/0,
      fun summaries_aggregate_to_the_top/0]}.

goal(G) -> #{goal_id => G, payload => #{goal_type => station_keeping}, deadline_sim_ns => 3600 * ?S}.

provisions_the_tree() ->
    {ok, #{satellites := 1000, shells := 6, planes := 60, clusters := Cl}} = swarm_provision:run(?CFG),
    %% the plan, computed without starting anything, matches what was built
    #{clusters := Cl, planes := 60, shells := 6, managers := M} = swarm_provision:plan(?CFG),
    ?assertEqual(Cl + 60 + 6 + 1, M),
    %% 1000 over 6 shells and 10 planes each: 16-17 per plane, 2 clusters per plane
    ?assertEqual(120, Cl),
    #{expected := 6, level := constellation} = swarm_mgr:info(swarm_provision:root()),
    Sat = swarm:whereis(<<"sat-S3-04-00012">>),
    #{cluster_mgr := <<"c-S3-04-0001">>, manager_epoch := 1} = sat_owner:status(Sat),
    #{expected := 7, parent := <<"p-S3-04">>, level := cluster} = swarm_mgr:info(<<"c-S3-04-0001">>),
    #{parent := <<"s-S3">>} = swarm_mgr:info(<<"p-S3-04">>).

%% SYS-006: the same scenario gives the same ids and orbits
same_scenario_same_constellation() ->
    {ok, _} = swarm_provision:run(?CFG),
    First = lists:sort([{Id, sat_owner:physics_state(P)} || {Id, P} <- ets:tab2list(swarm_owners)]),
    application:stop(swarm),
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(?CFG),
    ?assertEqual(First, lists:sort([{Id, sat_owner:physics_state(P)} || {Id, P} <- ets:tab2list(swarm_owners)])).

goal_reaches_everyone_once() ->
    {ok, _} = swarm_provision:run(?CFG),
    {ok, #{accepted := 1000, rejected := 0, duplicate := 0}} = swarm_mgr:run_goal(swarm_provision:root(), goal(<<"g1">>), 10000),
    #{objective := #{goal_id := <<"g1">>, goal_type := station_keeping}} = sat_owner:status(swarm:whereis(<<"sat-S1-00-00000">>)),
    %% the same goal again: every satellite recognises it, nothing applied twice
    {ok, #{accepted := 0, duplicate := 1000}} = swarm_mgr:run_goal(swarm_provision:root(), goal(<<"g1">>), 10000).

fanout_limit_still_completes() ->
    {ok, _} = swarm_provision:run(maps:put(fanout_limit, 2, ?CFG)),
    {ok, #{accepted := 1000}} = swarm_mgr:run_goal(swarm_provision:root(), goal(<<"g2">>), 10000),
    #{inflight := 0, queued := 0, goals := 0} = swarm_mgr:info(<<"c-S2-03-0000">>).

%% a satellite that has seen a newer manager epoch refuses the old one (§9.5)
obsolete_epoch_is_refused() ->
    {ok, _} = swarm_provision:run(?CFG),
    Pid = swarm:whereis(<<"sat-S5-07-00003">>),
    {accepted, _} = sat_owner:command(Pid, #{command_id => <<"e">>, idempotency_key => <<"e">>, type => set_goal,
                                             source_epoch => 2, deadline_sim_ns => 3600 * ?S, payload => #{}}),
    {ok, #{accepted := 999, rejected := 1}} = swarm_mgr:run_goal(swarm_provision:root(), goal(<<"g3">>), 10000),
    %% and a burn still needs a version
    {rejected, #{reason_codes := [version_required]}} =
        sat_owner:command(Pid, #{command_id => <<"b">>, idempotency_key => <<"b">>, type => burn, source_epoch => 2,
                                 deadline_sim_ns => 3600 * ?S, payload => #{direction => prograde, duration_s => 10}}).

summaries_aggregate_to_the_top() ->
    {ok, _} = swarm_provision:run(?CFG),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"h">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(2),
    wait(fun() -> case swarm_mgr:info(swarm_provision:root()) of
                      #{latest := {T, _, _}} -> T =:= 60 * ?S;
                      _ -> false
                  end end, 200),
    #{latest := {_, #{n := 1000, active := 1000, safe_hold := 0, propellant_min_kg := 40.0} = Agg, _}} =
        swarm_mgr:info(swarm_provision:root()),
    ?assert(abs(maps:get(propellant_sum_kg, Agg) - 40000.0) < 1.0e-6),
    %% a plane manager holds its own aggregate only
    #{latest := {_, #{n := N}, _}} = swarm_mgr:info(<<"p-S1-00">>),
    ?assert(N >= 16 andalso N =< 17).

wait(_, 0) -> ok;
wait(F, N) -> case F() of true -> ok; false -> receive after 20 -> wait(F, N - 1) end end.

%% -- corrections from the external review --------------------------------------------

review_test_() ->
    {foreach, fun() -> {ok, _} = application:ensure_all_started(swarm) end,
     fun(_) -> application:unset_env(swarm, goal_timeout_ms), application:stop(swarm) end,
     [fun summaries_count_once_per_child/0,
      fun silent_child_gives_partial_aggregate/0,
      fun repeated_goal_answers_every_caller/0,
      fun goal_times_out_with_counts/0,
      fun restarted_manager_takes_next_epoch/0,
      fun provisioning_refuses_duplicates_and_rolls_back/0,
      fun manager_failover_resumes_its_goal/0,
      fun transfer_moves_a_satellite/0]}.

agg(N) -> #{n => N, active => N, degraded => 0, safe_hold => 0, other => 0, alerts => 0,
            alert_kinds => #{}, propellant_min_kg => 40.0, propellant_sum_kg => 40.0 * N}.

mgr(Id, Kids) ->
    {ok, P} = swarm_mgr_sup:start_mgr(#{id => Id, level => plane, children => Kids, child_kind => mgr}),
    P.

summaries_count_once_per_child() ->
    mgr(<<"p-x">>, [<<"a">>, <<"b">>]),
    swarm_mgr:summary(<<"p-x">>, <<"a">>, 30, agg(10)),
    swarm_mgr:summary(<<"p-x">>, <<"a">>, 30, agg(10)),            %% the same child again
    #{latest := undefined} = swarm_mgr:info(<<"p-x">>),
    swarm_mgr:summary(<<"p-x">>, <<"b">>, 30, agg(7)),
    #{latest := {30, #{n := 17, missing := 0}, _}} = swarm_mgr:info(<<"p-x">>),
    swarm_mgr:summary(<<"p-x">>, <<"b">>, 30, agg(7)),            %% late: already reported
    #{latest := {30, #{n := 17}, _}} = swarm_mgr:info(<<"p-x">>).

silent_child_gives_partial_aggregate() ->
    mgr(<<"p-y">>, [<<"a">>, <<"b">>, <<"c">>]),
    swarm_mgr:summary(<<"p-y">>, <<"a">>, 30, agg(10)),
    swarm_mgr:summary(<<"p-y">>, <<"b">>, 30, agg(10)),
    %% c never reports 30; a reports 60: 30 is reported as it is, one child missing
    swarm_mgr:summary(<<"p-y">>, <<"a">>, 60, agg(10)),
    #{latest := {30, #{n := 20, missing := 1}, _}} = swarm_mgr:info(<<"p-y">>).

repeated_goal_answers_every_caller() ->
    {ok, _} = swarm_provision:run(#{target => 100, planes_per_shell => 2, cluster_size => 10}),
    Root = swarm_provision:root(),
    Goal = #{goal_id => <<"twice">>, payload => #{}, deadline_sim_ns => 3600 * 1_000_000_000},
    Self = self(),
    spawn(fun() -> Self ! {other, swarm_mgr:run_goal(Root, Goal, 5000)} end),
    {ok, #{accepted := A1}} = swarm_mgr:run_goal(Root, Goal, 5000),
    {ok, #{accepted := A2, duplicate := D2}} = receive {other, R} -> R after 6000 -> error(no_answer) end,
    %% one ran it, the other was answered with the same run's counts
    ?assertEqual({100, 100, 0}, {A1, A2, D2}).

goal_times_out_with_counts() ->
    application:set_env(swarm, goal_timeout_ms, 300),
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    [Sat | _] = [Id || {Id, _} <- lists:sort(ets:tab2list(swarm_owners))],
    ok = sys:suspend(swarm:whereis(Sat)),                         %% one satellite will not answer in time
    {ok, #{accepted := 59, timeout := 1}} =
        swarm_mgr:run_goal(swarm_provision:root(), #{goal_id => <<"slow">>, payload => #{},
                                                     deadline_sim_ns => 3600 * 1_000_000_000}, 5000),
    sys:resume(swarm:whereis(Sat)).

restarted_manager_takes_next_epoch() ->
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    Cl = <<"c-S1-00-0000">>,
    #{epoch := 1} = swarm_mgr:info(Cl),
    Old = swarm_mgr:whereis(Cl),
    exit(Old, kill),
    wait(fun() -> case swarm_mgr:whereis(Cl) of P when is_pid(P) -> P =/= Old; _ -> false end end, 100),
    #{epoch := 2} = swarm_mgr:info(Cl),
    Sat = <<"sat-S1-00-00000">>,
    wait(fun() -> maps:get(manager_epoch, sat_owner:status(swarm:whereis(Sat))) =:= 2 end, 100),
    %% a command from the manager's earlier life is refused
    {rejected, #{reason_codes := [obsolete_epoch]}} =
        sat_owner:command(swarm:whereis(Sat), #{command_id => <<"old">>, idempotency_key => <<"old">>, type => set_goal,
                                                source_epoch => 1, deadline_sim_ns => 3600 * 1_000_000_000, payload => #{}}).

provisioning_refuses_duplicates_and_rolls_back() ->
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    ?assertMatch({error, {already_running, 60, _}}, swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10})),
    ?assertEqual(60, swarm:count()),
    %% a manager that cannot start (its id taken by a live process) fails the run: nothing of it stays
    application:stop(swarm), {ok, _} = application:ensure_all_started(swarm),
    swarm_mgr:register(<<"c-S2-00-0000">>, spawn(fun() -> receive stop -> ok end end)),
    meck_free_bad_mgr(),
    {error, {provisioning_failed, _, _}} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    ?assertEqual(0, swarm:count()),
    ?assertEqual([], [P || P <- [swarm:whereis(<<"sat-S1-00-00000">>)], is_pid(P)]).

%% make the start of one cluster manager fail: a plane manager with that id's
%% partition supervisor gone
meck_free_bad_mgr() ->
    ok = supervisor:terminate_child(swarm_sup, {managers, swarm:partition(<<"c-S2-00-0000">>)}).

%% HIE-006: a cluster manager killed in the middle of a goal resumes it; the
%% caller still gets counts covering every satellite
manager_failover_resumes_its_goal() ->
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    Cl = <<"c-S3-00-0000">>,
    Slow = <<"sat-S3-00-00004">>,
    ok = sys:suspend(swarm:whereis(Slow)),             %% the goal cannot finish yet
    Self = self(),
    spawn(fun() -> Self ! {done, swarm_mgr:run_goal(swarm_provision:root(),
                        #{goal_id => <<"resume">>, payload => #{}, deadline_sim_ns => 3600 * 1_000_000_000}, 10000)} end),
    wait(fun() -> maps:get(goals, swarm_mgr:info(Cl)) =:= 1 end, 100),
    Old = swarm_mgr:whereis(Cl),
    exit(Old, kill),
    wait(fun() -> case swarm_mgr:whereis(Cl) of P when is_pid(P) -> P =/= Old; _ -> false end end, 100),
    ok = sys:resume(swarm:whereis(Slow)),
    {ok, #{accepted := A, duplicate := D, timeout := 0}} = receive {done, R} -> R after 12000 -> error(no_answer) end,
    %% the cluster's satellites answer the resumed goal as a duplicate: the nine that
    %% applied it before the crash, and the slow one, which applied the first copy
    %% still in its mailbox (its answer went to the dead manager) before this one
    ?assertEqual(60, A + D),
    ?assertEqual(10, D).

%% a satellite moved to another cluster: its new manager's goals reach it, its old one's are refused
transfer_moves_a_satellite() ->
    {ok, _} = swarm_provision:run(#{target => 120, planes_per_shell => 1, cluster_size => 10}),
    From = <<"c-S1-00-0000">>, To = <<"c-S1-00-0001">>,
    Sat = <<"sat-S1-00-00003">>,
    ok = swarm_mgr:transfer(Sat, From, To),
    wait(fun() -> maps:get(cluster_mgr, sat_owner:status(swarm:whereis(Sat))) =:= To end, 100),
    #{expected := 9} = swarm_mgr:info(From),
    #{expected := 11} = swarm_mgr:info(To),
    G = fun(Id) -> #{goal_id => Id, payload => #{}, deadline_sim_ns => 3600 * 1_000_000_000} end,
    {ok, #{accepted := 11}} = swarm_mgr:run_goal(To, G(<<"to">>), 5000),
    {ok, #{accepted := 9}} = swarm_mgr:run_goal(From, G(<<"from">>), 5000),
    %% a command in the old manager's name is refused, whatever its epoch
    {rejected, #{reason_codes := [not_my_manager]}} =
        sat_owner:command(swarm:whereis(Sat), #{command_id => <<"x">>, idempotency_key => <<"x">>, type => set_goal,
                                                source_id => From, source_epoch => 99,
                                                deadline_sim_ns => 3600 * 1_000_000_000, payload => #{}}).

%% a named layout with shells of their own sizes: Starlink's groups, scaled to the target,
%% provisioned with each shell's count
starlink_layout_test() ->
    L = swarm_provision:layout(<<"starlink-2026-12-08">>, 10495),
    ?assertEqual(10495, lists:sum([C || {_, _, _, C} <- L])),
    ?assertEqual(3472, hd([C || {<<"L53A">>, _, _, C} <- L])),
    S = swarm_provision:layout(<<"starlink-2026-12-08">>, 300),
    ?assertEqual(300, lists:sum([C || {_, _, _, C} <- S])),
    {ok, _} = application:ensure_all_started(swarm),
    try
        {ok, #{satellites := 300, shells := 9}} = swarm_provision:run(#{target => 300, shells => S, planes_per_shell => 4}),
        %% a satellite of the 97.5-degree shell is on that inclination
        #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(<<"sat-L97-00-00000">>)),
        {Hx, Hy, Hz} = swarm_orbit:cross(R, V),
        ?assert(abs(math:acos(Hz / math:sqrt(Hx * Hx + Hy * Hy + Hz * Hz)) * 180 / math:pi() - 97.5) < 1.0e-6)
    after application:stop(swarm) end.
