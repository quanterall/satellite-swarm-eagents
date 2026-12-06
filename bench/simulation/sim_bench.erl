%% sim_bench.erl
%% Phase 0, step 3: how fast the swarm moves through simulated time
%% (specification §17.2, "simulation throughput").
%%
%% For each population: owners on circular orbits over the six reference
%% shells, a clock in event-driven mode with 30 s steps, then
%%   - coast: K steps with no burn: wall time per step (p50, max), simulated
%%     seconds per wall second, owner advances per second
%%   - burning: a tenth of the satellites start a burn long enough to last the
%%     measured steps (RK4 at 1 s: 30 integration steps per owner per clock
%%     step), and the same is measured
%% and once, the physics alone on one process: two-body propagations per
%% second, and RK4 burn seconds per second.
-module(sim_bench).
-export([main/1]).

-define(S, 1_000_000_000).
-define(SHELLS, [{560.0, 29.0}, {575.0, 97.7}, {700.0, 30.0}, {725.0, 97.2}, {960.0, 30.0}, {985.0, 99.4}]).

main([Out, KArg | StepArgs]) ->
    K = list_to_integer(KArg),
    Physics = physics_alone(),
    io:format("physics alone: ~p~n", [Physics]),
    Steps = [step(list_to_integer(N), K) || N <- StepArgs],
    ok = file:write_file(Out, json(#{otp_release => list_to_binary(erlang:system_info(otp_release)),
                                     schedulers => erlang:system_info(schedulers_online),
                                     steps_measured => K, step_s => 30, physics_alone => Physics,
                                     populations => Steps})),
    io:format("report: ~s~n", [Out]).

step(N, K) ->
    {ok, _} = application:ensure_all_started(swarm),
    T0 = now_us(),
    [{ok, _} = swarm:start_sat(spec(I)) || I <- lists:seq(1, N)],
    StartS = (now_us() - T0) / 1.0e6,
    {ok, C} = swarm_clock:start_link(#{run_id => <<"bench">>, step_ns => 30 * ?S}),
    unlink(C),
    {ok, _} = swarm_clock:step(1),                       %% warm up
    Coast = measure(K),
    Burning = [I || I <- lists:seq(1, N, 10)],
    [{accepted, _} = swarm_scenario:command(id(I), burn,
        #{direction => prograde, duration_s => 30 * (K + 2)}, <<"b", (integer_to_binary(I))/binary>>)
     || I <- Burning],
    Burn = measure(K),
    #{quarantined := Miss} = maps:get(stats, swarm_clock:info()),
    R = #{instances => N, start_s => StartS, coast => Coast,
          burning => Burn#{burning_owners => length(Burning)},
          missing_answers => Miss, memory_total => erlang:memory(total)},
    io:format("== ~p: ~p~n", [N, R]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

measure(K) ->
    Times = [begin T = now_us(), {ok, _} = swarm_clock:step(1), now_us() - T end || _ <- lists:seq(1, K)],
    S = lists:sort(Times),
    Total = lists:sum(Times),
    N = swarm:count(),
    #{step_ms_p50 => pct(S, 50) / 1000, step_ms_max => lists:last(S) / 1000,
      sim_s_per_wall_s => 30 * K / (Total / 1.0e6),
      owner_advances_per_s => N * K / (Total / 1.0e6)}.

physics_alone() ->
    {R, V} = swarm_orbit:circular(560000.0, 0.5, 0.1, 0.2),
    St = #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0},
    Req = fun(Burn) -> #{sat_id => <<"x">>, state_version => 0, from_ns => 0, to_ns => 30 * ?S,
                         state => St, burn => Burn} end,
    Coast = rate(fun() -> swarm_physics:advance(Req(undefined)) end, 200000),
    BurnR = rate(fun() -> swarm_physics:advance(Req(#{start_ns => 0, end_ns => 30 * ?S, thrust_n => 0.05,
                                                      isp_s => 1500.0, direction => prograde})) end, 20000),
    #{coast_30s_per_s => Coast, burn_30s_per_s => BurnR, rk4_steps_per_s => BurnR * 30}.

rate(F, Count) ->
    T = now_us(),
    [F() || _ <- lists:seq(1, Count)],
    Count / ((now_us() - T) / 1.0e6).

spec(I) ->
    {AltKm, IncDeg} = lists:nth(I rem 6 + 1, ?SHELLS),
    Plane = (I div 6) rem 72,
    {R, V} = swarm_orbit:circular(AltKm * 1000, IncDeg * math:pi() / 180,
                                  Plane * 2 * math:pi() / 72, (I div 432) * 0.001 + I * 0.017),
    #{id => id(I), shell => <<"S", (integer_to_binary(I rem 6 + 1))/binary>>, plane => Plane,
      cluster => I div 10, sim_ns => 0, pos_m => R, vel_mps => V, mass_kg => 800.0,
      propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}.

id(I) -> iolist_to_binary(io_lib:format("sat-~7..0B", [I])).

pct(L, P) -> lists:nth(max(1, min(length(L), round(length(L) * P / 100))), L).
now_us() -> erlang:monotonic_time(microsecond).

json(M) when is_map(M) ->
    ["{", lists:join(",", [[json(to_bin(K)), ":", json(V)] || {K, V} <- lists:sort(maps:to_list(M))]), "}"];
json(L) when is_list(L) -> ["[", lists:join(",", [json(X) || X <- L]), "]"];
json(A) when is_atom(A) -> json(atom_to_binary(A));
json(B) when is_binary(B) -> [$", B, $"];
json(I) when is_integer(I) -> integer_to_list(I);
json(F) when is_float(F) -> float_to_list(F, [short]).
to_bin(A) when is_atom(A) -> atom_to_binary(A);
to_bin(B) when is_binary(B) -> B.
