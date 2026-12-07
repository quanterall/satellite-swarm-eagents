%% fm_bench.erl
%% Formation flying (SFF-001/002): satellites keeping defined relative orbits
%% around a reference satellite, beside a constellation of N, every burn through
%% the satellite's checks and the Safety Validator.
%%
%% The formation (swarm_formation): a chief at 600 km and members on natural
%% relative orbits around it (swarm_relative:pco/5): an along-track place yc, an
%% ellipse rho, a phase. The formation's manager (here) checks every member once an
%% orbit and corrects its drift and place with two along-track burns half an orbit
%% apart. Relative states are curvilinear (swarm_relative:to_curv/2): straight RTN
%% axes misread kilometres of along-track separation as drift.
%%
%% Cases:
%%   three   the chief and two members, 24 simulated hours, no disturbance
%%   ten     the chief and nine members, 24 hours; at 6 h a thruster misfire on one
%%           member (a 320 s prograde burn, about 2.5 cm/s): detected, corrected
%%   reconfig the ten as a line; at 6 h they change to a ring (all around the chief,
%%           ellipses of 1.2 km) over 12 orbits (the run lasts 96 h), the targets moving gradually; before
%%           it starts, every stage is checked for a separation of at least 100 m
%%   leader   the ten as a line; at 6 h the chief loses its propulsion and is taken
%%           as lost: the member nearest the centre becomes the reference, the
%%           targets are re-expressed relative to it (no burn needed for that), and
%%           the old chief, now uncontrolled, is watched for separation
%% Measured every 10 simulated minutes: each member's distance from its target, the
%% least separation between any two satellites of the formation; and the delta-v,
%% propellant, burns accepted and refused, and the disturbance's detection and
%% recovery.
-module(fm_bench).
-export([main/1]).

-define(S, 1_000_000_000).
-define(STEP_S, 30).
-define(SAMPLE_STEPS, 20).            %% 10 simulated minutes
-define(DETECT_M, 30.0).              %% a member this far from its target is off

