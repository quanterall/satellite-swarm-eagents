%% stability_bench.erl
%% Phase 1's exit gate (specification §21): a stable run at 10,000 satellites,
%% with bounded fan-out and observable latency, everything happening at once.
%%
%% For Minutes of wall time, 30-second clock steps (event-driven), and on top:
%%   every step        1% of the satellites send telemetry; 0.2% are commanded a
%%                     30 s burn (through the Safety Validator and the store)
%%   every 20 steps    a goal from the orchestrator to every satellite, timed
%%   every 50 steps    a propulsion fault on one satellite; the previous one cleared
%%   every 100 steps   an owner killed
%%   every 400 steps   a cluster manager killed
%% The metrics write a snapshot every second (metrics.jsonl in the run).
%%
%% It passes when: nothing was quarantined; every goal was answered for every
%% satellite (accepted + duplicate + rejected = N, none timed out); no sampled
%% mailbox ever exceeded 10,000 messages (§23.5); node memory at the end is
%% within 10% of the start (after the first minute); and the step time's p99 in
%% the last quarter is at most 1.5 times that of the first.
-module(stability_bench).
-export([main/1]).

-define(S, 1_000_000_000).

main([Out, NArg, MinArg]) -> main([Out, NArg, MinArg, "false"]);
main([Out, NArg, MinArg, ProcArg]) ->
    N = list_to_integer(NArg), Minutes = list_to_integer(MinArg),
    Procedures = ProcArg =:= "true",
    rand:seed(exsss, {20261205, 1, 1}),
    {ok, _} = application:ensure_all_started(swarm),
    {ok, Prov} = swarm_provision:run(#{target => N, alt_jitter_km => case Procedures of true -> 1.0; false -> 0.0 end}),
    Ids = list_to_tuple(lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)])),
    Clusters = list_to_tuple([Id || {Id, _} <- lists:sort(ets:tab2list(swarm_managers)), binary:part(Id, 0, 2) =:= <<"c-">>]),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"stability">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    _ = Procedures andalso keep_station(),
    End = now_ms() + Minutes * 60_000,
    St = loop(End, Ids, Clusters, N, 1, #{steps => [], goals => [], faulty => undefined, kills => 0, mgr_kills => 0,
                                          burns => #{}, mem => [], t0 => now_ms(), procedures => Procedures,
                                          lifecycle => []}),
    Sim = maps:get(sim_ns, swarm_clock:now()),
    Report = report(St, N, Prov, Sim, Minutes),
    swarm_clock:stop(),
    application:stop(swarm),
    ok = file:write_file(Out, json:encode(jsonable(Report))),
    io:format("stability: ~s~n", [case maps:get(pass, Report) of true -> "pass"; false -> "FAIL" end]).

