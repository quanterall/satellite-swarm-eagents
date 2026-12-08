-module(swarm_clock_test).
-include_lib("eunit/include/eunit.hrl").

-export([seen/1, hook/2]).

-define(S, 1_000_000_000).

%% an event's effect: when it ran
seen(Tag) -> ets:insert(order, {seen, erlang:unique_integer([monotonic]), Tag}).

%% an on_step hook: the step's time it was given, and what now/0 says inside it (the
%% clock is busy running the hook: a call to it would wait for ever)
hook(SimNs, Tab) ->
    #{sim_ns := Now} = swarm_clock:now(),
    #{sim_ns := Sat} = sat_owner:physics_state(swarm:whereis(id(1))),
    ets:insert(Tab, {SimNs, Now, Sat}).

%% A small swarm on its own clock; each test starts the application again.
setup(Opts) ->
    {ok, _} = application:ensure_all_started(swarm),
    [{ok, _} = swarm:start_sat(spec(I)) || I <- lists:seq(1, 40)],
    {ok, Clock} = swarm_clock:start_link(maps:merge(#{run_id => <<"test">>, step_ns => 30 * ?S}, Opts)),
    unlink(Clock),
    Clock.

teardown() ->
    catch swarm_clock:stop(),
    application:stop(swarm).

spec(I) ->
    {R, V} = swarm_orbit:circular(550000.0 + I * 1000, 0.9, I * 0.1, I * 0.3),
    #{id => id(I), shell => <<"S1">>, plane => I rem 4, cluster => I div 10, sim_ns => 0,
      pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}.

id(I) -> <<"sat-", (integer_to_binary(I))/binary>>.

physics() -> [sat_owner:physics_state(swarm:whereis(id(I))) || I <- lists:seq(1, 40)].

clock_test_() ->
    {foreach, fun() -> ok end, fun(_) -> teardown() end,
     [fun steps_move_everyone/0,
      fun events_in_key_order/0,
      fun same_run_twice_is_identical/0,
      fun second_clock_refused_and_epoch_fences/0,
      fun accelerated_paces_to_wall_time/0,
      fun corrupt_or_foreign_checkpoint_refuses/0,
      fun supervised_clock_restarts_with_its_events/0,
      fun on_step_hooks_at_each_step/0]}.

%% the hooks run after every step, with its time, every satellite already there, and
%% may read the clock
on_step_hooks_at_each_step() ->
    Tab = ets:new(hooks, [public, ordered_set]),
    setup(#{on_step => [{?MODULE, hook, [Tab]}]}),
    {ok, _} = swarm_clock:step(3),
    ?assertEqual([{T, T, T} || T <- [30 * ?S, 60 * ?S, 90 * ?S]], ets:tab2list(Tab)),
    ?assertMatch(#{sim_ns := 90_000_000_000}, swarm_clock:now()).

steps_move_everyone() ->
    setup(#{}),
    {ok, T} = swarm_clock:step(4),
    ?assertEqual(120 * ?S, T),
    ?assert(lists:all(fun(#{sim_ns := X}) -> X =:= 120 * ?S end, physics())),
    #{stats := #{steps := 4, quarantined := 0, last_step := #{owners := 40, advanced := 40}}} = swarm_clock:info().

%% events at one time run in (sim_ns, priority, partition, event id) order, after the barrier
events_in_key_order() ->
    setup(#{}),
    ets:new(order, [named_table, public, bag]),
    Rec = fun(Tag) -> {?MODULE, seen, [Tag]} end,
    ok = swarm_clock:schedule(#{sim_ns => 45 * ?S, priority => 5, partition => 1, event_id => <<"c">>, mfa => Rec(c)}),
    ok = swarm_clock:schedule(#{sim_ns => 45 * ?S, priority => 1, partition => 9, event_id => <<"b">>, mfa => Rec(b)}),
    ok = swarm_clock:schedule(#{sim_ns => 45 * ?S, priority => 1, partition => 2, event_id => <<"a">>, mfa => Rec(a)}),
    ok = swarm_clock:schedule(#{sim_ns => 10 * ?S, priority => 9, partition => 0, event_id => <<"z">>, mfa => Rec(z)}),
    ?assertEqual({error, duplicate_event},
                 swarm_clock:schedule(#{sim_ns => 10 * ?S, priority => 9, partition => 0, event_id => <<"z">>, mfa => Rec(z)})),
    {ok, _} = swarm_clock:step(4),
    ?assertEqual([z, a, b, c], [Tag || {seen, _, Tag} <- lists:keysort(2, ets:tab2list(order))]),
    %% the clock stopped at each event's time: 10, 30, 45, 60
    ?assertEqual(60 * ?S, maps:get(sim_ns, swarm_clock:now())),
    ets:delete(order).

%% DET-001: the same scenario, seed and steps give the same states, bit for bit
same_run_twice_is_identical() ->
    Run = fun() ->
        setup(#{}),
        [ok = swarm_clock:schedule(swarm_scenario:burn_event(id(I), (I * 7) * ?S, prograde, 90, 1,
                                                            <<"burn-", (id(I))/binary>>))
         || I <- lists:seq(1, 40, 3)],
        {ok, _} = swarm_clock:step(20),
        P = physics(),
        teardown(),
        P
    end,
    First = Run(),
    ?assertEqual(First, Run()),
    %% and the burns did something
    ?assert(lists:any(fun(#{propellant_kg := Pk}) -> Pk < 40.0 end, First)).

second_clock_refused_and_epoch_fences() ->
    Dir = filename:join(element(2, file:get_cwd()), "_build/test/clock_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    Cp = filename:join(Dir, "clock.checkpoint"),
    setup(#{checkpoint => Cp}),
    ?assertMatch({error, {already_running, <<"test">>}},
                 gen_server:start(swarm_clock, #{run_id => <<"test">>}, [])),
    {ok, _} = swarm_clock:step(2),
    #{clock_epoch := 1, sim_ns := T} = swarm_clock:now(),
    swarm_clock:stop(),
    %% a restarted clock resumes from its checkpoint with the next epoch
    {ok, C2} = swarm_clock:start_link(#{run_id => <<"test">>, checkpoint => Cp}), unlink(C2),
    ?assertEqual(#{clock_epoch => 2, sim_ns => T}, swarm_clock:now()),
    {ok, _} = swarm_clock:step(1),
    %% owners now refuse the old epoch
    Pid = swarm:whereis(id(1)),
    gen_server:cast(Pid, {advance, T + 100 * ?S, 1, self(), old}),
    receive {advanced, old, _, R} -> ?assertEqual(stale_clock, R) after 1000 -> error(no_answer) end,
    file:del_dir_r(Dir).

accelerated_paces_to_wall_time() ->
    setup(#{mode => accelerated, rate => 600, step_ns => 30 * ?S}),
    T0 = erlang:monotonic_time(millisecond),
    ok = swarm_clock:run(),
    timer:sleep(1000),
    ok = swarm_clock:pause(),
    Wall = erlang:monotonic_time(millisecond) - T0,
    #{sim_ns := Sim} = swarm_clock:now(),
    %% 600x: about 600 s of simulation per wall second, never ahead of it
    ?assert(Sim =< (Wall * 600 div 1000 + 30) * ?S),
    ?assert(Sim >= 450 * ?S).

cp_file() ->
    Dir = filename:join(element(2, file:get_cwd()), "_build/test/cp_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    filename:join(Dir, "clock.checkpoint").

%% CLK/REC-006: a checkpoint that cannot be trusted never means "start at zero"
corrupt_or_foreign_checkpoint_refuses() ->
    Cp = cp_file(),
    setup(#{checkpoint => Cp}),
    {ok, _} = swarm_clock:step(2),
    swarm_clock:stop(),
    %% another run's checkpoint
    ?assertMatch({error, {checkpoint_of_another_run, <<"test">>}},
                 gen_server:start(swarm_clock, #{run_id => <<"other">>, checkpoint => Cp}, [])),
    %% one flipped byte
    {ok, B} = file:read_file(Cp),
    <<H:40/binary, X, Rest/binary>> = B,
    ok = file:write_file(Cp, <<H/binary, (X bxor 1), Rest/binary>>),
    ?assertMatch({error, {corrupt_checkpoint, _}}, gen_server:start(swarm_clock, #{run_id => <<"test">>, checkpoint => Cp}, [])),
    file:del_dir_r(filename:dirname(Cp)).

%% a supervised clock that crashes comes back from its checkpoint: same time,
%% next epoch, its scheduled events kept, paused
supervised_clock_restarts_with_its_events() ->
    Cp = cp_file(),
    {ok, _} = application:ensure_all_started(swarm),
    [{ok, _} = swarm:start_sat(spec(I)) || I <- lists:seq(1, 10)],
    {ok, C} = swarm_run:start_clock(#{run_id => <<"sup">>, step_ns => 30 * ?S, checkpoint => Cp}),
    ets:new(order, [named_table, public, bag]),
    ok = swarm_clock:schedule(#{sim_ns => 75 * ?S, priority => 1, partition => 0, event_id => <<"later">>,
                                mfa => {?MODULE, seen, [later]}}),
    {ok, _} = swarm_clock:step(2),
    exit(C, kill),
    wait(fun() -> case whereis(swarm_clock) of P when is_pid(P) -> P =/= C; _ -> false end end, 100),
    ?assertEqual(#{sim_ns => 60 * ?S, clock_epoch => 2}, swarm_clock:now()),
    #{running := false} = swarm_clock:info(),
    {ok, _} = swarm_clock:step(1),                     %% 75 s: the event from before the crash runs
    ?assertMatch([{seen, _, later}], ets:tab2list(order)),
    ets:delete(order),
    swarm_run:stop_clock(),
    file:del_dir_r(filename:dirname(Cp)).

wait(_, 0) -> error(timeout);
wait(F, N) -> case F() of true -> ok; false -> receive after 20 -> wait(F, N - 1) end end.
