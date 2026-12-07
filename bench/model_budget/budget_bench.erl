%% budget_bench.erl
%% Phase 0, step 6: an anomaly burst against the model budget (specification §7.9).
%% For each population and each burst fraction:
%%   - provision, run one clock step, then put the given fraction of satellites
%%     below their battery limit at once, in two patterns: spread over the
%%     constellation, and neighbours (a contiguous block, whole clusters)
%%   - keep stepping the clock (30 s steps) until every opened incident has an
%%     analysis, or 180 s of wall time
%% The model is a fake with a fixed delay (SSE_MODEL_DELAY_MS, default 2000):
%% it never reaches a real model. Reported: affected satellites, incidents
%% (one per affected cluster), questions asked of the gate, answered by the
%% model, answered by the rules and why, and the wall time until every
%% incident had an analysis.
-module(budget_bench).
-export([main/1]).

-define(S, 1_000_000_000).

main([Out, Delay | Args]) ->
    {Pops, Fracs} = lists:splitwith(fun(A) -> not lists:member($., A) end, Args),
    application:load(swarm),
    application:set_env(swarm, model_backend, {fake, list_to_integer(Delay)}),
    R = [run(list_to_integer(N), list_to_float(F), P) || N <- Pops, F <- Fracs, P <- [spread, neighbours]],
    ok = file:write_file(Out, json(#{otp_release => list_to_binary(erlang:system_info(otp_release)),
                                     model_delay_ms => list_to_integer(Delay),
                                     cluster_budget => swarm_model:budget(cluster), runs => R})),
    io:format("report: ~s~n", [Out]).

%% spread: every 1/Frac-th satellite, so each lands in a different cluster;
%% neighbours: a contiguous block of satellites (whole clusters of a plane),
%% as a correlated anomaly would hit them.
run(N, Frac, Pattern) ->
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => N}),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"mb">>, step_ns => 30 * ?S}), unlink(C),
    {ok, T1} = swarm_clock:step(1),
    Ids = [Id || {Id, _} <- lists:sort(ets:tab2list(swarm_owners))],
    Hit = case Pattern of
        spread -> Every = max(1, round(1 / Frac)), [Id || {I, Id} <- lists:enumerate(Ids), I rem Every =:= 0];
        neighbours -> lists:sublist(Ids, round(N * Frac))
    end,
    [ok = sat_owner:telemetry_sync(swarm:whereis(Id), #{sim_ns => T1, battery_wh => 100.0}) || Id <- Hit],
    Clusters = lists:usort([maps:get(cluster_mgr, sat_owner:status(swarm:whereis(Id))) || Id <- Hit]),
    W0 = erlang:monotonic_time(millisecond),
    Steps = step_until_analysed(Clusters, W0 + 180000, 0),
    Wall = erlang:monotonic_time(millisecond) - W0,
    Inc = [maps:get(incident, swarm_mgr:info(Cl)) || Cl <- Clusters],
    Paths = lists:foldl(fun(#{path := P} = I, M) ->
                            K = case P of model -> model; _ -> iolist_to_binary(["no_model:", atom_to_list(maps:get(reason, I))]) end,
                            M#{K => maps:get(K, M, 0) + 1};
                           (_, M) -> M#{pending => maps:get(pending, M, 0) + 1} end, #{}, Inc),
    St = swarm_model:stats(),
    R = #{instances => N, fraction => Frac, pattern => Pattern, satellites_affected => length(Hit), incidents => length(Clusters),
          questions_asked => maps:get(asked, maps:get(cluster, St, #{}), 0),
          satellite_level_calls => maps:get(asked, maps:get(satellite, St, #{}), 0),
          analyses => Paths, wall_ms_until_all_analysed => Wall, clock_steps => Steps,
          model_ms_max => maps:get(model_ms_max, maps:get(cluster, St, #{}), null)},
    io:format("== ~p at ~p ~p: ~p~n", [N, Frac, Pattern, R]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

step_until_analysed(Clusters, Deadline, N) ->
    Pending = [Cl || Cl <- Clusters, not analysed(Cl)],
    case Pending =:= [] orelse erlang:monotonic_time(millisecond) > Deadline of
        true -> N;
        false -> {ok, _} = swarm_clock:step(1), timer:sleep(50), step_until_analysed(Clusters, Deadline, N + 1)
    end.

analysed(Cl) ->
    case swarm_mgr:info(Cl) of
        #{incident := #{analysis := A}} -> A =/= pending;
        _ -> false
    end.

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
