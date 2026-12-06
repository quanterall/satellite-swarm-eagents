%% swarm_bench.erl
%% Phase 0, step 2 (specification §21.1): the light satellite owner
%% (apps/swarm, sat_owner) measured as step 1 measured the full eagent
%% instance, plus what only an owner of its own does.
%%
%% After growing to each population:
%%   - start time per owner; memory and processes per owner, after a full GC
%%   - serialized hot state of a sample against max_agent_state_bytes (SAT-011)
%%   - telemetry: one sample to every owner, from one worker per partition,
%%     waited for (telemetry_sync): updates per second, and the peak mailbox
%%   - commands: real burns (60 s prograde) from concurrent clients, each at
%%     the owner's current version, through the Safety Validator and the
%%     store; latency p50/p95/p99/max (§17.3). Then their effect is checked:
%%     after 90 s of clock steps each used exactly T/(Isp g0) * 60 s of
%%     propellant, a repeat is answered as a duplicate, and later steps use
%%     no more (verify_burns/2)
%%   - recovery: owners killed one by one; time until each is found again,
%%     and that no other owner changed (REC-001)
%% Report: one JSON object (written by hand: no JSON library here) to the
%% first plain argument.
-module(swarm_bench).
-export([main/1]).

main([Out | StepArgs]) ->
    Steps = [list_to_integer(S) || S <- StepArgs],
    {ok, _} = application:ensure_all_started(swarm),
    garbage_collect_all(),
    Base = snapshot(),
    {Results, _} = lists:mapfoldl(fun(N, Have) -> step(N, Have, Base) end, 0, Steps),
    Report = #{otp_release => list_to_binary(erlang:system_info(otp_release)),
               schedulers => erlang:system_info(schedulers_online),
               system_architecture => list_to_binary(erlang:system_info(system_architecture)),
               partitions => swarm:partitions(),
               baseline => Base,
               steps => Results},
    ok = file:write_file(Out, json(Report)),
    io:format("~nreport: ~s~n", [Out]).

step(N, Have, Base) ->
    T0 = now_us(),
    ok = start_range(Have + 1, N),
    StartUs = now_us() - T0,
    garbage_collect_all(),
    After = snapshot(),
    Hot = [byte_size(sat_owner:hot_state(swarm:whereis(id(I)))) || I <- sample(N, 1000)],
    Tel = telemetry_round(N),
    Cmd = commands(N, min(N, 20000), 64),
    Verified = verify_burns(N, min(N, 20000)),
    Rec = recovery(N, 20),            %% while the clock still runs: restored owners catch up with it
    swarm_clock:stop(),
    R = #{instances => N,
          start_us_per_owner => StartUs / max(1, N - Have),
          per_owner_bytes => per(Base, After, N),
          hot_state_bytes => #{avg => lists:sum(Hot) / length(Hot), max => lists:max(Hot), cap => 8192},
          telemetry_round => Tel,
          commands => Cmd,
          burns_verified => Verified,
          recovery => Rec,
          memory_total => erlang:memory(total)},
    io:format("~n== ~p owners: ~p~n", [N, R]),
    {R, N}.

%% -- population -------------------------------------------------------------------

id(I) -> iolist_to_binary(io_lib:format("sat-~7..0B", [I])).

spec(I) ->
    A = 6.9e6 + (I rem 400) * 1000.0,
    #{id => id(I), shell => <<"S", (integer_to_binary(I rem 6 + 1))/binary>>,
      plane => I rem 72, cluster => I div 10, sim_ns => 0,
      pos_m => {A, 0.0, 0.0}, vel_mps => {0.0, 7585.0, 0.0},
      mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}.

start_range(From, To) when From > To -> ok;
start_range(From, To) ->
    {ok, _} = swarm:start_sat(spec(From)),
    start_range(From + 1, To).

sample(N, K) when N =< K -> lists:seq(1, N);
sample(N, K) -> [1 + (I * (N div K)) rem N || I <- lists:seq(0, K - 1)].

%% -- telemetry: every owner once, one worker per partition ---------------------------

