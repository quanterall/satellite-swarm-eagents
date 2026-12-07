%% eo_ops.erl
%% Real eagent owners at work, not only started (bench/eagent_owners measured
%% starting and watching). One run per population, all with the simulation
%% running at 60x real time throughout:
%%
%%  1. provision: every satellite and cluster gets an eagent instance; a
%%     satellite's profile has its metrics and limits, its own HTTP API
%%     (eo_sat_api) with write access, an owner ("operator") and a dependency
%%     on its cluster's instance
%%  2. 1% of the satellites get failed battery cells (a lasting fault)
%%  3. eagent's monitor finds them: wait until it has opened its alerts
%%  4. dispatch: for every satellite eagent alerted on, and as a control for as
%%     many healthy ones, its eagent agent is asked to handle it. The agent
%%     (eagent's pipeline, tool rounds; the model a scripted stand-in, eo_model)
%%     reads the battery from eagent's metric store, asks its cluster's eagent
%%     (ask_owner) and, if the battery is below its limit, sends safe_hold to
%%     the satellite's API: eagent holds that write for the owner's approval
%%  5. approve: a scripted operator approves every pending write (eagent's
%%     approvals); eagent then makes the call and the satellite decides
%%  6. check the satellites: in safe hold exactly the faulty ones
%%  7. questions: Q satellites' agents are asked for the battery; the answer
%%     (read through eagent's metric tool) is compared with the satellite's
%%     own value
%% Measured throughout: step time, memory, model calls by kind, API calls,
%% times of every phase and of every agent run.
-module(eo_ops).
-export([main/1]).

-define(S, 1_000_000_000).
-define(PAR, 64).                       %% agent runs at once

main([Out, QArg | Pops]) ->
    Q = list_to_integer(QArg),
    R = [run(list_to_integer(N), Q) || N <- Pops],
    ok = file:write_file(Out, json:encode(jsonable(#{model_delay_ms => list_to_integer(os:getenv("SSE_MODEL_DELAY_MS", "200")),
                                                     model_max_concurrent => list_to_integer(os:getenv("MODEL_MAX_CONCURRENT", "8")),
                                                     model => list_to_binary(os:getenv("SSE_MODEL", "stand-in")),
                                                     agent_runs_at_once => list_to_integer(os:getenv("SSE_EO_PAR", "64")),
                                                     llm_model => list_to_binary(os:getenv("LLM_MODEL", "")),
                                                     populations => R}))),
    io:format("report: ~s~n", [Out]).

run(N, Q) ->
    application:set_env(swarm, eagent_owners, true),
    application:set_env(swarm, eagent_device_api, <<"http://127.0.0.1:18492/sats">>),
    {ok, _} = application:ensure_all_started(swarm),
    reset_counters(),
    catch ets:delete(eo_traces),
    ets:new(eo_traces, [named_table, public, set]),
    gc(), M0 = erlang:memory(total),
    T0 = now_ms(),
    {ok, _} = swarm_provision:run(#{target => N}),
    ProvMs = now_ms() - T0,
    Ids = lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)]),
    Faulty = [Id || {I, Id} <- lists:enumerate(Ids), I rem 100 =:= 0],
    Healthy = [Id || {I, Id} <- lists:enumerate(Ids), I rem 100 =:= 50],
    {ok, C} = swarm_clock:start_link(#{run_id => <<"eo-ops">>, step_ns => 30 * ?S, mode => accelerated, rate => 60}),
    unlink(C),
    {ok, _} = swarm_clock:step(1),
    [ok = sat_owner:inject_fault(swarm:whereis(Id), battery) || Id <- Faulty],
    ok = swarm_clock:run(),
    %% 3. eagent's monitor
    T3 = now_ms(),
    Alerted = wait_alerts(Faulty, T3 + 180_000),
    DetectMs = now_ms() - T3,
    %% 4. dispatch: alerted satellites, and the healthy control
    T4 = now_ms(),
    Busy = spawn_link(fun() -> busy(#{}) end),
    Runs = pmap(fun(Id) -> {Id, agent(Id, <<"ALERT sat=", Id/binary, " cluster=", (cluster(Id))/binary,
                                              ": its battery_wh is below its limit. Check it, ask your cluster's owner, and act on the satellite if needed.">>)} end,
                Alerted ++ Healthy),
    DispatchMs = now_ms() - T4,
    Busy ! {stop, self()},
    BusyDuringDispatch = receive {busy, BD} -> BD end,
    %% 5. approve
    T5 = now_ms(),
    Pending = [A || A <- eagent_approvals:list(#{status => pending}), maps:get(kind, A) =:= <<"write">>],
    Decided = pmap(fun(A) -> catch eagent_approvals:decide(maps:get(id, A), approve, <<"bench-operator">>, <<"scripted approval">>) end, Pending),
    ApproveMs = now_ms() - T5,
    timer:sleep(1500),                  %% a step or two for the commands to show
    %% 6. the satellites
    Held = [Id || Id <- Ids, maps:get(lifecycle, sat_owner:status(swarm:whereis(Id))) =:= safe_hold],
    Executed = [A || A <- eagent_approvals:list(#{status => all}), maps:get(kind, A) =:= <<"write">>],
    %% 7. questions
    Sample = lists:sublist(lists:append([[A, B] || {A, B} <- lists:zip(Ids, lists:reverse(Ids))]), Q),
    T7 = now_ms(),
    Hot = spawn_link(fun() -> hot(#{}) end),
    %% the answer is checked against the satellite's battery before and after its run
    Answers = pmap(fun(Id) ->
                       B0 = maps:get(battery_wh, sat_owner:status(swarm:whereis(Id))),
                       Since = erlang:system_time(millisecond) - 2000,
                       A = agent(Id, <<"QUESTION sat=", Id/binary, ": what is its battery energy now?">>),
                       %% the battery values the satellite recorded into eagent during the run
                       Recorded = case catch device_metrics:recent(Id, <<"battery_wh">>, #{since => Since}) of
                           L when is_list(L) -> [V || #{value := V} <- L] ++ [V || {_, V} <- L, is_number(V)];
                           _ -> []
                       end,
                       {Id, A, {B0, maps:get(battery_wh, sat_owner:status(swarm:whereis(Id))), Recorded, get(last_trace)}}
                   end, lists:usort(Sample)),
    QuestionMs = now_ms() - T7,
    Hot ! {stop, self()},
    HotQueues = receive {hot, HQ} -> HQ end,
    ok = swarm_clock:pause(),
    #{stats := #{steps := NSteps, step_us_total := Tot, step_us_max := Max}} = swarm_clock:info(),
    #{sim_ns := SimNs} = swarm_clock:now(),
    gc(),
    R = #{satellites => N, eagent_instances => length(catch_list(fun device_profiles:list_profiles/0)),
          provision_ms => ProvMs, memory_total_end => erlang:memory(total), memory_growth => erlang:memory(total) - M0,
          simulated_s => SimNs / 1.0e9, steps => NSteps, step_ms => #{mean => Tot / max(1, NSteps) / 1000, max => Max / 1000},
          faulty => length(Faulty), healthy_control => length(Healthy),
          monitor => #{alerted_faulty => length([F || F <- Faulty, lists:member(F, Alerted)]),
                       alerted_others => length(Alerted -- Faulty), detect_ms => DetectMs},
          dispatch => #{runs => length(Runs), ms => DispatchMs, run_ms => pcts([Ms || {_, {ok, Ms, _}} <- Runs]),
                        errors => [#{sat => Id, error => E} || {Id, {error, E}} <- Runs],
                        runs_detail => [maps:merge(#{sat => Id, faulty => lists:member(Id, Faulty)}, D)
                                        || {{Id, <<"ALERT sa">>}, D} <- ets:tab2list(eo_traces)],
                        sample_answers => [#{sat => Id, answer => A} || {Id, {ok, _, A}} <- lists:sublist(Runs, 2)
                                                                       ++ lists:sublist(lists:reverse(Runs), 1)]},
          eagent_processes_during_dispatch => BusyDuringDispatch,
          approvals => #{pending_writes => length(Pending), ms => ApproveMs,
                         for_faulty => length([A || A <- Pending, lists:member(maps:get(instance, A), Faulty)]),
                         for_healthy => length([A || A <- Pending, not lists:member(maps:get(instance, A), Faulty)]),
                         decided_ok => length([x || {ok, _} <- Decided]),
                         status => count_by(fun(A) -> maps:get(status, A) end, Executed),
                         sample => lists:sublist([maps:with([instance, status, result], A) || A <- Executed], 2)},
          satellites_in_safe_hold => #{faulty => length([F || F <- Faulty, lists:member(F, Held)]),
                                       others => length(Held -- Faulty)},
          questions => #{asked => length(Answers), ms => QuestionMs,
                         answered => length([x || {_, {ok, _, _}, _} <- Answers]),
                         run_ms => pcts([Ms || {_, {ok, Ms, _}, _} <- Answers]),
                         equal_to_a_recorded_reading => length([x || {_, {ok, _, A}, B} <- Answers, recorded(A, B)]),
                         in_satellite_range => length([x || {_, {ok, _, A}, B} <- Answers, close(A, B)]),
                         sample => [#{sat => Id, answer => A, satellite_battery_wh_before_after => {B0, B1},
                                      recorded => length(Rec), eagent_trace => Tr}
                                    || {Id, {ok, _, A}, {B0, B1, Rec, Tr}} <- lists:sublist(Answers, 2)],
                         longest_queues => HotQueues,
                         %% every answer that is not a recorded reading: why
                         mismatches => [#{sat => Id, answer => A, satellite_battery_wh_before_after => {B0, B1},
                                          recorded => lists:sublist(Rec, max(1, length(Rec) - 5), 6),
                                          eagent => maps:with([path, procedure, duration_ms], case Tr of undefined -> #{}; _ -> Tr end)}
                                        || {Id, {ok, _, A}, {B0, B1, Rec, Tr} = B} <- Answers, not recorded(A, B)]},
          model_calls_in_flight_max => atomics:get(persistent_term:get(eo_model_inflight), 2),
          model_calls => maps:from_list([{K, counters:get(persistent_term:get(eo_model_calls), I)} || {I, K} <- lists:enumerate(eo_model:kinds())]),
          satellite_api_calls => #{ok => counters:get(persistent_term:get(eo_api_calls), 1),
                                   refused => counters:get(persistent_term:get(eo_api_calls), 2)},
          readings_refused_by_eagent => swarm_eagent:rejected()},
    io:format("== ~p: ~p~n", [N, R]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

agent(Id, Msg) ->
    T0 = now_ms(),
    case catch eagent_chat:chat(Id, Msg, #{requester => <<"bench-dispatcher">>}) of
        {ok, A} ->
            _ = is_map(A) andalso put(last_trace, maps:with([phase_trace, path, escalated, duration_ms, learning, procedure], A)),
            Ms = now_ms() - T0,
            ets:insert(eo_traces, {{Id, binary:part(Msg, 0, min(8, byte_size(Msg)))},
                                   #{ms => Ms, answer => answer(A), tools => tools(A)}}),
            {ok, Ms, answer(A)};
        Other -> {error, Other}
    end.

%% the tools the agent called, from eagent's trace
tools(#{phase_trace := Ph}) ->
    [T || #{phase := E, data := #{steps := Steps}} <- Ph, E =:= execute orelse E =:= <<"execute">>,
          #{tool := T} <- Steps];
tools(_) -> [].

answer(B) when is_binary(B) -> B;
answer(#{} = M) ->
    case [V || K <- [reply, answer, message, response, <<"answer">>, <<"message">>], is_binary(V = maps:get(K, M, undefined))] of
        [V | _] -> V;
        [] -> iolist_to_binary(io_lib:format("~0p", [maps:keys(M)]))
    end;
answer(X) -> iolist_to_binary(io_lib:format("~0p", [X])).

%% the answer lies between the satellite's battery before and after the run (5 Wh slack)
recorded(A, {_, _, Rec, _}) ->
    lists:any(fun(X) -> lists:any(fun(V) -> abs(V - X) =< 1.0 end, Rec) end, numbers(A)).

%% the numbers in an answer (a real model writes 3,470 or 3470.0 or 3470)

numbers(A) ->
    %% with an exponent: the stand-in writes 2700.0 as 2.7e3
    {match, Ns} = case re:run(binary:replace(A, <<",">>, <<>>, [global]), <<"-?[0-9]+(?:\\.[0-9]+)?(?:[eE][-+]?[0-9]+)?">>,
                              [global, {capture, all, binary}]) of
        nomatch -> {match, []};
        M -> M
    end,
    [float(binary_to_number(N)) || [N] <- Ns].

binary_to_number(N) ->
    try binary_to_float(N)
    catch _:_ ->
        try binary_to_integer(N)
        catch _:_ ->
            %% 2.7e3, 27e2: Erlang needs a fraction before the exponent
            [M, E] = binary:split(string:lowercase(N), <<"e">>),
            Mf = case binary:match(M, <<".">>) of nomatch -> <<M/binary, ".0">>; _ -> M end,
            binary_to_float(<<Mf/binary, "e", E/binary>>)
        end
    end.

close(A, {B0, B1, _, _}) ->
    lists:any(fun(X) -> X >= min(B0, B1) - 5 andalso X =< max(B0, B1) + 5 end, numbers(A)).

%% eagent's shared processes during the dispatch, every 100 ms: the longest
%% queue, and what each was doing (counts of its current function)
busy(Acc) ->
    receive {stop, From} -> From ! {busy, Acc}
    after 100 ->
        A = lists:foldl(fun(Name, M) ->
            case whereis(Name) of
                undefined -> M;
                P ->
                    case erlang:process_info(P, [message_queue_len, current_function]) of
                        [{message_queue_len, Q}, {current_function, {Mo, F, Ar}}] ->
                            K = atom_to_binary(Name),
                            Old = maps:get(K, M, #{max_queue => 0, doing => #{}}),
                            Fn = iolist_to_binary(io_lib:format("~p:~p/~p", [Mo, F, Ar])),
                            M#{K => #{max_queue => max(Q, maps:get(max_queue, Old)),
                                      doing => maps:update_with(Fn, fun(C) -> C + 1 end, 1, maps:get(doing, Old))}};
                        _ -> M
                    end
            end end, Acc, [agent_tools, device_profiles, device_metrics, eagent_owners, eagent_approvals,
                           eagent_monitor, openai_chat, agent_supervisor, learn_profile_runner]),
        busy(A)
    end.

%% the longest message queues seen (by registered name or initial call), every 250 ms
hot(Max) ->
    receive {stop, From} ->
        From ! {hot, lists:sublist(lists:reverse(lists:keysort(2, maps:to_list(Max))), 8)}
    after 250 ->
        M = lists:foldl(fun(P, Acc) ->
            case erlang:process_info(P, [message_queue_len, registered_name, initial_call]) of
                [{message_queue_len, Q}, {registered_name, R}, {initial_call, I}] when Q > 5 ->
                    K = iolist_to_binary(io_lib:format("~p", [case R of [] -> I; _ -> R end])),
                    maps:update_with(K, fun(Old) -> max(Old, Q) end, Q, Acc);
                _ -> Acc
            end end, Max, erlang:processes()),
        hot(M)
    end.

cluster(Id) -> maps:get(cluster_mgr, sat_owner:status(swarm:whereis(Id))).

wait_alerts(Faulty, Deadline) ->
    Alerted = lists:usort([I || #{instance := I, metric := <<"battery_wh">>} <- eagent_monitor:alerts(#{})]),
    case length([F || F <- Faulty, lists:member(F, Alerted)]) =:= length(Faulty) orelse now_ms() > Deadline of
        true -> Alerted;
        false -> timer:sleep(2000), wait_alerts(Faulty, Deadline)
    end.

reset_counters() ->
    persistent_term:put(eo_model_calls, counters:new(length(eo_model:kinds()), [write_concurrency])),
    persistent_term:put(eo_api_calls, counters:new(2, [write_concurrency])),
    persistent_term:put(eo_model_inflight, atomics:new(2, [{signed, true}])).

%% at most ?PAR at once (SSE_EO_PAR overrides: with a real model and few model
%% slots, more runs at once only wait for the model, past eagent's run timeout)
pmap(F, L) ->
    Par = list_to_integer(os:getenv("SSE_EO_PAR", integer_to_list(?PAR))),
    Self = self(),
    lists:append([begin
        Refs = [begin R = make_ref(), spawn(fun() -> Self ! {R, catch F(X)} end), R end || X <- Chunk],
        [receive {R, V} -> V after 600_000 -> timeout end || R <- Refs]
    end || Chunk <- chunks(L, Par)]).

chunks([], _) -> [];
chunks(L, N) when length(L) =< N -> [L];
chunks(L, N) -> {A, B} = lists:split(N, L), [A | chunks(B, N)].

count_by(F, L) -> lists:foldl(fun(X, M) -> maps:update_with(F(X), fun(C) -> C + 1 end, 1, M) end, #{}, L).
catch_list(F) -> try F() of L when is_list(L) -> L; _ -> [] catch _:_ -> [] end.
pcts([]) -> #{};
pcts(L0) -> L = lists:sort(L0), #{p50 => pct(L, 50), p95 => pct(L, 95), max => lists:last(L)}.
pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
gc() -> [erlang:garbage_collect(P) || P <- erlang:processes()], ok.
now_ms() -> erlang:monotonic_time(millisecond).
jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) when is_pid(X); is_reference(X); is_function(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.
