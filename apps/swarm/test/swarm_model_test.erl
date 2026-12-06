-module(swarm_model_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).

model_test_() ->
    {foreach, fun() -> ok end, fun(_) -> stop() end,
     [fun satellites_never_call/0,
      fun budget_spends_and_refills_with_sim_time/0,
      fun concurrency_queue_and_deadline/0,
      fun one_analysis_per_cluster_incident/0,
      fun replay_answers_from_the_record/0]}.

start(Env) ->
    application:load(swarm),
    [application:set_env(swarm, K, V) || {K, V} <- maps:to_list(Env)],
    {ok, _} = application:ensure_all_started(swarm).

stop() ->
    catch swarm_clock:stop(),
    application:stop(swarm),
    [application:unset_env(swarm, K) || K <- [model_budget, model_backend, model_log, model_mode]].

ask(Level, Key, T, Deadline) ->
    Ref = make_ref(),
    swarm_model:ask(Level, #{key => Key, prompt => <<"p-", Key/binary>>, sim_ns => T, deadline_ms => Deadline},
                    <<"rules">>, self(), Ref),
    Ref.

result(Ref) -> receive {model_result, Ref, R} -> R after 5000 -> error(no_result) end.

satellites_never_call() ->
    start(#{model_backend => {fake, 10}}),
    #{path := no_model, reason := no_budget_at_level, answer := <<"rules">>} = result(ask(satellite, <<"a">>, 0, 1000)).

budget_spends_and_refills_with_sim_time() ->
    start(#{model_backend => {fake, 10}, model_budget => #{cluster => #{per_sim_minute => 2, concurrent => 4, queue => 10}}}),
    [R1, R2, R3] = [result(ask(cluster, K, 0, 5000)) || K <- [<<"k1">>, <<"k2">>, <<"k3">>]],
    ?assertMatch([model, model, {no_model, budget_exhausted}],
                 [case R of #{path := model} -> model; #{path := P, reason := Why} -> {P, Why} end || R <- [R1, R2, R3]]),
    #{answer := <<"rules">>} = R3,
    %% half a simulated minute gives one call back; a whole minute, two (not more)
    #{path := model} = result(ask(cluster, <<"k4">>, 30 * ?S, 5000)),
    #{path := no_model} = result(ask(cluster, <<"k5">>, 30 * ?S, 5000)),
    #{cluster := #{asked := 5, model := 3, {no_model, budget_exhausted} := 2}} = swarm_model:stats().

concurrency_queue_and_deadline() ->
    start(#{model_backend => {fake, 300}, model_budget => #{cluster => #{per_sim_minute => 100, concurrent => 1, queue => 2}}}),
    A = ask(cluster, <<"a">>, 0, 5000),        %% runs
    B = ask(cluster, <<"b">>, 0, 100),         %% waits; its 100 ms deadline passes while A runs
    C = ask(cluster, <<"c">>, 0, 5000),        %% waits too
    D = ask(cluster, <<"d">>, 0, 5000),        %% the queue is full
    #{path := no_model, reason := queue_full} = result(D),
    #{path := model} = result(A),
    #{path := no_model, reason := deadline_passed} = result(B),
    #{path := model} = result(C).

%% two clusters in trouble, many satellites: two incidents, two questions
one_analysis_per_cluster_incident() ->
    start(#{model_backend => {fake, 20}}),
    {ok, _} = swarm_provision:run(#{target => 600, planes_per_shell => 10, cluster_size => 10}),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"m">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    Cl = <<"c-S1-00-0000">>,
    InCluster = [Id || {Id, P} <- ets:tab2list(swarm_owners), maps:get(cluster_mgr, sat_owner:status(P)) =:= Cl],
    ?assertEqual(10, length(InCluster)),
    Other = <<"sat-S4-03-00002">>,
    [ok = sat_owner:telemetry_sync(swarm:whereis(Id), #{sim_ns => 30 * ?S, battery_wh => 100.0})
     || Id <- [Other | InCluster]],
    {ok, _} = swarm_clock:step(2),
    wait(fun() -> analysed(Cl) andalso analysed(<<"c-S4-03-0000">>) end, 200),
    #{incident := #{path := model, degraded := 10, analysis := <<"Analysis (fake model): ", _/binary>>}, incidents := 1} =
        swarm_mgr:info(Cl),
    #{incident := #{degraded := 1}, incidents := 1} = swarm_mgr:info(<<"c-S4-03-0000">>),
    #{cluster := #{asked := 2, model := 2}} = swarm_model:stats(),
    %% healthy again: the incident closes; no new question
    [ok = sat_owner:telemetry_sync(swarm:whereis(Id), #{sim_ns => 90 * ?S, battery_wh => 3000.0}) || Id <- InCluster],
    {ok, _} = swarm_clock:step(1),
    wait(fun() -> maps:get(incident, swarm_mgr:info(Cl)) =:= undefined end, 200),
    #{last_incident := #{closed_sim_ns := _}} = swarm_mgr:info(Cl),
    #{cluster := #{asked := 2}} = swarm_model:stats().

%% DET-002: a replay answers from the record; the model is never asked
replay_answers_from_the_record() ->
    Log = filename:join(element(2, file:get_cwd()),
                        "_build/test/model_" ++ integer_to_list(erlang:unique_integer([positive])) ++ "/answers.log"),
    Run = fun(Env) ->
        start(Env#{model_log => Log}),
        {ok, _} = swarm_provision:run(#{target => 600, planes_per_shell => 10, cluster_size => 10}),
        {ok, C} = swarm_clock:start_link(#{run_id => <<"r">>, step_ns => 30 * ?S}), unlink(C),
        {ok, _} = swarm_clock:step(1),
        [ok = sat_owner:telemetry_sync(swarm:whereis(Id), #{sim_ns => 30 * ?S, battery_wh => 100.0})
         || Id <- [<<"sat-S2-05-00001">>, <<"sat-S6-09-00004">>]],
        {ok, _} = swarm_clock:step(1),
        Cls = [<<"c-S2-05-0000">>, <<"c-S6-09-0000">>],
        wait(fun() -> lists:all(fun analysed/1, Cls) end, 200),
        A = [maps:with([id, analysis], maps:get(incident, swarm_mgr:info(Cl))) || Cl <- Cls],
        St = swarm_model:stats(),
        stop(),
        {A, St}
    end,
    {Live, #{cluster := #{model := 2}}} = Run(#{model_backend => {fake, 20}}),
    %% a backend that would never answer in time: any real call would fail the test
    {Replayed, #{cluster := RS}} = Run(#{model_backend => {fake, 600000}, model_mode => replay}),
    ?assertEqual(Live, Replayed),
    ?assertEqual(2, maps:get(replayed, RS)),
    ?assertNot(maps:is_key(model, RS)),
    file:del_dir_r(filename:dirname(Log)).

analysed(Cl) ->
    case swarm_mgr:info(Cl) of
        #{incident := #{analysis := A}} -> A =/= pending;
        _ -> false
    end.

wait(_, 0) -> ok;
wait(F, N) -> case F() of true -> ok; false -> receive after 20 -> wait(F, N - 1) end end.