telemetry_round(N) ->
    P = swarm:partitions(),
    Groups = maps:groups_from_list(fun(I) -> swarm:partition(id(I)) end, lists:seq(1, N)),
    Sim = 30_000_000_000,
    Watch = spawn_link(fun() -> watch_mailboxes(0) end),
    T0 = now_us(),
    Self = self(),
    [spawn_link(fun() ->
         [ok = sat_owner:telemetry_sync(swarm:whereis(id(I)), #{sim_ns => Sim, battery_wh => 2900.0})
          || I <- Is],
         Self ! done
     end) || {_, Is} <- maps:to_list(Groups)],
    [receive done -> ok end || _ <- maps:keys(Groups)],
    Us = now_us() - T0,
    Watch ! {stop, self()},
    Peak = receive {peak, X} -> X end,
    #{workers => min(P, map_size(Groups)), round_ms => Us / 1000, updates_per_s => N / (Us / 1.0e6),
      peak_owner_mailbox => Peak}.

watch_mailboxes(Peak) ->
    receive {stop, From} -> From ! {peak, Peak}
    after 50 ->
        Ids = [swarm:whereis(id(I)) || I <- lists:seq(1, min(swarm:count(), 200))],
        M = lists:max([0 | [L || P <- Ids, is_pid(P), {message_queue_len, L} <- [erlang:process_info(P, message_queue_len)]]]),
        watch_mailboxes(max(Peak, M))
    end.

%% -- commands: latency from concurrent clients ------------------------------------------

commands(N, K, Clients) ->
    Ids = sample(N, K),
    Chunks = chunks(Ids, Clients),
    Self = self(),
    T0 = now_us(),
    [spawn_link(fun() -> Self ! {lat, [one_command(I) || I <- Chunk]} end) || Chunk <- Chunks],
    Res = lists:append([receive {lat, L} -> L end || _ <- Chunks]),
    Us = now_us() - T0,
    Lat = lists:sort([L || {L, _} <- Res]),
    Statuses = lists:foldl(fun({_, S}, M) -> M#{S => maps:get(S, M, 0) + 1} end, #{}, Res),
    #{commands => length(Res), clients => length(Chunks), per_s => length(Res) / (Us / 1.0e6),
      latency_us => #{p50 => pct(Lat, 50), p95 => pct(Lat, 95), p99 => pct(Lat, 99), max => lists:last(Lat)},
      outcomes => Statuses}.

%% A real burn: 60 s prograde, through the owner's checks, the Safety
%% Validator and the store. Its effect is checked afterwards (verify_burns/2).
one_command(I) ->
    Pid = swarm:whereis(id(I)),
    #{state_version := V, sim_ns := Now} = sat_owner:status(Pid),
    Env = burn_env(I, V, Now, step_tag()),
    T0 = now_us(),
    {Status, _} = sat_owner:command(Pid, Env),
    Lat = now_us() - T0,
    #{active_burn := #{direction := prograde}} = sat_owner:physics_state(Pid),
    {Lat, Status}.

%% the population being measured, so each step's burns have keys of their own
step_tag() -> integer_to_binary(swarm:count()).

burn_env(I, V, Now, Tag) ->
    Key = <<"bench-burn-", Tag/binary, "-", (integer_to_binary(I))/binary>>,
    #{command_id => Key, idempotency_key => Key, type => burn, expected_state_version => V,
      source_epoch => 0, deadline_sim_ns => Now + 600_000_000_000,
      payload => #{direction => prograde, duration_s => 60}}.

