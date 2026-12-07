%% ca_bench.erl
%% Collision avoidance for a cluster of 10 (Phase 3, swarm_conjunction and
%% swarm_avoid). Each case, on a fresh constellation of N satellites:
%%
%%  1. a debris object (no thrust, two-body) is placed to pass Miss0 metres from
%%     one satellite of a cluster, Warning seconds from now, crossing its path
%%  2. screening: every satellite against the object, over the warning time
%%  3. plan: one delta-v for the whole cluster (swarm_avoid), checked against the
%%     cluster itself and the other satellites of its plane
%%  4. the cluster's manager commands each burn (its own id and epoch); each one
%%     goes through the satellite's checks and the Safety Validator. A refused
%%     burn is planned again for that satellite from its current state and sent
%%     again every 20 simulated minutes, until 30 minutes before the closest
%%     approach; then the conjunction is unresolved and escalated to the manager
%%  5. the clock runs to just before the closest approach; the miss distance is
%%     measured from the satellites' actual states (what the physics made of the
%%     burns), not from the plan
%%  6. after the pass, the opposite burn stops the drift; the offset from where
%%     the satellite would have been without any maneuver is measured
%%
%% Cases: nominal (24 h warning), short (2 h), propulsion (the threatened
%% satellite's thruster has failed), battery (its battery is below the burn's
%% needs when the burns are commanded; it recovers in sunlight).
-module(ca_bench).
-export([main/1]).

-define(S, 1_000_000_000).
-define(STEP_S, 30).
-define(TARGET_M, 2000.0).
-define(MISS0_M, 200.0).
-define(RETRY_STEPS, 40).            %% 20 simulated minutes
-define(CUTOFF_S, 1800).             %% no new burns in the last 30 minutes

main([Out, NArg | Cases]) ->
    N = list_to_integer(NArg),
    R = [run(N, list_to_atom(C)) || C <- Cases],
    ok = file:write_file(Out, json:encode(jsonable(#{satellites => N, target_m => ?TARGET_M,
                                                     initial_miss_m => ?MISS0_M, cases => R}))),
    io:format("report: ~s~n", [Out]).

warning(short) -> 2 * 3600;
warning(_) -> 24 * 3600.

