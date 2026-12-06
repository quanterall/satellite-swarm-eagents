%% sse_baseline.erl
%% Phase 0, step 1 (specification §21.1): what a full eagent instance costs
%% as released. Runs inside a fresh eagent node (see run.sh), grows it to
%% each population in Steps, and measures after each step:
%%   - memory: total, processes, ETS, binary, atoms (erlang:memory/0)
%%   - processes and ETS tables, and the largest mailboxes
%%   - disk used by the instances' profiles
%%   - the profile store: time to create the instances, and one full scan
%%     list + get of every instance, which the monitor does every 30 s
%%   - the monitor over a window: peak process count, peak mailboxes of
%%     device_profiles and eagent_monitor, scheduler utilization
%%   - agent processes: memory of a sample of started agents
%% Every instance gets the same satellite-like profile: six ranged metrics,
%% one sample each (in range, so no alert and no model call), monitor every
%% minute with analysis off. No model is reachable: this measures eagent's
%% own cost, not a model's.
%% The report is one JSON object written to the file given as the first
%% plain argument.
-module(sse_baseline).
-export([main/1]).

-define(METRICS, [{<<"altitude_km">>, 540, 570}, {<<"propellant_kg">>, 5, 50},
                  {<<"battery_wh">>, 500, 5000}, {<<"panel_temp_k">>, 200, 360},
                  {<<"bus_power_w">>, 100, 4000}, {<<"thrust_mn">>, 0, 80}]).

main([Out | StepArgs]) ->
    Steps = [list_to_integer(S) || S <- StepArgs],
    Window = list_to_integer(os:getenv("SSE_WINDOW_S", "75")) * 1000,
    AgentSample = list_to_integer(os:getenv("SSE_AGENT_SAMPLE", "50")),
    timer:sleep(5000),                       % let the apps settle
    garbage_collect_all(),
    Base = snapshot(),
    {Results, _} = lists:mapfoldl(
        fun(N, Have) ->
            T0 = erlang:monotonic_time(millisecond),
            ok = create(Have + 1, N),
            CreateMs = erlang:monotonic_time(millisecond) - T0,
            ok = samples(Have + 1, N),
            garbage_collect_all(),
            After = snapshot(),
            Scan = scan_ms(),
            Mon = watch(Window),
            R = #{instances => N,
                  created_now => N - Have,
                  create_ms => CreateMs,
                  create_ms_per_instance => CreateMs / max(1, N - Have),
                  after_create => After,
                  per_instance_bytes => per_instance(Base, After, N),
                  profiles_disk_bytes => dir_bytes(device_profiles:profiles_dir()),
                  profile_scan_ms => Scan,
                  monitor_window => Mon},
            io:format("~n== ~p instances: ~p~n", [N, maps:without([after_create], R)]),
            {R, N}
        end, 0, Steps),
    Agents = agents(AgentSample),
    Report = #{eagent_commit => list_to_binary(os:getenv("SSE_EAGENT_COMMIT", "unknown")),
               otp_release => list_to_binary(erlang:system_info(otp_release)),
               schedulers => erlang:system_info(schedulers_online),
               system_architecture => list_to_binary(erlang:system_info(system_architecture)),
               window_ms => Window,
               erl_args => list_to_binary(os:getenv("SSE_ERL_ARGS", "")),
               baseline => Base,
               steps => Results,
               agent_processes => Agents},
    ok = file:write_file(Out, jsx:encode(Report, [{space, 1}, {indent, 2}])),
    io:format("~nreport: ~s~n", [Out]).

%% -- the instances ------------------------------------------------------------

id(I) -> iolist_to_binary(io_lib:format("sat-~7..0B", [I])).

profile(I) ->
    Id = id(I),
    #{<<"id">> => Id,
      <<"name">> => <<"Satellite ", Id/binary>>,
      <<"kind">> => <<"device">>,
      <<"tools">> => [<<"device_metrics">>],
      <<"metrics">> => [#{<<"name">> => M, <<"min">> => Lo, <<"max">> => Hi} || {M, Lo, Hi} <- ?METRICS],
      <<"monitor">> => #{<<"every_minutes">> => 1, <<"window_minutes">> => 2,
                         <<"cooldown_minutes">> => 1, <<"analyze">> => false},
      <<"instructions">> => <<"You are the owner agent of simulated satellite ", Id/binary,
                              ". Read its metrics with device_metrics before answering.">>}.

create(From, To) when From > To -> ok;
create(From, To) ->
    {ok, _} = device_profiles:put_profile(profile(From)),
    create(From + 1, To).

samples(From, To) when From > To -> ok;
samples(From, To) ->
    Now = erlang:system_time(millisecond),
    Vals = maps:from_list([{M, (Lo + Hi) / 2} || {M, Lo, Hi} <- ?METRICS]),
    _ = device_metrics:record(id(From), Vals, Now),
    samples(From + 1, To).

%% -- measurements -------------------------------------------------------------

snapshot() ->
    M = maps:from_list(erlang:memory()),
    #{memory => maps:with([total, processes, ets, binary, atom, code, system], M),
      process_count => erlang:system_info(process_count),
      ets_tables => length(ets:all()),
      top_mailboxes => top_mailboxes(5)}.