%% The burns had their physical effect, once: after 90 s of clock steps each
%% commanded satellite used exactly T/(Isp g0) * 60 s of propellant; the same
%% command again is a duplicate; and two more steps use nothing more.
verify_burns(N, K) ->
    Ids = sample(N, K),
    #{thrust_n := T, isp_s := Isp} = swarm_limits:get(),
    Use = T / (Isp * 9.80665) * 60,
    Prop = fun(I) -> maps:get(propellant_kg, sat_owner:physics_state(swarm:whereis(id(I)))) end,
    Before = [Prop(I) || I <- Ids],
    %% a clock starting where the owners are (an earlier population's steps moved them on)
    Start = lists:max([maps:get(sim_ns, sat_owner:status(swarm:whereis(id(I)))) || I <- Ids]),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"bench-verify">>, step_ns => 30_000_000_000, start_ns => Start}),
    unlink(C),
    {ok, _} = swarm_clock:step(3),
    After = [Prop(I) || I <- Ids],
    Burned = length([x || {B, A} <- lists:zip(Before, After), abs((B - A) - Use) < 1.0e-9]),
    Tag = step_tag(),
    Dups = length([x || I <- Ids, {duplicate, _} <- [sat_owner:command(swarm:whereis(id(I)), burn_env(I, 0, 0, Tag))]]),
    {ok, _} = swarm_clock:step(2),
    Again = [maps:get(propellant_kg, sat_owner:physics_state(swarm:whereis(id(I)))) || I <- Ids],
    #{commanded => length(Ids), burned_exactly_once => Burned, repeated_answered_duplicate => Dups,
      no_second_effect => length([x || {A, B} <- lists:zip(After, Again), A == B]),
      propellant_per_burn_kg => Use}.

%% -- recovery: kill owners, time until found again ----------------------------------------

recovery(N, K) ->
    Others = [{id(I), swarm:whereis(id(I))} || I <- sample(N, 500)],
    Victims = [id(I) || I <- sample(N, K)],
    Times = [kill_and_wait(Id) || Id <- Victims],
    Changed = [Id || {Id, Pid} <- Others, not lists:member(Id, Victims), swarm:whereis(Id) =/= Pid],
    Sorted = lists:sort(Times),
    #{killed => K, restart_us => #{p50 => pct(Sorted, 50), max => lists:last(Sorted)},
      unrelated_owners_changed => length(Changed), population_after => swarm:count()}.

kill_and_wait(Id) ->
    Pid = swarm:whereis(Id),
    T0 = now_us(),
    exit(Pid, kill),
    wait_new(Id, Pid),
    now_us() - T0.

wait_new(Id, Old) ->
    case swarm:whereis(Id) of
        P when is_pid(P), P =/= Old -> ok;
        _ -> erlang:yield(), wait_new(Id, Old)
    end.

%% -- helpers ---------------------------------------------------------------------------

snapshot() ->
    M = maps:from_list(erlang:memory()),
    #{memory => maps:with([total, processes, ets, binary], M),
      process_count => erlang:system_info(process_count)}.

per(#{memory := B, process_count := BP}, #{memory := A, process_count := AP}, N) ->
    D = fun(K) -> (maps:get(K, A) - maps:get(K, B)) / N end,
    #{total => D(total), processes => D(processes), ets => D(ets), binary => D(binary),
      process_count => (AP - BP) / N}.

pct([], _) -> null;
pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).

chunks(L, K) ->
    Size = max(1, (length(L) + K - 1) div K),
    chunks_(L, Size).
chunks_([], _) -> [];
chunks_(L, S) when length(L) =< S -> [L];
chunks_(L, S) -> {A, B} = lists:split(S, L), [A | chunks_(B, S)].

now_us() -> erlang:monotonic_time(microsecond).

garbage_collect_all() -> [erlang:garbage_collect(P) || P <- erlang:processes()], ok.

%% A small JSON writer: maps, lists, numbers, atoms, binaries.
json(M) when is_map(M) ->
    ["{", lists:join(",", [[json(to_bin(K)), ":", json(V)] || {K, V} <- lists:sort(maps:to_list(M))]), "}"];
json(L) when is_list(L) -> ["[", lists:join(",", [json(X) || X <- L]), "]"];
json(null) -> "null";
json(true) -> "true";
json(false) -> "false";
json(A) when is_atom(A) -> json(atom_to_binary(A));
json(B) when is_binary(B) -> [$", B, $"];
json(I) when is_integer(I) -> integer_to_list(I);
json(F) when is_float(F) -> float_to_list(F, [short]).

to_bin(A) when is_atom(A) -> atom_to_binary(A);
to_bin(B) when is_binary(B) -> B.
