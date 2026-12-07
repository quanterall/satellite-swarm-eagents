%% swarm_avoid.erl
%% A collision-avoidance maneuver for a whole cluster (Phase 3): pure and
%% deterministic, it plans; the cluster's manager commands the burns, and every
%% burn passes the satellite's own checks and the Safety Validator.
%%
%% plan(#{sats, object, tca_s, target_m, horizon_s, step_s, others}) with
%%   sats     [{Id, #{pos_m, vel_mps, mass_kg, propellant_kg, thrust_n, isp_s}}]  the cluster, now
%%   object   {R, V} now
%%   others   satellites near the cluster, now: [{Id, R, V}] or [{Id, State}] (as sats).
%%            The plan must not bring the cluster within target_m of them
%%            (coordination between clusters): of the maneuvers that clear the object
%%            the cheapest that creates no new conjunction is taken. When every one
%%            would, the cheapest is taken and the neighbours it would come close to
%%            (those given with a full state) join it: the same burn at the same
%%            moment, so the cluster and they move together (`yield`); the plan is
%%            checked again with them moved.
%% Every satellite of the cluster burns the same delta-v along its velocity
%% (prograde or retrograde), starting now, so all change their period alike and
%% keep their spacing. In low orbit the along-track drift grows about
%% 3 * dv * t, so early warning makes it cheap. The delta-v is the least, found
%% by doubling then bisection, for which every satellite of the cluster passes
%% the object by at least target_m, each predicted with the burn integrated by
%% swarm_physics and the coast after it screened (swarm_conjunction). Of the two
%% directions the one needing less delta-v is taken.
%%
%% delay_s (default 0): the burns start that long from now (an owner agent's run
%% and its approval): the satellites coast until then, and the plan is made for it.
%%
%% {ok, Plan} | {error, {no_safe_maneuver, Best}}: no delta-v up to the longest
%% burn the policy allows, and that ends two steps before the closest approach,
%% clears the object (too little warning).
-module(swarm_avoid).

-export([plan/1, predict/4, predict/5]).

-define(DV0, 0.001).             %% first delta-v tried, m/s
-define(BISECT, 12).

plan(#{sats := Sats, object := Obj, tca_s := Tca, target_m := Target, horizon_s := H} = Req) ->
    Step = maps:get(step_s, Req, 60.0),
    Others = maps:get(others, Req, []),
    MaxBurn = maps:get(max_burn_s, swarm_safety:policy()),
    %% the longest burn allowed, for the heaviest, weakest satellite of the cluster;
    %% and every burn ends two steps before the closest approach: a burn still
    %% running when the object passes cannot be judged by the coast after it
    Delay = float(maps:get(delay_s, Req, 0.0)),
    Latest = Tca - 2 * Step - Delay,
    MaxDv = lists:min([min(MaxBurn, Latest) * T / M || {_, #{mass_kg := M, thrust_n := T}} <- Sats]),
    Before = [{Id, maps:get(miss_m, swarm_conjunction:closest(rv(S), Obj, 0.0, H, Step))} || {Id, S} <- Sats],
    MissAfter = fun(Dir, Dv) -> lists:min([miss_after(S, Obj, Dir, Dv, H, Step, Delay) || {_, S} <- Sats]) end,
    Tries = [{Dir, search(fun(Dv) -> MissAfter(Dir, Dv) end, Target, MaxDv)} || Dir <- [prograde, retrograde]],
    case lists:sort([{Dv, Dir} || {Dir, {ok, Dv}} <- Tries, MaxDv > 0]) of
        [] when MaxDv =< 0 ->
            {error, {no_safe_maneuver, #{best_miss_m => lists:min([B || {_, B} <- Before]), direction => none,
                                         max_dv_mps => 0.0, tca_s => Tca}}};
        [] ->
            Best = lists:max([{MissAfter(Dir, MaxDv), Dir} || Dir <- [prograde, retrograde]]),
            {error, {no_safe_maneuver, #{best_miss_m => element(1, Best), direction => element(2, Best),
                                         max_dv_mps => MaxDv, tca_s => Tca}}};
        Cands ->
            Moved0 = fun(Dir0, Dv0) -> [{Id, predict(S, Dir0, Dv0, Step, Delay)} || {Id, S} <- Sats] end,
            OthersRV = [other_rv(O) || O <- Others],
            %% passes already below the target without any maneuver are not the
            %% maneuver's doing (the screening's business): only those it creates count
            Already = already_close(Sats, OthersRV, H, Target, Step),
            Checked = [{Dv0, Dir0, new_conjunctions(Moved0(Dir0, Dv0), OthersRV, H, Target, Step, Already)}
                       || {Dv0, Dir0} <- Cands],
            {Dv, Dir, Yield, Rejected} =
                case [C || {_, _, []} = C <- Checked] of
                    [{Dv1, Dir1, []} | _] -> {Dv1, Dir1, [], [#{direction => D2, dv_mps => V2, conflicts => C2}
                                                              || {V2, D2, C2} <- Checked, C2 =/= []]};
                    [] ->
                        [{Dv1, Dir1, Conf} | _] = Checked,
                        Full = maps:from_list([{Id, St} || {Id, St} <- Others, is_map(St)]),
                        {Dv1, Dir1, lists:usort([O || #{other := O} <- Conf, is_map_key(O, Full)]),
                         [#{direction => D2, dv_mps => V2, conflicts => C2} || {V2, D2, C2} <- Checked]}
                end,
            Moved = Moved0(Dir, Dv),
            %% the neighbours that join, moved the same way: are they clear of the cluster now?
            YieldStates = [{Id, St} || {Id, St} <- Others, is_map(St), lists:member(Id, Yield)],
            MovedOthers = [{Id, R1, V1} || {Id, St} <- YieldStates,
                                           {D, {R0, V0}} <- [predict(St, Dir, Dv, Step, Delay)],
                                           {ok, R1, V1, _} <- [swarm_orbit:propagate(R0, V0, -D)]]
                          ++ [O || {Id, _, _} = O <- OthersRV, not lists:member(Id, Yield)],
            {ok, #{direction => Dir, dv_mps => Dv, tca_s => Tca, target_m => Target, delay_s => Delay,
                   burns => [#{sat => Id, duration_s => burn_s(S, Dv)} || {Id, S} <- Sats],
                   propellant_kg => [#{sat => Id, kg => propellant(S, Dv)} || {Id, S} <- Sats],
                   predicted => [#{sat => Id, miss_before_m => B, miss_after_m => miss_after(S, Obj, Dir, Dv, H, Step, Delay)}
                                 || {{Id, S}, {Id, B}} <- lists:zip(Sats, Before)],
                   cluster_min_distance_before_m => cluster_min([{Id, 0.0, rv(S)} || {Id, S} <- Sats], H, Step),
                   cluster_min_distance_after_m => cluster_min(Moved, H, Step),
                   new_conjunctions => new_conjunctions(Moved, MovedOthers, H, Target, Step, Already),
                   yield => [#{sat => Id, duration_s => burn_s(St, Dv)} || {Id, St} <- YieldStates],
                   rejected => Rejected}}
    end.

%% The least dv in (0, MaxDv] with F(dv) >= Target: doubling, then bisection.
search(F, Target, MaxDv) ->
    case grow(F, Target, ?DV0, MaxDv) of
        {ok, Lo, Hi} -> {ok, bisect(F, Target, Lo, Hi, ?BISECT)};
        error -> error
    end.

grow(F, Target, Dv, MaxDv) ->
    D = min(Dv, MaxDv),
    case F(D) >= Target of
        true -> {ok, D / 2, D};
        false when D >= MaxDv -> error;
        false -> grow(F, Target, Dv * 2, MaxDv)
    end.

bisect(_, _, _, Hi, 0) -> Hi;
bisect(F, Target, Lo, Hi, K) ->
    Mid = (Lo + Hi) / 2,
    case F(Mid) >= Target of
        true -> bisect(F, Target, Lo, Mid, K - 1);
        false -> bisect(F, Target, Mid, Hi, K - 1)
    end.

%% The satellite after its burn: {BurnEnd_s, {R, V}} (the burn integrated by the
%% physics), the burn starting Delay seconds from now (coasting until then).
predict(S, Dir, Dv, Step) -> predict(S, Dir, Dv, Step, 0.0).

predict(#{mass_kg := M, propellant_kg := P, thrust_n := T, isp_s := Isp} = S, Dir, Dv, _Step, Delay) ->
    D0 = burn_s(S, Dv),
    {ok, R0, V0, _} = swarm_orbit:propagate(maps:get(pos_m, S), maps:get(vel_mps, S), Delay),
    Res = swarm_physics:advance(#{sat_id => <<"plan">>, state_version => 0, from_ns => 0, to_ns => max(1, round(D0 * 1.0e9)),
                                  state => #{pos_m => R0, vel_mps => V0,
                                             mass_kg => M, propellant_kg => P},
                                  burn => #{start_ns => 0, end_ns => max(1, round(D0 * 1.0e9)), thrust_n => T,
                                            isp_s => Isp, direction => Dir}}),
    #{state := #{pos_m := R1, vel_mps := V1}} = Res,
    {Delay + D0, {R1, V1}}.

miss_after(S, {Ro, Vo}, Dir, Dv, H, Step, Delay) ->
    {D, RV} = predict(S, Dir, Dv, Step, Delay),
    {ok, Ro1, Vo1, _} = swarm_orbit:propagate(Ro, Vo, D),
    maps:get(miss_m, swarm_conjunction:closest(RV, {Ro1, Vo1}, 0.0, max(Step, H - D), Step)).

burn_s(#{mass_kg := M, thrust_n := T}, Dv) -> M * Dv / T.

%% Tsiolkovsky: what the burn uses
propellant(#{mass_kg := M, isp_s := Isp}, Dv) -> M * (1 - math:exp(-Dv / (Isp * 9.80665))).

rv(#{pos_m := R, vel_mps := V}) -> {R, V}.

%% The least distance between any two satellites of the cluster over the
%% horizon, sampled every Step from the latest burn end ({Delay, {R, V}} each).
cluster_min(Moved, H, Step) ->
    T0 = lists:max([D || {_, {D, _}} <- Moved] ++ [D || {_, D, _} <- Moved]),
    States = [case X of {Id, {D, RV}} -> {Id, D, RV}; {Id, D, RV} -> {Id, D, RV} end || X <- Moved],
    Ts = [T0 + I * Step || I <- lists:seq(0, max(1, floor((H - T0) / Step)))],
    Pairs = [{A, B} || {IA, _, _} = A <- States, {IB, _, _} = B <- States, IA < IB],
    lists:min([infinity | [dist(A, B, T) || {A, B} <- Pairs, T <- Ts]]).

dist({_, Da, {Ra, Va}}, {_, Db, {Rb, Vb}}, T) ->
    {ok, A, _, _} = swarm_orbit:propagate(Ra, Va, T - Da),
    {ok, B, _, _} = swarm_orbit:propagate(Rb, Vb, T - Db),
    swarm_orbit:norm(swarm_orbit:sub(A, B)).

other_rv({Id, R, V}) -> {Id, R, V};
other_rv({Id, #{pos_m := R, vel_mps := V}}) -> {Id, R, V}.

%% the pairs {Sat, Other} already passing within Target with no maneuver
already_close(Sats, Others, H, Target, Step) ->
    [{Id, O} || {Id, S} <- Sats, {O, Ro, Vo} <- Others,
                maps:get(miss_m, swarm_conjunction:closest(rv(S), {Ro, Vo}, 0.0, H, Step)) < Target].

%% Satellites near the cluster that the moved cluster would pass within Target of,
%% where it would not have without the maneuver.
new_conjunctions(Moved, Others, H, Target, Step, Already) ->
    [#{sat => Id, other => O, miss_m => M, tca_s => D + Tc}
     || {Id, {D, RV}} <- Moved, {O, Ro, Vo} <- Others, not lists:member({Id, O}, Already),
        {ok, Ro1, Vo1, _} <- [swarm_orbit:propagate(Ro, Vo, D)],
        #{miss_m := M, tca_s := Tc} <- [swarm_conjunction:closest(RV, {Ro1, Vo1}, 0.0, max(Step, H - D), Step)],
        M < Target].
