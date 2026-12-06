-module(prof).
-export([main/0]).
main() ->
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => 10000}),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"prof">>, step_ns => 30000000000}), unlink(C),
    {ok, _} = swarm_clock:step(2),
    T = fun() -> T0 = erlang:monotonic_time(microsecond), {ok, _} = swarm_clock:step(5), (erlang:monotonic_time(microsecond) - T0) / 5000 end,
    io:format("step ms (no profiling): ~p~n", [T()]),
    Mgrs = [P || {Id, P} <- ets:tab2list(swarm_managers), binary:part(Id, 0, 2) =:= <<"c-">>],
    Infra = [whereis(swarm_clock) | [whereis(swarm_stepper:name(N)) || N <- lists:seq(0, 63)]],
    Owners = lists:sublist([P || {_, P} <- ets:tab2list(swarm_owners)], 300),
    [begin
        eprof:start(), eprof:start_profiling(Ps), T(), eprof:stop_profiling(),
        io:format("~n===== ~s (~p processes)~n", [Name, length(Ps)]),
        eprof:analyze(total, [{sort, time}]), eprof:stop()
     end || {Name, Ps} <- [{"cluster managers", Mgrs}, {"clock and steppers", Infra}, {"300 owners", Owners}]],
    halt().
