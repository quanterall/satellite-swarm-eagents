-module(swarm_metrics_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).

metrics_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [fun snapshot_of_a_running_swarm/0,
      fun json_lines_written/0,
      fun histogram_quantiles/0]}.

setup() ->
    File = filename:join(element(2, file:get_cwd()),
                         "_build/test/metrics_" ++ integer_to_list(erlang:unique_integer([positive])) ++ "/m.jsonl"),
    application:load(swarm),
    application:set_env(swarm, metrics_log, File),
    application:set_env(swarm, metrics_interval_ms, 100000),       %% snapshots only when the test asks
    {ok, _} = application:ensure_all_started(swarm),
    File.

cleanup(File) ->
    catch swarm_clock:stop(),
    application:stop(swarm),
    [application:unset_env(swarm, K) || K <- [metrics_log, metrics_interval_ms]],
    file:del_dir_r(filename:dirname(File)).

snapshot_of_a_running_swarm() ->
    {ok, _} = swarm_provision:run(#{target => 600, planes_per_shell => 10, cluster_size => 10}),
    _ = swarm_metrics:snapshot(),                                  %% the rates count from here
    {ok, C} = swarm_clock:start_link(#{run_id => <<"mt">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(3),
    timer:sleep(50),
    #{run := #{sim_ns := 90000000000, satellites := 600},
      node := #{process_count := Procs, scheduler_utilization := #{avg := _}, reductions_per_s := Red},
      rates := #{advance := Adv, summary := Sum},
      latency_us := #{advance_us := #{count := NAdv, p50 := _, p99 := _}},
      classes := #{owners := #{count := 600, memory_bytes := #{p50 := _}, mailbox := #{max := _}},
                   cluster_managers := #{count := 60}, plane_managers := #{count := 60},
                   shell_managers := #{count := 6}, orchestrator := #{count := 1},
                   steppers := #{count := 64}, safety_shards := #{count := 64},
                   model_gate := #{count := 1}, clock := #{count := 1}}} = swarm_metrics:snapshot(),
    ?assert(Procs > 600 + 127),
    ?assert(Red > 0),
    ?assert(Adv > 0 andalso Sum > 0),
    %% three steps, 600 owners each, and nothing else advanced
    ?assertEqual(1800, NAdv).

json_lines_written() ->
    File = element(2, application:get_env(swarm, metrics_log)),
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    _ = swarm_metrics:snapshot(),
    _ = swarm_metrics:snapshot(),
    {ok, Bin} = file:read_file(File),
    Lines = [L || L <- binary:split(Bin, <<"\n">>, [global]), L =/= <<>>],
    ?assert(length(Lines) >= 2),
    #{<<"run">> := #{<<"satellites">> := 60}, <<"node">> := #{<<"memory_total">> := M}} = json:decode(lists:last(Lines)),
    ?assert(M > 0).

histogram_quantiles() ->
    [swarm_metrics:observe(command_us, 50) || _ <- lists:seq(1, 100)],
    swarm_metrics:observe(command_us, 5000),
    #{latency_us := #{command_us := #{count := 101, p50 := P50, p99 := P99, max := Max}}} = swarm_metrics:snapshot(),
    %% 50 us falls in the bucket below 64 us; 5,000 us in the one below 8,192 us
    ?assertEqual({64, 64, 8192}, {P50, P99, Max}).
