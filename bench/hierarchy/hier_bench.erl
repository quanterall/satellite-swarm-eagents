%% hier_bench.erl
%% Phase 0, step 4: the hierarchy (specification §9, §23.1).
%% For each population: provision it with all its managers, then measure
%%   - provisioning: time, satellites and managers, memory per satellite with its share of managers
%%   - goals: one goal from the orchestrator to every satellite and back, acknowledged (three runs)
%%   - aggregation: clock steps with every satellite reporting to its cluster manager; wall time per
%%     step, and how long after the step the orchestrator holds the aggregate of all satellites
-module(hier_bench).
-export([main/1]).

-define(S, 1_000_000_000).

main([Out, Fanout | Pops]) ->
    R = [pop(list_to_integer(N), list_to_integer(Fanout)) || N <- Pops],
    ok = file:write_file(Out, json(#{otp_release => list_to_binary(erlang:system_info(otp_release)),
                                     schedulers => erlang:system_info(schedulers_online),
                                     fanout_limit => list_to_integer(Fanout), populations => R})),
    io:format("report: ~s~n", [Out]).

pop(N, Fanout) ->
    {ok, _} = application:ensure_all_started(swarm),
    gc(), M0 = erlang:memory(total), P0 = erlang:system_info(process_count),
    {ok, Prov} = swarm_provision:run(#{target => N, fanout_limit => Fanout}),
    gc(), M1 = erlang:memory(total), P1 = erlang:system_info(process_count),
    Managers = maps:get(clusters, Prov) + maps:get(planes, Prov) + maps:get(shells, Prov) + 1,
    Goals = [goal(I) || I <- lists:seq(1, 3)],
    {ok, C} = swarm_clock:start_link(#{run_id => <<"hb">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    Steps = [step(N) || _ <- lists:seq(1, 5)],
    R = #{instances => N, provision => Prov#{managers => Managers},
          memory_per_satellite_bytes => (M1 - M0) / N, processes_added => P1 - P0,
          goal_round_ms => [G || {G, _} <- Goals], goal_counts => element(2, hd(Goals)),
          step_ms => [S || {S, _} <- Steps], aggregate_after_step_ms => [A || {_, A} <- Steps],
          memory_total => erlang:memory(total)},
    io:format("== ~p: ~p~n", [N, R]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

goal(I) ->
    G = <<"bench-goal-", (integer_to_binary(I))/binary>>,
    T = now_us(),
    {ok, Counts} = swarm_mgr:run_goal(swarm_provision:root(),
                                      #{goal_id => G, payload => #{goal_type => station_keeping},
                                        deadline_sim_ns => 3600 * ?S}, 600000),
    {(now_us() - T) / 1000, Counts}.

%% one clock step, then wait until the orchestrator's aggregate for it covers everyone
step(N) ->
    T = now_us(),
    {ok, To} = swarm_clock:step(1),
    Step = now_us(),
    wait_aggregate(To, N),
    {(Step - T) / 1000, (now_us() - Step) / 1000}.

wait_aggregate(To, N) ->
    case swarm_mgr:info(swarm_provision:root()) of
        #{latest := {To, #{n := N}, _}} -> ok;
        _ -> timer:sleep(1), wait_aggregate(To, N)
    end.

gc() -> [erlang:garbage_collect(P) || P <- erlang:processes()], ok.
now_us() -> erlang:monotonic_time(microsecond).

json(M) when is_map(M) ->
    ["{", lists:join(",", [[json(to_bin(K)), ":", json(V)] || {K, V} <- lists:sort(maps:to_list(M))]), "}"];
json(L) when is_list(L) -> ["[", lists:join(",", [json(X) || X <- L]), "]"];
json(null) -> "null";
json(A) when is_atom(A) -> json(atom_to_binary(A));
json(B) when is_binary(B) -> [$", B, $"];
json(I) when is_integer(I) -> integer_to_list(I);
json(F) when is_float(F) -> float_to_list(F, [short]).
to_bin(A) when is_atom(A) -> atom_to_binary(A);
to_bin(B) when is_binary(B) -> B.
