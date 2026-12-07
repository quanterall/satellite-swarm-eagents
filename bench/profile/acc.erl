-module(acc).
-export([main/0]).
main() ->
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => 100000}),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"acc">>, step_ns => 30000000000}), unlink(C),
    {ok, _} = swarm_clock:step(2),
    msacc:start(),
    T0 = erlang:monotonic_time(microsecond),
    {ok, _} = swarm_clock:step(5),
    Wall = (erlang:monotonic_time(microsecond) - T0) / 5000,
    msacc:stop(),
    io:format("step ms: ~p~n", [Wall]),
    msacc:print(msacc:stats(), #{system => true}),
    halt().