run(N, Case) ->
    W = warning(Case),
    {ok, _} = application:ensure_all_started(swarm),
    %% planes per shell: a cluster of 10 needs at least 10 satellites in a plane
    Planes = list_to_integer(os:getenv("SSE_PLANES_PER_SHELL", "72")),
    {ok, _} = swarm_provision:run(#{target => N, planes_per_shell => Planes}),
    {ok, C} = swarm_clock:start_link(#{run_id => atom_to_binary(Case), step_ns => ?STEP_S * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    #{sim_ns := T0} = swarm_clock:now(),
    %% the first cluster of shell S1 with 10 satellites
    ByCluster = maps:groups_from_list(fun(Id) -> maps:get(cluster_mgr, sat_owner:status(swarm:whereis(Id))) end,
                                      lists:sort([Id || {Id, _} <- ets:tab2list(swarm_owners)])),
    {Cluster, Members} = hd(lists:sort([{Cl, lists:sort(Ms)} || {Cl, Ms} <- maps:to_list(ByCluster),
                                                              length(Ms) =:= 10, binary:match(Cl, <<"c-S1-">>) =/= nomatch])),
    PlanePrefix = binary:part(hd(Members), 0, byte_size(hd(Members)) - 5),
    Threat = lists:nth(5, Members),
    L = swarm_limits:get(),
    State = fun(Id) ->
        #{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = sat_owner:physics_state(swarm:whereis(Id)),
        #{pos_m => R, vel_mps => V, mass_kg => M, propellant_kg => P,
          thrust_n => maps:get(thrust_n, L), isp_s => maps:get(isp_s, L)}
    end,
    Start = maps:from_list([{Id, State(Id)} || Id <- Members]),
    Obj = debris(maps:get(Threat, Start), float(W), ?MISS0_M, 0.9),
    %% 2. screening
    All = [{Id, R, V} || {Id, _} <- ets:tab2list(swarm_owners),
                         #{pos_m := R, vel_mps := V} <- [sat_owner:physics_state(swarm:whereis(Id))]],
    Ts = now_ms(),
    {Hits, Filter} = swarm_conjunction:screen(All, Obj, float(W + 3600), 5000.0, 60.0),
    ScreenMs = now_ms() - Ts,
    Plane = [{Id, R, V} || {Id, R, V} <- All, binary:match(Id, PlanePrefix) =/= nomatch,
                           not lists:member(Id, Members)],
    %% 3. plan
    Tp = now_ms(),
    PlanReq = #{sats => [{Id, maps:get(Id, Start)} || Id <- Members], object => Obj, tca_s => float(W),
                target_m => ?TARGET_M, horizon_s => float(W + 1800), step_s => 60.0, others => Plane},
    Plan = swarm_avoid:plan(PlanReq),
    PlanMs = now_ms() - Tp,
    %% faults
    case Case of
        propulsion -> ok = sat_owner:inject_fault(swarm:whereis(Threat), propulsion);
        battery -> ok = sat_owner:telemetry_sync(swarm:whereis(Threat), #{sim_ns => T0, battery_wh => 405.0});
        _ -> ok
    end,
    %% 4. commands
    Burns = case Plan of {ok, #{burns := B, direction := Dir0}} -> [{maps:get(sat, X), Dir0, maps:get(duration_s, X)} || X <- B]; _ -> [] end,
    First = [{Id, burn(Id, Cluster, Dir, D)} || {Id, Dir, D} <- Burns],
    %% a refusal that waiting cannot change (a failed thruster, a burn beyond the
    %% limits) is escalated at once; the others are retried
    Permanent = [Id || {Id, {S, Rs}} <- First, S =/= accepted, permanent(Rs)],
    Pending0 = [Id || {Id, {S, _}} <- First, S =/= accepted, not lists:member(Id, Permanent)],
    _ = Permanent =/= [] andalso
        catch swarm_mgr:escalate(swarm_mgr:whereis(Cluster),
                                 #{kind => conjunction_unresolved, sats => Permanent, tca_s => W, at_s => 0}),
    %% 5. run to just before the closest approach, retrying refused burns
    End = T0 + (W - 120) * ?S,
    {Retries, Pending1} = run_until(End, Pending0, Cluster, Obj, T0, W, State, [], 0),
    Pending = Permanent ++ Pending1,
    #{sim_ns := Tn} = swarm_clock:now(),
    Dt = (Tn - T0) / ?S,
    {ok, Ron, Von, _} = swarm_orbit:propagate(element(1, Obj), element(2, Obj), Dt),
    Actual = [begin
                  #{pos_m := R, vel_mps := V, active_burn := AB} = sat_owner:physics_state(swarm:whereis(Id)),
                  #{miss_m := M, tca_s := Tc} = swarm_conjunction:closest({R, V}, {Ron, Von}, 0.0, 600.0, 5.0),
                  #{sat => Id, actual_miss_m => M, tca_s => Dt + Tc, burning_at_tca => AB =/= undefined}
              end || Id <- Members],
    _ = Pending1 =/= [] andalso
        catch swarm_mgr:escalate(swarm_mgr:whereis(Cluster),
                                 #{kind => conjunction_unresolved, sats => Pending1, tca_s => W, at_s => W - ?CUTOFF_S}),
    %% 6. after the pass: stop the drift, measure the offset from the unmanoeuvred orbit
    run_steps(10),
    Stops = [{Id, burn(Id, Cluster, opposite(Dir), D)} || {Id, Dir, D} <- Burns, not lists:member(Id, Pending)],
    MaxD = lists:max([0.0 | [D || {_, _, D} <- Burns]]),
    run_steps(ceil(MaxD / ?STEP_S) + 4),
    #{sim_ns := Te} = swarm_clock:now(),
    Offsets = [begin
                   #{pos_m := R0, vel_mps := V0} = maps:get(Id, Start),
                   {ok, Rr, _, _} = swarm_orbit:propagate(R0, V0, (Te - T0) / ?S),
                   #{pos_m := R, propellant_kg := P} = sat_owner:physics_state(swarm:whereis(Id)),
                   #{sat => Id, offset_from_slot_km => swarm_orbit:norm(swarm_orbit:sub(R, Rr)) / 1000,
                     propellant_used_kg => maps:get(propellant_kg, maps:get(Id, Start)) - P}
               end || Id <- Members],
    Esc = catch maps:get(escalations, swarm_mgr:info(swarm_mgr:whereis(Cluster))),
    ThreatActual = hd([A || #{sat := S} = A <- Actual, S =:= Threat]),
    R = #{case_name => Case, warning_h => W / 3600, threatened => Threat, cluster => Cluster,
          screening => #{ms => ScreenMs, satellites => length(All), hits => [maps:with([sat, miss_m, tca_s], H) || H <- Hits],
                         filter => Filter},
          plan => #{ms => PlanMs, result => plan_summary(Plan)},
          commands => [#{sat => Id, status => S, reasons => Rs} || {Id, {S, Rs}} <- First],
          retries => lists:reverse(Retries),
          unresolved => Pending,
          escalated_at_once => Permanent,
          escalations => Esc,
          threatened_miss_m => #{without_maneuver => miss_without(maps:get(Threat, Start), Obj, W),
                                 actual => maps:get(actual_miss_m, ThreatActual)},
          cluster_actual_min_miss_m => lists:min([M || #{actual_miss_m := M} <- Actual]),
          actual => Actual,
          drift_stop_commands => [#{sat => Id, status => S} || {Id, {S, _}} <- Stops],
          after_pass => Offsets,
          ok => Pending =:= [] andalso lists:min([M || #{actual_miss_m := M} <- Actual]) >= ?TARGET_M * 0.9},
    io:format("== ~p: ~p~n", [Case, maps:with([case_name, unresolved, threatened_miss_m, cluster_actual_min_miss_m, ok], R)]),
    swarm_clock:stop(),
    application:stop(swarm),
    R.

%% the object: at Tca it is Miss metres radially above the satellite, its
%% velocity the satellite's turned by Angle about the radial; returned as its state now
debris(#{pos_m := R, vel_mps := V}, Tca, Miss, Angle) ->
    {ok, Rt, Vt, _} = swarm_orbit:propagate(R, V, Tca),
    U = swarm_orbit:unit(Rt),
    Vo = swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(math:cos(Angle), Vt),
                                         swarm_orbit:scale(math:sin(Angle), swarm_orbit:cross(U, Vt))),
                         swarm_orbit:scale(swarm_orbit:dot(U, Vt) * (1 - math:cos(Angle)), U)),
    {ok, Ro, Vo0, _} = swarm_orbit:propagate(swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)), Vo, -Tca),
    {Ro, Vo0}.

miss_without(#{pos_m := R, vel_mps := V}, Obj, W) ->
    maps:get(miss_m, swarm_conjunction:closest({R, V}, Obj, 0.0, float(W + 1800), 60.0)).

%% the cluster manager's burn command
burn(Id, Cluster, Dir, D) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("avoid-~s-~p", [Id, erlang:unique_integer([positive])])),
    case sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn, source_id => Cluster,
                                  source_epoch => E, expected_state_version => V, deadline_sim_ns => Now + 600 * ?S,
                                  payload => #{direction => Dir, duration_s => D, start_ns => Now}}) of
        {Status, Out} -> {Status, maps:get(reason_codes, Out, [])}
    end.

permanent(Reasons) ->
    lists:any(fun(R) -> lists:member(R, [propulsion_fault, delta_v_exceeds_limit, burn_too_long, propellant_reserve]) end,
              Reasons).

opposite(prograde) -> retrograde;
opposite(retrograde) -> prograde.

run_until(End, Pending, Cluster, Obj, T0, W, State, Retries, K) ->
    #{sim_ns := Before} = swarm_clock:now(),
    case Before >= End of
        true -> {Retries, Pending};
        false ->
            {ok, _} = swarm_clock:step(1),
            %% the satellites' states are read after the step: the object must be
            %% propagated to the same time (it was 30 s behind them: a retry then
            %% planned against an object some 225 km from where it was)
            #{sim_ns := Now} = swarm_clock:now(),
            Cut = T0 + (W - ?CUTOFF_S) * ?S,
            case Pending =/= [] andalso (K + 1) rem ?RETRY_STEPS =:= 0 andalso Now < Cut of
                false -> run_until(End, Pending, Cluster, Obj, T0, W, State, Retries, K + 1);
                true ->
                    Dt = (Now - T0) / ?S,
                    {ok, Ro, Vo, _} = swarm_orbit:propagate(element(1, Obj), element(2, Obj), Dt),
                    Tried = [{Id, retry(Id, Cluster, State(Id), {Ro, Vo}, W - Dt)} || Id <- Pending],
                    Left = [Id || {Id, #{status := S}} <- Tried, S =/= accepted],
                    run_until(End, Left, Cluster, Obj, T0, W, State,
                              [#{sim_h => Dt / 3600, tried => [maps:merge(#{sat => Id}, X) || {Id, X} <- Tried]} | Retries],
                              K + 1)
            end
    end.

%% a refused burn, planned again for its satellite alone from where it is now
retry(Id, Cluster, St, Obj, Left) ->
    case swarm_avoid:plan(#{sats => [{Id, St}], object => Obj, tca_s => Left, target_m => ?TARGET_M,
                            horizon_s => Left + 1800, step_s => 60.0}) of
        {ok, #{direction := Dir, burns := [#{duration_s := D}], dv_mps := Dv}} ->
            {S, Rs} = burn(Id, Cluster, Dir, D),
            #{status => S, reasons => Rs, dv_mps => Dv};
        {error, E} -> #{status => no_plan, reasons => [E]}
    end.

run_steps(0) -> ok;
run_steps(K) -> {ok, _} = swarm_clock:step(1), run_steps(K - 1).

plan_summary({ok, P}) ->
    maps:merge(maps:with([direction, dv_mps, cluster_min_distance_before_m, cluster_min_distance_after_m,
                          new_conjunctions], P),
               #{burn_s => lists:max([D || #{duration_s := D} <- maps:get(burns, P)]),
                 propellant_kg_each => lists:max([K || #{kg := K} <- maps:get(propellant_kg, P)]),
                 predicted_min_miss_m => lists:min([M || #{miss_after_m := M} <- maps:get(predicted, P)])});
plan_summary({error, E}) -> #{error => E}.

now_ms() -> erlang:monotonic_time(millisecond).
jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X); is_pid(X); is_reference(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(X) -> X.
