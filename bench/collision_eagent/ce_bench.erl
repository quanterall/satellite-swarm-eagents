%% ce_bench.erl
%% Collision avoidance for a cluster of 10 with eagent owners and approvals
%% (bench/collision_avoidance without eagent; bench/eagent_ops for the eagent
%% set-up). Each satellite and cluster has an eagent instance whose profile
%% lets it act on its satellite through the satellite's API, with an owner who
%% approves every write.
%%
%%  1. as bench/collision_avoidance: a debris object 200 m from one satellite of
%%     a cluster, Warning ahead; screening; one plan for the cluster (swarm_avoid)
%%  2. the clock runs at Rate x real time from here on: every delay costs
%%     simulated time
%%  3. the cluster's manager sends each satellite's eagent its part of the plan
%%     ("CONJUNCTION ... burn direction=D duration_s=S"); the satellite's agent
%%     checks its satellite and sends the burn through its API; eagent holds it
%%     for the owner's approval
%%  4. the operator (scripted) decides each held write: after a delay, approve or
%%     reject, by case; eagent then makes the call; the satellite's Safety
%%     Validator decides the burn
%%  5. every 20 simulated minutes the manager predicts each satellite's miss
%%     from its actual state; one short of the target (a late burn, a refused
%%     one) with nothing in progress is planned again from where it is and its
%%     eagent asked again, until 30 minutes before the closest approach; what is
%%     left then is escalated to the manager
%%  6. when nothing is in progress and every prediction meets the target (or at
%%     the cut-off) the clock runs fast to the closest approach; the miss is
%%     measured from the satellites' actual states
%%
%% Cases (24 h warning unless named):
%%   nominal       approve every write 2 s (wall) after it appears
%%   late          approve only 6 simulated hours after it appears
%%   reject        the operator rejects the threatened satellite's burn
%%   battery       the threatened satellite's battery is too low at first
%%   short         2 h warning, approve after 2 s
-module(ce_bench).
-export([main/1]).

-define(S, 1_000_000_000).
-define(STEP_S, 30).
-define(TARGET_M, 2000.0).
-define(MISS0_M, 200.0).
-define(VERIFY_S, 1200).            %% the manager checks every 20 simulated minutes
-define(CUTOFF_S, 1800).

main([Out, NArg | Cases]) ->
    N = list_to_integer(NArg),
    R = [run(N, list_to_atom(C)) || C <- Cases],
    ok = file:write_file(Out, json:encode(jsonable(#{satellites => N, target_m => ?TARGET_M, initial_miss_m => ?MISS0_M,
                                                     rate => rate(), model => list_to_binary(os:getenv("SSE_MODEL", "stand-in")),
                                                     llm_model => list_to_binary(os:getenv("LLM_MODEL", "")),
                                                     cases => R}))),
    io:format("report: ~s~n", [Out]).

rate() -> list_to_integer(os:getenv("SSE_CA_RATE", "60")).
warning(short) -> 2 * 3600;
warning(_) -> 24 * 3600.

