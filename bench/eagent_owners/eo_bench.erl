%% eo_bench.erl
%% Real eagent instances as the satellites' owner agents (swarm_eagent), against
%% the same scenario with light owners only (the control).
%%
%% For each population, two runs in one node (eagent's applications running
%% in both, for the same base):
%%   control   eagent_owners off: light owners only
%%   eagent    every satellite and every cluster has a full eagent instance; each
%%             satellite records its readings into eagent after every step
%% Each run: provision; run the clock at 60x real time for WallS seconds of wall
%% time (eagent's monitor checks every minute of wall time); at the start, 1% of
%% the satellites read a low battery. eagent keeps 30 samples per metric
%% (agents metrics_max_samples, set by run.sh): its default, 10,000 per metric
%% for 7 days, is sized for a few devices, not a fleet. Measured: provisioning, memory per satellite, step time,
%% the peak mailbox of eagent's metric intake (one process), eagent's monitor
%% checks, whether eagent's own alerts and analyses found the faulty satellites
%% (and no others), and questions to a sample of eagent agents, answered.
%% The model behind eagent is a fake OpenAI-compatible server in the node
%% (fixed delay): no real model is called.
-module(eo_bench).
-export([main/1, init/2]).

-define(S, 1_000_000_000).

main([Out, WallArg | Pops]) ->
    WallS = list_to_integer(WallArg),
    R = [#{instances => list_to_integer(N),
           control => run(list_to_integer(N), WallS, false),
           eagent => run(list_to_integer(N), WallS, true)} || N <- Pops],
    ok = file:write_file(Out, json:encode(jsonable(#{wall_s_per_run => WallS, populations => R}))),
    io:format("report: ~s~n", [Out]).

run(N, WallS, Eagent) ->
    application:set_env(swarm, eagent_owners, Eagent),
    {ok, _} = application:ensure_all_started(swarm),
    gc(), M0 = erlang:memory(total),
    T0 = now_ms(),
    {ok, Prov} = swarm_provision:run(#{target => N}),
    ProvMs = now_ms() - T0,
    gc(), M1 = erlang:memory(total),
    Ids = lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)]),
    Faulty = [Id || {I, Id} <- lists:enumerate(Ids), I rem 100 =:= 0],
    %% 60x real time: a 30 s step every half second of wall time, the pace eagent's
    %% wall-clock monitor and metric windows are built for (both runs alike)
    {ok, C} = swarm_clock:start_link(#{run_id => <<"eo">>, step_ns => 30 * ?S, mode => accelerated, rate => 60}),
    unlink(C),
    {ok, T} = swarm_clock:step(1),
    _ = T,
    %% a lasting fault: failed battery cells (capacity 200 Wh, below the 400 Wh limit)
    [ok = sat_owner:inject_fault(swarm:whereis(Id), battery) || Id <- Faulty],
    Watch = spawn_link(fun() -> watch(0) end),
    ok = swarm_clock:run(),
    timer:sleep(WallS * 1000),
    ok = swarm_clock:pause(),
    #{stats := #{steps := NSteps, step_us_total := Tot, step_us_max := Max}} = swarm_clock:info(),
    Steps = {NSteps, Tot / max(1, NSteps) / 1000, Max / 1000},
    Watch ! {stop, self()},
    IntakePeak = receive {peak, X} -> X end,
    Ev = case Eagent of
        true -> eagent_evidence(Ids, Faulty);
        false -> #{}
    end,
    gc(),
    R = maps:merge(Ev, #{provision_ms => ProvMs, satellites => maps:get(satellites, Prov),
                         memory_per_satellite_bytes => (M1 - M0) / N,
                         memory_total_end => erlang:memory(total),
                         steps => element(1, Steps), step_ms => #{mean => element(2, Steps), max => element(3, Steps)},
                         lag_behind_real_time => lag(),
                         metric_intake_mailbox_peak => IntakePeak}),
    io:format("== ~p ~s: ~p~n", [N, case Eagent of true -> "eagent"; false -> "control" end, R]),
    swarm_clock:stop(),
    application:stop(swarm),
    %% eagent's own state starts empty for the next run
    [catch device_profiles:delete_profile(Id) || #{<<"id">> := Id} <- catch_list(fun device_profiles:list_profiles/0)],
    [catch device_metrics:delete_device(Id) || Id <- Ids],
    R.

%% did the run keep its 60x pace? simulated time reached against what 60x of the wall time allows
lag() ->
    #{sim_ns := T} = swarm_clock:now(),
    T / 1.0e9.

watch(Peak) ->
    receive {stop, From} -> From ! {peak, Peak}
    after 100 ->
        Q = case whereis(device_metrics) of
            undefined -> 0;
            P -> element(2, erlang:process_info(P, message_queue_len))
        end,
        watch(max(Peak, Q))
    end.

%% eagent's view: its monitor's checks, its alerts and analyses, its agents' answers
eagent_evidence(Ids, Faulty) ->
    Status = eagent_monitor:status(all),
    Checked = length([x || Id <- Ids, #{checked_at := _} <- [maps:get(Id, Status, #{})]]),
    Alerts = eagent_monitor:alerts(#{}),
    Alerted = lists:usort([I || #{instance := I} <- Alerts]),
    BatteryAlerted = lists:usort([I || #{instance := I, metric := <<"battery_wh">>} <- Alerts]),
    Analysed = length([x || #{analysis_status := <<"done">>} <- Alerts]),
    Sample = lists:sublist(Ids, 1, 50),
    Tables = lists:sublist(lists:reverse(lists:sort([{ets:info(Tb, memory) * erlang:system_info(wordsize), Tb}
                                                     || Tb <- ets:all(), is_integer(ets:info(Tb, memory))])), 8),
    Answers = [ask(Id) || Id <- Sample],
    Lat = lists:sort([Ms || {ok, Ms} <- Answers]),
    #{eagent_instances => length(catch_list(fun device_profiles:list_profiles/0)),
      eagent_series => ets:info(device_metrics_series, size), readings_refused_by_eagent => swarm_eagent:rejected(),
      monitor_checked_satellites => Checked,
      faulty => length(Faulty),
      faulty_with_eagent_battery_alert => length([F || F <- Faulty, lists:member(F, BatteryAlerted)]),
      healthy_with_eagent_alert => length([I || I <- Alerted, not lists:member(I, Faulty), binary:match(I, <<"sat-">>) =/= nomatch]),
      alerts => length(Alerts), alerts_analysed => Analysed,
      questions => length(Sample), answered => length(Lat), answer_ms => pcts(Lat),
      largest_ets_tables => [#{table => iolist_to_binary(io_lib:format("~p", [Tb])), bytes => B} || {B, Tb} <- Tables],
      %% why eagent missed a faulty satellite: what its monitor saw, what its store holds
      missed => [#{sat => F, monitor => maps:get(F, Status, none),
                   battery_series => catch device_metrics:summary(F, <<"battery_wh">>, #{window_ms => 120000}),
                   owner => maps:with([alerts, lifecycle, battery_wh], sat_owner:status(swarm:whereis(F)))}
                 || F <- lists:sublist([F || F <- Faulty, not lists:member(F, BatteryAlerted)], 3)]}.

ask(Id) ->
    T0 = now_ms(),
    case catch eagent_chat:chat(Id, <<"What is the battery state of this satellite?">>, #{requester => <<"bench">>}) of
        {ok, _} -> {ok, now_ms() - T0};
        Other -> {error, Other}
    end.

%% the fake model: an OpenAI-compatible answer after SSE_MODEL_DELAY_MS
init(Req0, State) ->
    {ok, _Body, Req1} = cowboy_req:read_body(Req0),
    timer:sleep(list_to_integer(os:getenv("SSE_MODEL_DELAY_MS", "200"))),
    Resp = #{<<"choices">> => [#{<<"index">> => 0, <<"finish_reason">> => <<"stop">>,
                                 <<"message">> => #{<<"role">> => <<"assistant">>,
                                                    <<"content">> => <<"The battery is low; reduce the payload and keep the satellite out of burns until it recovers.">>}}]},
    {ok, cowboy_req:reply(200, #{<<"content-type">> => <<"application/json">>}, json:encode(Resp), Req1), State}.

catch_list(F) -> try F() of L when is_list(L) -> L; _ -> [] catch _:_ -> [] end.
pcts([]) -> #{};
pcts(L) -> #{p50 => pct(L, 50), p95 => pct(L, 95), p99 => pct(L, 99), max => lists:last(L)}.
pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
gc() -> [erlang:garbage_collect(P) || P <- erlang:processes()], ok.
now_ms() -> erlang:monotonic_time(millisecond).
jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.