loop(End, Ids, Cl, N, K, St) ->
    case now_ms() > End of
        true -> St;
        false ->
            NI = tuple_size(Ids),
            Pick = fun() -> element(rand:uniform(NI), Ids) end,
            {ok, T} = swarm_clock:now() =:= ok orelse {ok, maps:get(sim_ns, swarm_clock:now())},
            %% telemetry and burns
            [sat_owner:telemetry(swarm:whereis(Pick()), #{sim_ns => T, battery_wh => 2500.0 + rand:uniform(500)})
             || _ <- lists:seq(1, max(1, N div 100))],
            Burns = [burn(Pick(), K) || _ <- lists:seq(1, max(1, N div 500))],
            St1 = St#{burns := lists:foldl(fun(R, M) -> M#{R => maps:get(R, M, 0) + 1} end, maps:get(burns, St), Burns)},
            St2 = every(K, 20, St1, fun(S) -> goal(K, N, S) end),
            St3 = every(K, 50, St2, fun(S) -> fault(Pick(), S) end),
            St4 = every(K, 100, St3, fun(S) -> kill_owner(Pick(), S) end),
            St5a = every(K, 400, St4, fun(S) -> kill_mgr(element(rand:uniform(tuple_size(Cl)), Cl), S) end),
            St5 = lifecycle(K, St5a),
            T0 = erlang:monotonic_time(microsecond),
            {ok, _} = swarm_clock:step(1),
            Ms = (erlang:monotonic_time(microsecond) - T0) / 1000,
            St6 = every(K, 100, St5, fun(S) -> S#{mem := [{now_ms() - maps:get(t0, S), erlang:memory(total)} | maps:get(mem, S)]} end),
            loop(End, Ids, Cl, N, K + 1, St6#{steps := [Ms | maps:get(steps, St6)]})
    end.

every(K, Every, St, F) when K rem Every =:= 0 -> F(St);
every(_, _, St, _) -> St.

burn(Id, K) ->
    case swarm:whereis(Id) of
        undefined -> gone;
        Pid ->
            Key = iolist_to_binary(["stab-", Id, "-", integer_to_binary(K)]),
            case catch sat_owner:status(Pid) of
                #{state_version := V, sim_ns := Now, manager_epoch := E, cluster_mgr := M} ->
                    case catch sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => burn,
                                                        expected_state_version => V, source_id => M, source_epoch => E,
                                                        deadline_sim_ns => Now + 600 * ?S,
                                                        payload => #{direction => prograde, duration_s => 30}}) of
                        {Status, _} -> Status;
                        _ -> unavailable
                    end;
                _ -> unavailable
            end
    end.

goal(K, N, St) ->
    G = <<"stab-goal-", (integer_to_binary(K))/binary>>,
    T0 = now_ms(),
    Now = maps:get(sim_ns, swarm_clock:now()),
    %% acknowledge: every satellite answers, and keeps the objective it has (station-keeping)
    R = swarm_mgr:run_goal(swarm_provision:root(), #{goal_id => G, payload => #{goal_type => acknowledge},
                                                      deadline_sim_ns => Now + 600 * ?S}, 120_000),
    Entry = case R of
        {ok, Counts} -> #{ms => now_ms() - T0, counts => Counts,
                          complete => maps:get(accepted, Counts) + maps:get(duplicate, Counts)
                                      + maps:get(rejected, Counts) =:= N andalso maps:get(timeout, Counts) =:= 0};
        {error, Why} -> #{ms => now_ms() - T0, error => Why, complete => false}
    end,
    _ = N,
    St#{goals := [Entry | maps:get(goals, St)]}.

fault(Id, #{faulty := Prev} = St) ->
    _ = case Prev of
        undefined -> ok;
        P -> catch sat_owner:inject_fault(swarm:whereis(P), clear)
    end,
    _ = catch sat_owner:inject_fault(swarm:whereis(Id), propulsion),
    St#{faulty := Id}.

kill_owner(Id, #{kills := K} = St) ->
    case swarm:whereis(Id) of
        P when is_pid(P) -> exit(P, kill), St#{kills := K + 1};
        _ -> St
    end.

kill_mgr(Id, #{mgr_kills := K} = St) ->
    case swarm_mgr:whereis(Id) of
        P when is_pid(P) -> exit(P, kill), St#{mgr_kills := K + 1};
        _ -> St
    end.

report(St, N, Prov, Sim, Minutes) ->
    Steps = lists:reverse(maps:get(steps, St)),
    Q = max(1, length(Steps) div 4),
    {First, Last} = {lists:sublist(Steps, Q), lists:nthtail(length(Steps) - Q, Steps)},
    P99 = fun(L) -> pct(lists:sort(L), 99) end,
    Goals = lists:reverse(maps:get(goals, St)),
    GoalMs = lists:sort([M || #{ms := M} <- Goals]),
    Mem = lists:reverse(maps:get(mem, St)),
    {MemStart, MemEnd} = case [B || {T, B} <- Mem, T > 60_000] of
        [] -> {null, null};
        L -> {hd(L), lists:last(L)}
    end,
    Snaps = swarm_metrics:last(600),
    MaxBox = lists:max([0 | [maps:get(max, maps:get(mailbox, X, #{}), 0)
                             || #{classes := Cs} <- Snaps, {_, X} <- maps:to_list(Cs)]]),
    Quar = swarm_keeper:quarantined(),
    Drift = case MemStart of null -> null; _ -> (MemEnd - MemStart) / MemStart end,
    Checks = #{no_quarantine => Quar =:= [],
               every_goal_complete => Goals =/= [] andalso lists:all(fun(#{complete := Cp}) -> Cp end, Goals),
               mailboxes_bounded => MaxBox =< 10000,
               memory_stable => Drift =/= null andalso abs(Drift) =< 0.10,
               step_p99_stable => P99(Last) =< 1.5 * P99(First)},
    Proc = case maps:get(procedures, St) of
        false -> #{};
        true -> #{procedures => #{versions => [#{version => V, status => maps:get(status, swarm_procedures:get(<<"station-keeping">>, V)),
                                                 stats => swarm_procedures:stats(<<"station-keeping">>, V)}
                                               || V <- [1, 2]],
                                  lifecycle => lists:reverse(maps:get(lifecycle, St)),
                                  effectiveness => swarm_procedures:effectiveness()}}
    end,
    maps:merge(Proc, #{pass => lists:all(fun(V) -> V end, maps:values(Checks)), checks => Checks,
      satellites => N, managers => maps:get(clusters, Prov) + maps:get(planes, Prov) + maps:get(shells, Prov) + 1,
      wall_minutes => Minutes, steps => length(Steps), simulated_days => Sim / (86400 * ?S),
      step_ms => #{p50 => pct(lists:sort(Steps), 50), p95 => pct(lists:sort(Steps), 95), p99 => P99(Steps),
                   max => lists:max(Steps), p99_first_quarter => P99(First), p99_last_quarter => P99(Last)},
      goals => #{count => length(Goals), complete => length([x || #{complete := true} <- Goals]),
                 round_trip_ms => #{p50 => pct(GoalMs, 50), p99 => pct(GoalMs, 99), max => lists:last(GoalMs)}},
      burns => maps:get(burns, St), owners_killed => maps:get(kills, St), managers_killed => maps:get(mgr_kills, St),
      quarantined => length(Quar), mailbox_max_sampled => MaxBox,
      memory => #{after_first_minute => MemStart, at_end => MemEnd, drift => Drift},
      restarts => lists:sum([swarm_keeper:restarts(K) || K <- lists:seq(0, swarm:partitions() - 1)])}).

%% -- procedures (Phase 2) ----------------------------------------------------------

%% every shell keeps station at its band's middle (satellites start up to ±1 km off)
keep_station() ->
    Now = maps:get(sim_ns, swarm_clock:now()),
    [{ok, _} = swarm_mgr:run_goal(<<"s-", Sh/binary>>, #{goal_id => <<"sk-", Sh/binary>>, deadline_sim_ns => Now + 3000 * ?S,
                                                         payload => #{goal_type => station_keeping, target_alt_km => Mid,
                                                                      tolerance_km => 0.3}}, 600_000)
     || {Sh, Mid} <- [{<<"S1">>, 559.0}, {<<"S2">>, 575.0}, {<<"S3">>, 702.0}, {<<"S4">>, 725.0},
                      {<<"S5">>, 962.0}, {<<"S6">>, 984.0}]],
    true.

%% v2 proposed and shadowed at step 100, a canary on S1 at 1,000, promoted at 2,500
lifecycle(K, #{procedures := true, lifecycle := L} = St) ->
    SK = <<"station-keeping">>,
    Ev = case K of
        100 -> [{propose, swarm_procedures:propose(#{id => SK, version => 2, purpose => <<"gentler burns">>,
                                                     trigger => <<"goal">>, preconditions => [], allowed_actions => [],
                                                     params => #{gain => 0.5, min_burn_s => 60, max_burn_s => 1500},
                                                     evidence => #{min_shadow_decisions => 1000, min_executions => 200,
                                                                   max_failure_rate => 0.3, max_safety_violations => 0}})},
                {shadow, swarm_procedures:shadow(SK, 2)}];
        1000 -> [{canary, swarm_procedures:canary(SK, 2, [<<"S1">>], #{scripted => true})}];
        2500 -> [{promote, swarm_procedures:promote(SK, 2, #{scripted => true})}];
        _ -> []
    end,
    St#{lifecycle := [#{step => K, event => E, result => R} || {E, R} <- Ev] ++ L};
lifecycle(_, St) -> St.

%% JSON-safe: tuples and other terms as text
jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.

pct([], _) -> null;
pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
now_ms() -> erlang:monotonic_time(millisecond).