per_instance(#{memory := B, process_count := BP}, #{memory := A, process_count := AP}, N) ->
    D = fun(K) -> (maps:get(K, A) - maps:get(K, B)) / N end,
    #{total => D(total), processes => D(processes), ets => D(ets), binary => D(binary),
      process_count => (AP - BP) / N}.

top_mailboxes(K) ->
    L = [{Len, name(P)} || P <- erlang:processes(),
                           {message_queue_len, Len} <- [erlang:process_info(P, message_queue_len)],
                           Len > 0],
    [#{process => Nm, messages => Len} || {Len, Nm} <- lists:sublist(lists:reverse(lists:sort(L)), K)].

name(P) ->
    case erlang:process_info(P, registered_name) of
        {registered_name, N} when is_atom(N) -> atom_to_binary(N);
        _ -> list_to_binary(pid_to_list(P))
    end.

%% What eagent_monitor does on each tick: list every instance, then fetch each.
scan_ms() ->
    T0 = erlang:monotonic_time(microsecond),
    Ids = [Id || #{<<"id">> := Id} <- device_profiles:list_profiles()],
    _ = [device_profiles:get_profile(Id) || Id <- Ids],
    (erlang:monotonic_time(microsecond) - T0) / 1000.

%% Watch the node for Ms: sample every 250 ms.
watch(Ms) ->
    erlang:system_flag(scheduler_wall_time, true),
    S0 = lists:sort(erlang:statistics(scheduler_wall_time)),
    Start = erlang:system_time(millisecond),
    End = erlang:monotonic_time(millisecond) + Ms,
    Peak = watch_loop(End, #{process_count => 0, device_profiles_queue => 0, eagent_monitor_queue => 0}),
    S1 = lists:sort(erlang:statistics(scheduler_wall_time)),
    Util = [(A1 - A0) / max(1, T1 - T0) || {{I, A0, T0}, {I, A1, T1}} <- lists:zip(S0, S1)],
    Checked = [C - Start || {_, #{checked_at := C}} <- maps:to_list(monitor_status()), C >= Start],
    Peak#{monitor_checks_in_window => length(Checked),
          monitor_last_check_after_ms => lists:max([0 | Checked]),
          scheduler_utilization_avg => lists:sum(Util) / max(1, length(Util)),
          scheduler_utilization_max => lists:max([0 | Util]),
          memory_total_end => erlang:memory(total)}.

watch_loop(End, Acc) ->
    case erlang:monotonic_time(millisecond) >= End of
        true -> Acc;
        false ->
            Q = fun(Name) -> case whereis(Name) of
                                 undefined -> 0;
                                 P -> element(2, erlang:process_info(P, message_queue_len))
                             end end,
            Acc1 = #{process_count => max(maps:get(process_count, Acc), erlang:system_info(process_count)),
                     device_profiles_queue => max(maps:get(device_profiles_queue, Acc), Q(device_profiles)),
                     eagent_monitor_queue => max(maps:get(eagent_monitor_queue, Acc), Q(eagent_monitor))},
            timer:sleep(250),
            watch_loop(End, Acc1)
    end.

monitor_status() ->
    case catch gen_server:call(eagent_monitor, {status, all}, 60_000) of
        M when is_map(M) -> M;
        {ok, M} when is_map(M) -> M;
        L when is_list(L) -> maps:from_list([{I, V} || {I, V} <- L]);
        _ -> #{}
    end.

%% Start agents for a sample of instances: their process memory and start time.
agents(K) ->
    Ids = [id(I) || I <- lists:seq(1, K)],
    P0 = erlang:system_info(process_count),
    M0 = erlang:memory(processes),
    T0 = erlang:monotonic_time(millisecond),
    Started = [R || Id <- Ids, R <- [catch device_profiles:start_agent(Id)]],
    Ms = erlang:monotonic_time(millisecond) - T0,
    Pids = [P || {ok, #{pid := P}} <- Started],
    garbage_collect_all(),
    Mem = [M || P <- Pids, {memory, M} <- [erlang:process_info(P, memory)]],
    #{requested => K,
      started => length(Pids),
      failures => [iolist_to_binary(io_lib:format("~0p", [R])) || R <- lists:sublist([R || R <- Started, not is_tuple(R) orelse element(1, R) =/= ok], 3)],
      start_ms_total => Ms,
      agent_process_bytes_avg => case Mem of [] -> null; _ -> lists:sum(Mem) / length(Mem) end,
      agent_process_bytes_max => case Mem of [] -> null; _ -> lists:max(Mem) end,
      processes_added_per_agent => (erlang:system_info(process_count) - P0) / max(1, length(Pids)),
      memory_processes_added_per_agent => (erlang:memory(processes) - M0) / max(1, length(Pids))}.

garbage_collect_all() ->
    [erlang:garbage_collect(P) || P <- erlang:processes()],
    ok.

dir_bytes(Dir) ->
    case file:list_dir(Dir) of
        {ok, Fs} -> lists:sum([filelib:file_size(filename:join(Dir, F)) || F <- Fs]);
        _ -> 0
    end.