run(N, Case) ->
    W = warning(Case),
    application:set_env(swarm, eagent_owners, true),
    application:set_env(swarm, eagent_device_api, <<"http://127.0.0.1:18492/sats">>),
    {ok, _} = application:ensure_all_started(swarm),
    persistent_term:put(eo_model_calls, counters:new(length(eo_model:kinds()), [write_concurrency])),
    persistent_term:put(eo_api_calls, counters:new(2, [write_concurrency])),
    persistent_term:put(eo_model_inflight, atomics:new(2, [{signed, true}])),
    catch ets:delete(ce), ets:new(ce, [named_table, public, bag]),
    catch ets:delete(ce_busy), ets:new(ce_busy, [named_table, public, set]),
    Planes = list_to_integer(os:getenv("SSE_PLANES_PER_SHELL", "72")),
    {ok, _} = swarm_provision:run(#{target => N, planes_per_shell => Planes}),
    {ok, C} = swarm_clock:start_link(#{run_id => atom_to_binary(Case), step_ns => ?STEP_S * ?S,
                                       mode => accelerated, rate => rate()}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    #{sim_ns := T0} = swarm_clock:now(),
    ByCluster = maps:groups_from_list(fun(Id) -> maps:get(cluster_mgr, sat_owner:status(swarm:whereis(Id))) end,
                                      lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)])),
    {Cluster, Members} = hd(lists:sort([{Cl, lists:sort(Ms)} || {Cl, Ms} <- maps:to_list(ByCluster),
                                                              length(Ms) =:= 10, binary:match(Cl, <<"c-S1-">>) =/= nomatch])),
    Threat = lists:nth(5, Members),
    Start = maps:from_list([{Id, state(Id)} || Id <- Members]),
    Obj = debris(maps:get(Threat, Start), float(W), ?MISS0_M, 0.9),
    All = [{Id, R, V} || {Id, _} <- ets:tab2list(swarm_owners),
                         #{pos_m := R, vel_mps := V} <- [sat_owner:physics_state(swarm:whereis(Id))]],
    {Hits, _} = swarm_conjunction:screen(All, Obj, float(W + 3600), 5000.0, 60.0),
    {ok, Plan} = swarm_avoid:plan(#{sats => [{Id, maps:get(Id, Start)} || Id <- Members], object => Obj,
                                    tca_s => float(W), target_m => ?TARGET_M, horizon_s => float(W + 1800), step_s => 60.0}),
    #{direction := Dir, burns := Burns} = Plan,
    _ = Case =:= battery andalso
        ok =:= sat_owner:telemetry_sync(swarm:whereis(Threat), #{sim_ns => T0, battery_wh => 405.0}),
    %% from here time runs
    ok = swarm_clock:run(),
    Wall0 = now_ms(),
    CaseStart = erlang:system_time(millisecond),
    [ask(Id, Cluster, Dir, D, Obj, T0, W, 1) || #{sat := Id, duration_s := D} <- Burns],
    Unresolved = loop(Case, Members, Cluster, Threat, Obj, T0, W, #{}, T0),
    ok = swarm_clock:pause(),
    #{sim_ns := Tdone} = swarm_clock:now(),
    WallLoop = now_ms() - Wall0,
    Late = [Id || Id <- Unresolved, ets:lookup(ce, {escalated, Id}) =:= []],
    _ = Late =/= [] andalso
        catch swarm_mgr:escalate(swarm_mgr:whereis(Cluster), #{kind => conjunction_unresolved, sats => Late, tca_s => W}),
    run_to(T0 + (W - 120) * ?S),
    #{sim_ns := Tn} = swarm_clock:now(),
    Dt = (Tn - T0) / ?S,
    {ok, Ron, Von, _} = swarm_orbit:propagate(element(1, Obj), element(2, Obj), Dt),
    Actual = [begin
                  #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(Id)),
                  #{miss_m := M} = swarm_conjunction:closest({R, V}, {Ron, Von}, 0.0, 600.0, 5.0),
                  {Id, M}
              end || Id <- Members],
    Events = [E || {I, _} = E <- ets:tab2list(ce), is_binary(I)],
    %% this case's own approvals (the satellites' ids repeat from case to case)
    Approvals = [maps:with([instance, status, decided_by], A) || A <- eagent_approvals:list(#{status => all}),
                                                                 lists:member(maps:get(instance, A), Members),
                                                                 maps:get(requested_at, A, 0) >= CaseStart],
    %% whatever is still held when the case ends is withdrawn: it must not reach the next case
    [catch eagent_approvals:decide(maps:get(id, A), reject, <<"operator">>, <<"case ended">>)
     || A <- eagent_approvals:list(#{status => pending}), lists:member(maps:get(instance, A), Members)],
    R = #{case_name => Case, warning_h => W / 3600, threatened => Threat, cluster => Cluster,
          screening_hits => [maps:with([sat, miss_m], H) || H <- Hits],
          plan => maps:with([direction, dv_mps], Plan),
          requests_to_eagent => length([x || {_, {asked, _}} <- Events]),
          per_satellite => [per_sat(Id, Events, Actual, T0, maps:get(Id, Start)) || Id <- Members],
          approvals => count_by(fun(A) -> maps:get(status, A) end, Approvals),
          unresolved => Unresolved,
          escalations => catch maps:get(escalations, swarm_mgr:info(swarm_mgr:whereis(Cluster))),
          threatened_miss_m => #{without_maneuver => maps:get(miss_m, swarm_conjunction:closest(
                                     rv(maps:get(Threat, Start)), Obj, 0.0, float(W + 1800), 60.0)),
                                 actual => proplists:get_value(Threat, Actual)},
          cluster_actual_min_miss_m => lists:min([M || {_, M} <- Actual]),
          decided_at_sim_h => (Tdone - T0) / ?S / 3600, wall_s_until_decided => WallLoop / 1000,
          model_calls => maps:from_list([{K, counters:get(persistent_term:get(eo_model_calls), I)}
                                         || {I, K} <- lists:enumerate(eo_model:kinds())]),
          ok => Unresolved =:= [] andalso lists:min([M || {_, M} <- Actual]) >= ?TARGET_M * 0.95},
    io:format("== ~p: ~p~n", [Case, maps:with([unresolved, threatened_miss_m, cluster_actual_min_miss_m, ok, requests_to_eagent], R)]),
    swarm_clock:stop(),
    application:stop(swarm),
    [catch device_profiles:delete_profile(Id) || {Id, _} <- [{X, 0} || X <- Members]],
    R.

%% the manager asks the satellite's eagent to make its part of the plan
ask(Id, Cluster, Dir, D, Obj, T0, W, K) ->
    #{sim_ns := Now} = swarm_clock:now(),
    ets:insert(ce, {Id, {asked, #{n => K, sim_min => (Now - T0) / ?S / 60, direction => Dir, duration_s => D}}}),
    ets:insert(ce_busy, {Id, agent}),
    Msg = iolist_to_binary(io_lib:format(
        "CONJUNCTION sat=~s cluster=~s: a debris object will pass within ~p m of the cluster in ~.1f hours. "
        "The cluster manager's plan for this satellite: burn direction=~s duration_s=~.2f, as soon as possible. "
        "Check that the satellite can make it (battery, propellant) and send the burn command.",
        [Id, Cluster, round(?MISS0_M), (W - (Now - T0) / ?S) / 3600, Dir, D])),
    _ = Obj,
    spawn(fun() ->
        Tw = now_ms(),
        %% each request its own conversation: a new task must not inherit the history
        %% of an earlier one (the real model then reported an old request's command
        %% as pending instead of sending the new one)
        Conv = iolist_to_binary(io_lib:format("conj-~p-~p", [K, erlang:unique_integer([positive])])),
        Res = catch eagent_chat:chat(Id, Msg, #{requester => <<"cluster-manager">>, conversation => Conv}),
        #{sim_ns := Done} = swarm_clock:now(),
        ets:insert(ce, {Id, {agent_run, #{n => K, wall_ms => now_ms() - Tw, sim_min_done => (Done - T0) / ?S / 60,
                                          answer => answer(Res)}}}),
        ets:delete(ce_busy, Id)
    end).

%% the operator, the manager's checks, until resolved or the cut-off
loop(Case, Members, Cluster, Threat, Obj, T0, W, Seen, LastCheck) ->
    timer:sleep(250),
    #{sim_ns := Now} = swarm_clock:now(),
    Seen1 = operator(Case, Members, Threat, Now, Seen, T0),
    Cut = T0 + (W - ?CUTOFF_S) * ?S,
    case Now - LastCheck >= ?VERIFY_S * ?S orelse Now >= Cut of
        false -> loop(Case, Members, Cluster, Threat, Obj, T0, W, Seen1, LastCheck);
        true ->
            Dt = (Now - T0) / ?S,
            {ok, Ro, Vo, _} = swarm_orbit:propagate(element(1, Obj), element(2, Obj), Dt),
            Left = W - Dt,
            Status = [{Id, busy(Id), predicted(Id, {Ro, Vo}, Left)} || Id <- Members],
            %% a burn the owner rejected is a person's decision: not asked again, escalated
            Rejected = [Id || {Id, false, M} <- Status, M < ?TARGET_M * 0.98, rejected(Id)],
            [escalate_once(Cluster, Id, W) || Id <- Rejected],
            Short = [Id || {Id, false, M} <- Status, M < ?TARGET_M * 0.98, not lists:member(Id, Rejected)],
            Busy = [Id || {Id, true, _} <- Status],
            case {Short, Busy} of
                {[], []} -> Rejected;                                   %% resolved, but for the rejected
                _ when Now >= Cut -> lists:usort(Short ++ Busy ++ Rejected);   %% unresolved
                _ ->
                    [case swarm_avoid:plan(#{sats => [{Id, state(Id)}], object => {Ro, Vo}, tca_s => Left,
                                             target_m => ?TARGET_M, horizon_s => Left + 1800, step_s => 60.0}) of
                         {ok, #{direction := D, burns := [#{duration_s := Du}]}} ->
                             ask(Id, Cluster, D, Du, Obj, T0, W, 1 + length([x || {_, {asked, _}} <- ets:lookup(ce, Id)]));
                         {error, E} -> ets:insert(ce, {Id, {no_plan, E}})
                     end || Id <- Short],
                    loop(Case, Members, Cluster, Threat, Obj, T0, W, Seen1, Now)
            end
    end.

rejected(Id) -> [x || {_, {decided, #{decision := reject}}} <- ets:lookup(ce, Id)] =/= [].

escalate_once(Cluster, Id, W) ->
    case ets:lookup(ce, {escalated, Id}) of
        [] ->
            #{sim_ns := Now} = swarm_clock:now(),
            ets:insert(ce, {{escalated, Id}, Now}),
            catch swarm_mgr:escalate(swarm_mgr:whereis(Cluster),
                                     #{kind => conjunction_burn_rejected_by_owner, sats => [Id], tca_s => W});
        _ -> ok
    end.

busy(Id) ->
    ets:member(ce_busy, Id)
        orelse eagent_approvals:list(#{status => pending, instance => Id}) =/= []
        orelse maps:get(active_burn, sat_owner:physics_state(swarm:whereis(Id))) =/= undefined.

predicted(Id, Obj, Left) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(swarm:whereis(Id)),
    maps:get(miss_m, swarm_conjunction:closest({R, V}, Obj, 0.0, max(120.0, Left + 600), 60.0)).

%% the operator decides each held write once its delay has passed
operator(Case, Members, Threat, Now, Seen, T0) ->
    Pending = [A || A <- eagent_approvals:list(#{status => pending}), maps:get(kind, A) =:= <<"write">>,
                    lists:member(maps:get(instance, A), Members)],
    lists:foldl(fun(#{id := AId, instance := I}, S) ->
        First = maps:get(AId, S, Now),
        Delay = case Case of late -> 6 * 3600 * ?S; _ -> 2 * rate() * ?S end,
        case Now - First >= Delay of
            false -> S#{AId => First};
            true ->
                Decision = case Case =:= reject andalso I =:= Threat of true -> reject; false -> approve end,
                Res = catch eagent_approvals:decide(AId, Decision, <<"operator">>, <<"scripted">>),
                ets:insert(ce, {I, {decided, #{decision => Decision, sim_min => (Now - T0) / ?S / 60,
                                               waited_sim_min => (Now - First) / ?S / 60, result => short(Res)}}}),
                S#{AId => First}
        end
    end, Seen, Pending).

per_sat(Id, Events, Actual, T0, Start) ->
    Mine = [E || {I, E} <- Events, I =:= Id],
    #{propellant_kg := P} = sat_owner:physics_state(swarm:whereis(Id)),
    _ = T0,
    #{sat => Id, actual_miss_m => proplists:get_value(Id, Actual),
      propellant_used_g => (maps:get(propellant_kg, Start) - P) * 1000,
      asked => [X || {asked, X} <- Mine], agent_runs => [X || {agent_run, X} <- Mine],
      decisions => [X || {decided, X} <- Mine], no_plan => [X || {no_plan, X} <- Mine]}.

state(Id) ->
    L = swarm_limits:get(),
    #{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = sat_owner:physics_state(swarm:whereis(Id)),
    #{pos_m => R, vel_mps => V, mass_kg => M, propellant_kg => P, thrust_n => maps:get(thrust_n, L), isp_s => maps:get(isp_s, L)}.

rv(#{pos_m := R, vel_mps := V}) -> {R, V}.

debris(#{pos_m := R, vel_mps := V}, Tca, Miss, Angle) ->
    {ok, Rt, Vt, _} = swarm_orbit:propagate(R, V, Tca),
    U = swarm_orbit:unit(Rt),
    Vo = swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(math:cos(Angle), Vt),
                                         swarm_orbit:scale(math:sin(Angle), swarm_orbit:cross(U, Vt))),
                         swarm_orbit:scale(swarm_orbit:dot(U, Vt) * (1 - math:cos(Angle)), U)),
    {ok, Ro, Vo0, _} = swarm_orbit:propagate(swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)), Vo, -Tca),
    {Ro, Vo0}.

run_to(End) ->
    #{sim_ns := Now} = swarm_clock:now(),
    case Now >= End of
        true -> ok;
        false -> {ok, _} = swarm_clock:step(1), run_to(End)
    end.

answer({ok, #{reply := R}}) when is_binary(R) -> binary:part(R, 0, min(400, byte_size(R)));
answer(X) -> short(X).
short(X) -> B = iolist_to_binary(io_lib:format("~0p", [X])), binary:part(B, 0, min(300, byte_size(B))).
count_by(F, L) -> lists:foldl(fun(X, M) -> maps:update_with(F(X), fun(C) -> C + 1 end, 1, M) end, #{}, L).
now_ms() -> erlang:monotonic_time(millisecond).
jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X); is_pid(X); is_reference(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.
