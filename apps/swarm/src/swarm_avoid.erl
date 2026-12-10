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
%% t0_s: the simulation time of the states given (seconds since the run's start), for the
%% perturbation modes whose force depends on the time (the geopotential: the Earth turns
%% under the orbit; swarm_perturb:timed/1). Without it those modes are refused.
%%
%% delay_s (default 0): the burns start that long from now (an owner agent's run
%% and its approval): the satellites coast until then, and the plan is made for it.
%%
%% keep_tiers (default [[]]): the satellites' other passes the maneuver must keep
%% clear, in tiers tried in turn: [[#{sat, object, rv, target_m}]], rv the other
%% object now. A satellite threatened by several objects, its own or a joined
%% escape's, gets one escape for all of them: the delta-v is searched for the
%% least miss over the object and every pass of the tier (each against its own
%% target). The first tier with a safe maneuver is taken (the plan's kept_passes
%% says how many passes it kept); the conjunction manager gives every open pass,
%% then those already made safe, then none. When only the empty tier has a safe
%% maneuver, that one keeps the object clear by giving up the satellite's other
%% passes (a pass made safe before can be brought back to a few hundred metres).
%% So then the compromise of the first tier is taken instead, if it exists: the
%% maneuver, on a grid of delta-v up to the largest allowed, whose worst miss over
%% the object and the passes is the largest (the plan's compromise_m, below the
%% target), and only if that is farther than the empty tier's own worst.
%% join_keep (default []): the neighbours' passes already made safe, in the same
%% form: a neighbour joins an escape only if these stay clear, whatever tier the
%% plan took.
%%
%% {ok, Plan} | {error, {no_safe_maneuver, Best}}: no delta-v up to the longest
%% burn the policy allows, and that ends two steps before the closest approach,
%% clears the object (too little warning).
-module(swarm_avoid).

-export([plan/1, predict/4, predict/5, predict/6]).

-define(DV0, 0.001).             %% first delta-v tried, m/s
-define(BISECT, 12).

plan(Req) ->
    tiers(Req, maps:get(keep_tiers, Req, [[]])).

tiers(Req, [Keep]) -> plan_keeping(Req, Keep);
tiers(Req, [Keep | _] = Tiers) when Keep =/= [] ->
    case try_tiers(Req, Tiers) of
        {ok, _} = Ok -> Ok;
        {dropped, Dropped} ->
            %% only by giving up the satellites' other passes: the first tier's compromise,
            %% if its worst is farther than the escape that gives them up
            case plan_keeping(Req#{compromise => true}, Keep) of
                {ok, #{compromise_m := C} = P} ->
                    case worst_with(Req, Keep, Dropped) of
                        W when C > W -> {ok, P#{dropped_worst_m => W}};
                        _ -> Dropped
                    end;
                _ -> Dropped
            end
    end;
tiers(Req, [_ | More]) -> tiers(Req, More).

%% the tiers with passes in turn, then the empty one: {ok, Plan} of a tier with passes,
%% or {dropped, Result} of the empty one
try_tiers(Req, [[]]) -> {dropped, plan_keeping(Req, [])};
try_tiers(Req, [Keep | More]) ->
    case plan_keeping(Req, Keep) of
        {ok, _} = Ok -> Ok;
        {error, _} -> try_tiers(Req, More)
    end.

%% the worst miss, over the object and the passes Keep, of the escape the empty tier
%% found (its own target for each, scaled to the plan's)
worst_with(Req, Keep, {ok, #{direction := Dir, dv_mps := Dv}}) ->
    {ok, #{compromise_m := W}} = plan_keeping(Req#{compromise => true, fixed => {Dir, Dv}}, Keep),
    W;
worst_with(_, _, _) -> 0.0.

plan_keeping(#{sats := Sats, object := Obj, tca_s := Tca, target_m := Target, horizon_s := H} = Req, Keep) ->
    Step = maps:get(step_s, Req, 60.0),
    T0 = t0(Req),
    Others = maps:get(others, Req, []),
    MaxBurn = maps:get(max_burn_s, ese_safety:policy()),
    %% the longest burn allowed, for the heaviest, weakest satellite of the cluster;
    %% and every burn ends two steps before the closest approach: a burn still
    %% running when the object passes cannot be judged by the coast after it
    Delay = float(maps:get(delay_s, Req, 0.0)),
    Latest = Tca - 2 * Step - Delay,
    MaxDv = lists:min([min(MaxBurn, Latest) * T / M || {_, #{mass_kg := M, thrust_n := T}} <- Sats]),
    %% the object's trajectory once, on a grid of Step (each try compares with it: with the
    %% perturbations on, predicting it again for every try and satellite made a plan take
    %% tens of seconds)
    Grid = max(1, ceil(H / Step)),
    ObjTraj = swarm_conjunction:trajectory(Obj, 0.0, Grid * Step, Step, T0),
    Before = [{Id, maps:get(miss_m, swarm_conjunction:closest_traj(swarm_conjunction:trajectory(rv(S), 0.0, Grid * Step, Step, T0), ObjTraj))}
              || {Id, S} <- Sats],
    MissOf = fun(S, Dir, Dv) -> miss_after(S, ObjTraj, Dir, Dv, Step, Delay, T0) end,
    %% the other passes to keep clear, each object's trajectory once
    KeepTraj = [{KSat, KObj, swarm_conjunction:trajectory(KRv, 0.0, Grid * Step, Step, T0), KT}
                || #{sat := KSat, object := KObj, rv := KRv, target_m := KT} <- Keep],
    %% a satellite's least miss over the object and its passes to keep, each scaled to
    %% this plan's target
    MissAll = fun({Id, S}, Dir, Dv) ->
                  P = predict(S, Dir, Dv, Step, Delay, T0),
                  lists:min([maps:get(miss_m, against(P, ObjTraj)) |
                             [maps:get(miss_m, against(P, KT)) * Target / KTgt || {KId, _, KT, KTgt} <- KeepTraj, KId =:= Id]])
              end,
    MissAfter = fun(Dir, Dv) -> lists:min([MissAll(S, Dir, Dv) || S <- Sats]) end,
    %% the delta-v searched on the satellite passing closest (one satellite per try, not
    %% the cluster), then checked for the whole cluster and raised by a quarter while one
    %% falls short (at most six times); failing that, searched on the whole cluster
    {Closest, _} = hd(lists:keysort(2, Before)),
    First = {Closest, proplists:get_value(Closest, Sats)},
    Tries = case maps:get(fixed, Req, undefined) of
        {FDir, FDv} -> [{FDir, {ok, FDv}}];
        undefined ->
            [{Dir, case search(fun(Dv) -> MissAll(First, Dir, Dv) end, Target, MaxDv) of
                       {ok, Dv0} ->
                           case whole(MissAfter, Dir, Dv0, Target, MaxDv, 6) of
                               {ok, _} = Ok -> Ok;
                               error -> search(fun(Dv) -> MissAfter(Dir, Dv) end, Target, MaxDv)
                           end;
                       error -> error
                   end} || Dir <- [prograde, retrograde]]
    end,
    %% a compromise: when no delta-v reaches the target, the one whose worst miss is the
    %% largest (on a grid up to the largest allowed), if it is farther than no maneuver
    Compromise = case {maps:get(compromise, Req, false), [x || {_, {ok, _}} <- Tries]} of
        {true, []} when MaxDv > 0 ->
            {BestM, BestDv, BestDir} = lists:max([{MissAfter(D, MaxDv * math:pow(2, -K / 2)), MaxDv * math:pow(2, -K / 2), D}
                                                  || D <- [prograde, retrograde], K <- lists:seq(0, 20)]),
            case BestM > MissAfter(prograde, 1.0e-6) of
                true -> {BestDv, BestDir, BestM};
                false -> none
            end;
        {true, _} when map_get(fixed, Req) =/= undefined ->
            {FDir2, FDv2} = maps:get(fixed, Req), {FDv2, FDir2, MissAfter(FDir2, FDv2)};
        _ -> none
    end,
    Found = case Compromise of
        {CDv, CDir, _} -> [{CDv, CDir}];
        none -> lists:sort([{Dv, Dir} || {Dir, {ok, Dv}} <- Tries, MaxDv > 0])
    end,
    case Found of
        [] when MaxDv =< 0 ->
            {error, {no_safe_maneuver, #{best_miss_m => lists:min([B || {_, B} <- Before]), direction => none,
                                         max_dv_mps => 0.0, tca_s => Tca}}};
        [] ->
            Best = lists:max([{MissAfter(Dir, MaxDv), Dir} || Dir <- [prograde, retrograde]]),
            {error, {no_safe_maneuver, #{best_miss_m => element(1, Best), direction => element(2, Best),
                                         max_dv_mps => MaxDv, tca_s => Tca}}};
        Cands ->
            Moved0 = fun(Dir0, Dv0) -> [{Id, predict(S, Dir0, Dv0, Step, Delay, T0)} || {Id, S} <- Sats] end,
            OthersRV = [other_rv(O) || O <- Others],
            %% every neighbour's trajectory once (compared with each candidate's)
            Traj = fun(RV) -> swarm_conjunction:trajectory(RV, 0.0, Grid * Step, Step, T0) end,
            OthersTraj = [{O, Traj({Ro, Vo})} || {O, Ro, Vo} <- OthersRV],
            %% passes already below the target without any maneuver are not the
            %% maneuver's doing (the screening's business): only those it creates count
            Already = already_close([{Id, Traj(rv(S))} || {Id, S} <- Sats], OthersTraj, Target),
            Checked = [{Dv0, Dir0, new_conjunctions(Moved0(Dir0, Dv0), OthersTraj, Target, Already)}
                       || {Dv0, Dir0} <- Cands],
            {Dv, Dir, Yield, Rejected} =
                case [C || {_, _, []} = C <- Checked] of
                    [{Dv1, Dir1, []} | _] -> {Dv1, Dir1, [], [#{direction => D2, dv_mps => V2, conflicts => C2}
                                                              || {V2, D2, C2} <- Checked, C2 =/= []]};
                    [] ->
                        %% every escape comes close to another satellite: the cheapest whose
                        %% satellites in the way can all join (those given with their full state;
                        %% one whose manager refused is given as {Id, R, V}); failing that, the
                        %% one whose closest new approach is farthest (reported, not hidden)
                        Full = maps:from_list([{Id, St} || {Id, St} <- Others, is_map(St)]),
                        %% a neighbour joins only if its passes already made safe stay clear
                        JoinKeep = [{KSat, KObj, swarm_conjunction:trajectory(KRv, 0.0, Grid * Step, Step, T0), KT}
                                    || #{sat := KSat, object := KObj, rv := KRv, target_m := KT} <- maps:get(join_keep, Req, [])],
                        Keeps = fun(O, Dir0, Dv0) ->
                                    P = predict(maps:get(O, Full), Dir0, Dv0, Step, Delay, T0),
                                    lists:all(fun({KId, _, KT, KTgt}) -> KId =/= O orelse maps:get(miss_m, against(P, KT)) >= KTgt end,
                                              JoinKeep)
                                end,
                        Joinable = [C || {Dv0, Dir0, Conf} = C <- Checked,
                                         lists:all(fun(#{other := O}) -> is_map_key(O, Full) andalso Keeps(O, Dir0, Dv0) end, Conf)],
                        {Dv1, Dir1, Conf} =
                            case Joinable of
                                [J | _] -> J;
                                [] -> element(2, lists:max([{lists:min([M || #{miss_m := M} <- Cf]), C}
                                                            || {_, _, Cf} = C <- Checked]))
                            end,
                        {Dv1, Dir1, lists:usort([O || #{other := O} <- Conf, is_map_key(O, Full)]),
                         [#{direction => D2, dv_mps => V2, conflicts => C2} || {V2, D2, C2} <- Checked]}
                end,
            Moved = Moved0(Dir, Dv),
            %% the neighbours that join, moved the same way: are they clear of the cluster now?
            YieldStates = [{Id, St} || {Id, St} <- Others, is_map(St), lists:member(Id, Yield)],
            MovedOthers = [{Id, Traj(swarm_conjunction:advance({R0, V0}, T0 + D, -D))}
                           || {Id, St} <- YieldStates, {D, {R0, V0}} <- [predict(St, Dir, Dv, Step, Delay, T0)]]
                          ++ [O || {Id, _} = O <- OthersTraj, not lists:member(Id, Yield)],
            Plan = #{direction => Dir, dv_mps => Dv, tca_s => Tca, target_m => Target, delay_s => Delay,
                   burns => [#{sat => Id, duration_s => burn_s(S, Dv)} || {Id, S} <- Sats],
                   propellant_kg => [#{sat => Id, kg => propellant(S, Dv)} || {Id, S} <- Sats],
                   predicted => [#{sat => Id, miss_before_m => B, miss_after_m => MissOf(S, Dir, Dv)}
                                 || {{Id, S}, {Id, B}} <- lists:zip(Sats, Before)],
                   cluster_min_distance_before_m => cluster_min([{Id, 0.0, rv(S)} || {Id, S} <- Sats], H, Step, T0),
                   cluster_min_distance_after_m => cluster_min(Moved, H, Step, T0),
                   new_conjunctions => new_conjunctions(Moved, MovedOthers, Target, Already),
                   yield => [#{sat => Id, duration_s => burn_s(St, Dv)} || {Id, St} <- YieldStates],
                   rejected => Rejected,
                   kept_passes => length(Keep)},
            {ok, case Compromise of
                     {_, _, CM} -> Plan#{compromise_m => CM};
                     none -> Plan
                 end}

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

predict(S, Dir, Dv, Step, Delay) -> predict(S, Dir, Dv, Step, Delay, untimed()).

%% (T0: the state's simulation time; the burn is integrated at its own time, Delay later)
predict(#{mass_kg := M, propellant_kg := P, thrust_n := T, isp_s := Isp} = S, Dir, Dv, _Step, Delay, T0) ->
    D0 = burn_s(S, Dv),
    {R0, V0} = swarm_conjunction:advance({maps:get(pos_m, S), maps:get(vel_mps, S)}, T0, Delay),
    From = round((T0 + Delay) * 1.0e9),
    Res = swarm_physics:advance(#{sat_id => <<"plan">>, state_version => 0, from_ns => From, to_ns => From + max(1, round(D0 * 1.0e9)),
                                  state => #{pos_m => R0, vel_mps => V0,
                                             mass_kg => M, propellant_kg => P},
                                  burn => #{start_ns => From, end_ns => From + max(1, round(D0 * 1.0e9)), thrust_n => T,
                                            isp_s => Isp, direction => Dir}}),
    #{state := #{pos_m := R1, vel_mps := V1}} = Res,
    {Delay + D0, {R1, V1}}.

%% the satellite's least distance from the object after its burn
miss_after(S, ObjTraj, Dir, Dv, Step, Delay, T0) ->
    maps:get(miss_m, against(predict(S, Dir, Dv, Step, Delay, T0), ObjTraj)).

%% the states' time, for the timed perturbation modes (refused without it)
t0(Req) ->
    case maps:find(t0_s, Req) of
        {ok, T} -> float(T);
        error -> untimed()
    end.

untimed() ->
    case swarm_perturb:timed(swarm_perturb:enabled()) of
        true -> error({plan_needs_time, swarm_perturb:enabled()});
        false -> 0.0
    end.

%% the closest approach of a body at state RV, D seconds from now, to another body's
%% trajectory (swarm_conjunction:trajectory/4 from now): the body carried (coasting) to
%% the trajectory's sample at or before D and compared with it from there, sample by
%% sample. Back, not forward: carried to the next sample, a closest approach between D
%% and it was missed. (A burn ends two steps before the closest approach, so none falls
%% in the stretch carried back over.)
against({D, RV}, {From, Hs, States, T0}) ->
    K = min(length(States) - 2, max(0, floor((D - From) / Hs + 1.0e-9))),
    Tk = From + K * Hs,
    Rest = lists:nthtail(K, States),
    %% (trajectory/4 takes its state as at time 0: the body is at Tk already)
    {_, _, Own, _} = swarm_conjunction:trajectory(swarm_conjunction:advance(RV, T0 + D, Tk - D), 0.0,
                                                  (length(Rest) - 1) * Hs, Hs, T0 + Tk),
    swarm_conjunction:closest_traj({Tk, Hs, Own, T0}, {Tk, Hs, Rest, T0}).

whole(_, _, _, _, _, 0) -> error;
whole(MissAfter, Dir, Dv, Target, MaxDv, K) ->
    case MissAfter(Dir, Dv) >= Target of
        true -> {ok, Dv};
        false when Dv >= MaxDv -> error;
        false -> whole(MissAfter, Dir, min(MaxDv, Dv * 1.25), Target, MaxDv, K - 1)
    end.

burn_s(#{mass_kg := M, thrust_n := T}, Dv) -> M * Dv / T.

%% Tsiolkovsky: what the burn uses
propellant(#{mass_kg := M, isp_s := Isp}, Dv) -> M * (1 - math:exp(-Dv / (Isp * 9.80665))).

rv(#{pos_m := R, vel_mps := V}) -> {R, V}.

%% The least distance between any two satellites of the cluster over the
%% horizon, sampled every Step from the latest burn end ({Delay, {R, V}} each).
%% each satellite's trajectory once, from the last burn's end on, the pairs compared
%% sample by sample (advanced from its start to every sample, as at first, a plan took
%% minutes with the perturbations on)
cluster_min(Moved, H, Step, T0) ->
    Tl = lists:max([D || {_, {D, _}} <- Moved] ++ [D || {_, D, _} <- Moved]),
    States = [case X of {Id, {D, RV}} -> {Id, D, RV}; {Id, D, RV} -> {Id, D, RV} end || X <- Moved],
    N = max(1, floor((H - Tl) / Step)),
    Trajs = [{Id, [R || {R, _} <- element(3, swarm_conjunction:trajectory(swarm_conjunction:advance(RV, T0 + D, Tl - D),
                                                                            0.0, N * Step, Step, T0 + Tl))]}
             || {Id, D, RV} <- States],
    lists:min([infinity | [swarm_orbit:norm(swarm_orbit:sub(A, B))
                           || {IA, Ta} <- Trajs, {IB, Tb} <- Trajs, IA < IB, {A, B} <- lists:zip(Ta, Tb)]]).

other_rv({Id, R, V}) -> {Id, R, V};
other_rv({Id, #{pos_m := R, vel_mps := V}}) -> {Id, R, V}.

%% the pairs {Sat, Other} already passing within Target with no maneuver
already_close(SatsTraj, OthersTraj, Target) ->
    [{Id, O} || {Id, St} <- SatsTraj, {O, Ot} <- OthersTraj,
                maps:get(miss_m, swarm_conjunction:closest_traj(St, Ot)) < Target].

%% Satellites near the cluster that the moved cluster would pass within Target of,
%% where it would not have without the maneuver.
new_conjunctions(Moved, OthersTraj, Target, Already) ->
    [#{sat => Id, other => O, miss_m => M, tca_s => Tc}
     || {Id, {D, RV}} <- Moved, {O, Ot} <- OthersTraj, not lists:member({Id, O}, Already),
        #{miss_m := M, tca_s := Tc} <- [against({D, RV}, Ot)],
        M < Target].