main([Out, NArg | Cases]) ->
    N = list_to_integer(NArg),
    R = [run(N, list_to_atom(C)) || C <- Cases],
    ok = file:write_file(Out, json:encode(jsonable(#{satellites => N, cases => R}))),
    io:format("report: ~s~n", [Out]).

members(three) ->
    [#{sat => <<"form-01-a">>, yc => -1000.0, rho => 300.0, alpha => 0.0},
     #{sat => <<"form-01-b">>, yc => 1000.0, rho => 300.0, alpha => math:pi()}];
%% reconfig and leader fly helices: the cross-track motion a quarter orbit out of
%% phase with the radial (swarm_formation:target/3), so that places shared along the
%% track are safe
members(reconfig) -> helix(members(ten));
members(leader) -> helix(members(ten));
members(ten) ->
    Train = [#{sat => iolist_to_binary(io_lib:format("form-01-~2..0B", [K])), yc => 800.0 * Y,
               rho => 200.0, alpha => 2 * math:pi() * K / 9}
             || {K, Y} <- lists:zip(lists:seq(1, 8), [-4, -3, -2, -1, 1, 2, 3, 4])],
    Train ++ [#{sat => <<"form-01-09">>, yc => 0.0, rho => 500.0, alpha => 0.5}].

helix(Ms) -> [M#{beta => A + math:pi() / 2} || #{alpha := A} = M <- Ms].

run(N, Case) ->
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => N}),
    {ok, C} = swarm_clock:start_link(#{run_id => atom_to_binary(Case), step_ns => ?STEP_S * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    #{sim_ns := T0} = swarm_clock:now(),
    %% the formation, apart from the constellation's clusters (no cluster manager)
    {Rc, Vc} = swarm_orbit:circular(600000.0, 0.9, 1.2, 0.0),
    Chief = <<"form-01-chief">>,
    Nm = swarm_relative:mean_motion({Rc, Vc}),
    Period = 2 * math:pi() / Nm,
    Ms = members(Case),
    Spec = fun(Id, R, V) -> #{id => Id, shell => <<"F">>, plane => 0, cluster => 0, sim_ns => T0, pos_m => R, vel_mps => V,
                              mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0} end,
    {ok, _} = swarm:start_sat(Spec(Chief, Rc, Vc)),
    [begin
         {Rho, RhoD} = swarm_formation:target(Nm, M, 0.0),
         {R, V} = swarm_relative:from_curv({Rc, Vc}, Rho, RhoD),
         {ok, _} = swarm:start_sat(Spec(Id, R, V))
     end || #{sat := Id} = M <- Ms],
    Prop0 = maps:from_list([{Id, prop(Id)} || #{sat := Id} <- Ms]),
    Steps = round(case Case of reconfig -> 96; _ -> 24 end * 3600 / ?STEP_S),
    Orbit = round(Period / ?STEP_S),
    Disturb = case Case of ten -> {round(6 * 3600 / ?STEP_S), <<"form-01-03">>}; _ -> none end,
    Change = round(6 * 3600 / ?STEP_S),
    Ring = [M#{yc := 0.0, rho := 1200.0} || M <- Ms],
    Loop = fun Loop(K, Pending, Acc) when K > Steps -> {Pending, Acc};
               Loop(K, Pending, #{samples := Sa, burns := Bs, chief := Chief0, ms := Ms0} = Acc0) ->
        %% at 6 h: the reconfiguration or the loss of the chief
        Acc = case {Case, K} of
            {reconfig, Change} ->
                Sep = lists:min([swarm_formation:min_separation(Nm, swarm_formation:interpolate(Ms0, Ring, X / 20), x)
                                 || X <- lists:seq(0, 20)]),
                case Sep >= 100.0 of
                    true -> Acc0#{transition => {Ms0, Ring, K, 36 * Orbit}, events := [{K, reconfig_started, Sep} | maps:get(events, Acc0)]};
                    false -> Acc0#{events := [{K, reconfig_refused, Sep} | maps:get(events, Acc0)]}
                end;
            {leader, Change} ->
                ok = sat_owner:inject_fault(swarm:whereis(Chief0), propulsion),
                NewRef = <<"form-01-09">>,
                Acc0#{chief := NewRef, ms := swarm_formation:rereference(Ms0, NewRef), lost => [Chief0],
                      events := [{K, chief_lost_new_reference, NewRef} | maps:get(events, Acc0)]};
            _ -> Acc0
        end,
        CurChief = maps:get(chief, Acc),
        %% the targets now: during a transition between two arrangements
        CurMs = case maps:get(transition, Acc, none) of
            {From, To, K0, Len} -> swarm_formation:interpolate(From, To, (K - K0) / Len);
            none -> maps:get(ms, Acc)
        end,
        {ok, _} = swarm_clock:step(1),
        #{sim_ns := Now} = swarm_clock:now(),
        Tf = (Now - T0) / ?S,
        %% the disturbance
        Bs1 = case Disturb of
            {K, Victim} -> [{K, Victim, disturbance, burn(Victim, prograde, 320.0)} | Bs];
            _ -> Bs
        end,
        %% scheduled burns that are due
        {Due0, Later0} = lists:partition(fun({At, _, _, _}) -> At =< K end, Pending),
        %% a satellite still burning: its next burn waits until that one has ended
        {Due, Wait} = lists:partition(fun({_, Id, _, _}) -> burning(Id) =:= false end, Due0),
        Later = Later0 ++ [{K + 2, Id, Dir, D} || {_, Id, Dir, D} <- Wait],
        Bs2 = Bs1 ++ [{K, Id, planned, burn(Id, Dir, D)} || {_, Id, Dir, D} <- Due],
        %% once an orbit: the manager plans for every member with nothing scheduled
        {Bs3, Pending1} = case K rem Orbit of
            0 ->
                Ch = state(CurChief),
                Busy = [Id || {_, Id, _, _} <- Later],
                lists:foldl(fun(#{sat := Id} = M, {B, P}) ->
                    case lists:member(Id, Busy) of
                        true -> {B, P};
                        false ->
                            Plan = swarm_formation:plan(Nm, swarm_relative:to_curv(Ch, state(Id)), M, Tf, #{}),
                            {B, P ++ [{K + max(1, round(Tau / ?STEP_S)), Id, Dir, Dv * 800.0 / 0.05}
                                      || {Tau, Dir, Dv} <- Plan]}
                    end end, {Bs2, Later}, CurMs);
            _ -> {Bs2, Later}
        end,
        Sa1 = case K rem ?SAMPLE_STEPS of
            0 -> [sample(Tf, Nm, CurChief, CurMs, maps:get(lost, Acc, [])) | Sa];
            _ -> Sa
        end,
        Loop(K + 1, Pending1, Acc#{samples := Sa1, burns := Bs3})
    end,
    {_, #{samples := Samples0, burns := Burns} = End} =
        Loop(1, [], #{samples => [], burns => [], chief => Chief, ms => Ms, events => []}),
    Events = lists:reverse(maps:get(events, End)),
    Samples = lists:reverse(Samples0),
    Errs = [E || #{errors := Es} <- Samples, {_, E} <- maps:to_list(Es)],
    Settled = [S || #{t_s := T} = S <- Samples, T >= 2 * Period],      %% after the first two orbits
    SErrs = [E || #{errors := Es} <- Settled, {_, E} <- maps:to_list(Es)],
    Dist = disturbance_report(Disturb, Samples),
    R = #{case_name => Case, members => length(Ms), period_s => Period,
          error_m => #{rms => rms(Errs), max => lists:max(Errs), rms_after_2_orbits => rms(SErrs), max_after_2_orbits => lists:max(SErrs)},
          min_separation_m => lists:min([S || #{min_sep_m := S} <- Samples]),
          burns => #{accepted => length([x || {_, _, Kd, {accepted, _}} <- Burns, Kd =/= disturbance]),
                     refused => [#{sat => Id, reasons => Rs} || {_, Id, _, {St, Rs}} <- Burns, St =/= accepted]},
          propellant_g => #{total => 1000 * lists:sum([maps:get(Id, Prop0) - prop(Id) || #{sat := Id} <- Ms]),
                            max => 1000 * lists:max([maps:get(Id, Prop0) - prop(Id) || #{sat := Id} <- Ms])},
          disturbance => Dist,
          events => [#{at_h => Ke * ?STEP_S / 3600, event => Ev, detail => D} || {Ke, Ev, D} <- Events],
          after_change => after_change(Case, Change * ?STEP_S, Period, Samples),
          error_at_end_m => maps:get(errors, lists:last(Samples)),
          burns_per_member => maps:from_list([{Id, length([x || {_, I, Kd, {accepted, _}} <- Burns, I =:= Id, Kd =/= disturbance])}
                                              || #{sat := Id} <- Ms]),
          error_series => [#{t_h => T / 3600, max_m => lists:max(maps:values(Es)), rms_m => rms(maps:values(Es))}
                           || #{t_s := T, errors := Es} <- Samples, round(T) rem 3600 < 600]},
    io:format("== ~p: ~p~n", [Case, maps:without([error_series], R)]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

burning(Id) -> maps:get(active_burn, sat_owner:physics_state(swarm:whereis(Id))) =/= undefined.

state(Id) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(Id)), {R, V}.
prop(Id) -> maps:get(propellant_kg, sat_owner:physics_state(swarm:whereis(Id))).

burn(Id, Dir, D) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("form-~s-~p", [Id, erlang:unique_integer([positive])])),
    {St, Out} = sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn, source_epoch => E,
                                         expected_state_version => V, deadline_sim_ns => Now + 600 * ?S,
                                         payload => #{direction => Dir, duration_s => D, start_ns => Now}}),
    {St, maps:get(reason_codes, Out, [])}.

%% reconfig: how long after the transition ended (6 orbits) every member was within
%% 5 m of its ring target, and the largest error then; leader: the errors after the switch
after_change(reconfig, T, Period, Samples) ->
    TEnd = T + 36 * Period,
    After = [{Tt, lists:max(maps:values(Es))} || #{t_s := Tt, errors := Es} <- Samples, Tt >= TEnd],
    Off = [Tt || {Tt, E} <- After, E > 5.0],
    #{transition_end_h => TEnd / 3600,
      settled_after_end_s => case Off of [] -> 0; _ -> lists:max(Off) - TEnd end,
      max_error_after_end_m => lists:max([E || {_, E} <- After]),
      max_error_during_transition_m => lists:max([lists:max(maps:values(Es)) || #{t_s := Tt, errors := Es} <- Samples,
                                                                                Tt >= T, Tt < TEnd])};
after_change(leader, T, _, Samples) ->
    After = [lists:max(maps:values(Es)) || #{t_s := Tt, errors := Es} <- Samples, Tt > T],
    #{max_error_after_switch_m => lists:max(After),
      min_separation_after_switch_m => lists:min([S || #{t_s := Tt, min_sep_m := S} <- Samples, Tt > T])};
after_change(_, _, _, _) -> null.

sample(Tf, Nm, Chief, Ms, Lost) ->
    Ch = state(Chief),
    Es = maps:from_list([{Id, maps:get(position_m, swarm_formation:error(Nm, swarm_relative:to_curv(Ch, state(Id)), M, Tf))}
                         || #{sat := Id} = M <- Ms]),
    All = [Ch | [state(Id) || #{sat := Id} <- Ms]] ++ [state(Id) || Id <- Lost],
    Sep = lists:min([swarm_orbit:norm(swarm_orbit:sub(A, B)) || {I, {A, _}} <- lists:enumerate(All),
                                                               {J, {B, _}} <- lists:enumerate(All), I < J]),
    #{t_s => Tf, errors => Es, min_sep_m => Sep}.

disturbance_report(none, _) -> null;
disturbance_report({K, Victim}, Samples) ->
    T = K * ?STEP_S,
    After = [{Tt, maps:get(Victim, Es)} || #{t_s := Tt, errors := Es} <- Samples, Tt >= T],
    Detected = case [Tt || {Tt, E} <- After, E > ?DETECT_M] of [] -> null; [D | _] -> D - T end,
    Off = [Tt || {Tt, E} <- After, E > ?DETECT_M],
    #{satellite => Victim, at_h => T / 3600, threshold_m => ?DETECT_M,
      detected_after_s => Detected,
      max_error_m => lists:max([E || {_, E} <- After]),
      recovered_after_s => case Off of [] -> null; _ -> lists:max(Off) - T end,
      error_at_end_m => element(2, lists:last(After))}.

rms([]) -> null;
rms(L) -> math:sqrt(lists:sum([X * X || X <- L]) / length(L)).

jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X); is_pid(X); is_reference(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.
