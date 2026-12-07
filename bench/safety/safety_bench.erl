%% safety_bench.erl
%% Phase 0, step 5: the Safety Validator under load (specification §12, SAFE-007).
%% For each population, provisioned with its managers and an audit log:
%%   - burst 10%: a tenth of the satellites command a burn at once, from 64 clients
%%   - burst 100%: every satellite commands a burn at once, from 256 clients
%% Each burn goes the whole way: the owner's checks, the validator shard, the
%% audit record. Reported: burns per second, command latency (p50/p95/p99/max),
%% decisions, and the validator's own queue wait and processing time.
-module(safety_bench).
-export([main/1]).

-define(S, 1_000_000_000).

main([Out, AuditDir | Pops]) ->
    application:load(swarm),
    application:set_env(swarm, audit_dir, AuditDir),
    R = [pop(list_to_integer(N)) || N <- Pops],
    ok = file:write_file(Out, json(#{otp_release => list_to_binary(erlang:system_info(otp_release)),
                                     schedulers => erlang:system_info(schedulers_online),
                                     policy => maps:with([version], swarm_safety:default_policy()),
                                     populations => R})),
    io:format("report: ~s~n", [Out]).

pop(N) ->
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => N}),
    Ids = [Id || {Id, _} <- lists:sort(ets:tab2list(swarm_owners))],
    Tenth = [Id || {I, Id} <- lists:enumerate(Ids), I rem 10 =:= 0],
    B10 = burst(Tenth, 64, <<"b10-">>),
    B100 = burst(Ids, 256, <<"b100-">>),
    R = #{instances => N, burst_10pct => B10, burst_100pct => B100,
          validator => maps:without([], swarm_safety_shard:all_stats()),
          memory_total => erlang:memory(total)},
    io:format("== ~p: ~p~n", [N, R]),
    application:stop(swarm),
    R.

burst(Ids, Clients, Prefix) ->
    Chunks = chunks(Ids, Clients),
    Self = self(),
    T0 = now_us(),
    [spawn_link(fun() -> Self ! {done, [one(Id, Prefix) || Id <- C]} end) || C <- Chunks],
    Res = lists:append([receive {done, L} -> L end || _ <- Chunks]),
    Us = now_us() - T0,
    Lat = lists:sort([L || {L, _} <- Res]),
    #{burns => length(Res), clients => length(Chunks), per_s => length(Res) / (Us / 1.0e6),
      latency_us => #{p50 => pct(Lat, 50), p95 => pct(Lat, 95), p99 => pct(Lat, 99), max => lists:last(Lat)},
      outcomes => lists:foldl(fun({_, S}, M) -> M#{S => maps:get(S, M, 0) + 1} end, #{}, Res)}.

one(Id, Prefix) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, sim_ns := Now, manager_epoch := E} = sat_owner:status(Pid),
    Key = <<Prefix/binary, Id/binary>>,
    T = now_us(),
    {Status, _} = sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => burn,
                                           expected_state_version => V, source_epoch => E,
                                           deadline_sim_ns => Now + 3600 * ?S,
                                           payload => #{direction => prograde, duration_s => 30}}),
    {now_us() - T, Status}.

chunks(L, K) -> Size = max(1, (length(L) + K - 1) div K), chunks_(L, Size).
chunks_([], _) -> [];
chunks_(L, S) when length(L) =< S -> [L];
chunks_(L, S) -> {A, B} = lists:split(S, L), [A | chunks_(B, S)].

pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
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
