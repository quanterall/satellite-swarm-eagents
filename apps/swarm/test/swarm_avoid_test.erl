%%% swarm_avoid_test.erl: conjunction screening and the cluster maneuver
-module(swarm_avoid_test).
-include_lib("eunit/include/eunit.hrl").

%% a satellite at 550 km and an object crossing its position at Tca, Miss metres
%% radially above it, at Angle to its velocity; both as states at time 0
encounter(Tca, Miss, Angle) ->
    {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
    {ok, Rt, Vt, _} = swarm_orbit:propagate(R, V, Tca),
    U = swarm_orbit:unit(Rt),
    Ro = swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)),
    Vo = rotate(Vt, U, Angle),
    {ok, Ro0, Vo0, _} = swarm_orbit:propagate(Ro, Vo, -Tca),
    {{R, V}, {Ro0, Vo0}}.

%% Rodrigues: V rotated by A about the unit axis K
rotate(V, K, A) ->
    swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(math:cos(A), V),
                                    swarm_orbit:scale(math:sin(A), swarm_orbit:cross(K, V))),
                    swarm_orbit:scale(swarm_orbit:dot(K, V) * (1 - math:cos(A)), K)).

closest_finds_the_encounter_test() ->
    {Sat, Obj} = encounter(20000.0, 200.0, 0.8),
    #{tca_s := T, miss_m := M, rel_speed_mps := S} = swarm_conjunction:closest(Sat, Obj, 0.0, 30000.0, 60.0),
    ?assert(abs(T - 20000.0) < 1.0),
    ?assert(abs(M - 200.0) < 5.0),
    ?assert(S > 5000.0).

screen_filters_by_altitude_test() ->
    {Sat, Obj} = encounter(5000.0, 150.0, 1.0),
    {R2, V2} = swarm_orbit:circular(1200000.0, 0.9, 0.3, 1.0),           %% far above: filtered out
    {Hits, #{screened := 1, filtered_out := 1}} =
        swarm_conjunction:screen([{<<"a">>, element(1, Sat), element(2, Sat)}, {<<"b">>, R2, V2}], Obj, 8000.0, 5000.0, 60.0),
    ?assertMatch([#{sat := <<"a">>}], Hits).

sat_state({R, V}) ->
    #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0, thrust_n => 0.05, isp_s => 1500.0}.

plan_clears_the_object_test() ->
    {Sat, Obj} = encounter(86400.0, 200.0, 0.9),
    {ok, P} = swarm_avoid:plan(#{sats => [{<<"s">>, sat_state(Sat)}], object => Obj, tca_s => 86400.0,
                                 target_m => 2000.0, horizon_s => 90000.0, step_s => 60.0}),
    #{dv_mps := Dv, predicted := [#{miss_before_m := B, miss_after_m := A}], burns := [#{duration_s := D}]} = P,
    ?assert(B < 250.0),
    ?assert(A >= 2000.0),
    %% about 3 dv t: a few mm/s for 2 km a day ahead
    ?assert(Dv < 0.02),
    ?assert(D < 600.0).

%% planned for a later start (an owner agent and its approval): more delta-v for
%% the same miss, and the plan still clears the object when the burn starts then
delayed_start_needs_more_test() ->
    {Sat, Obj} = encounter(86400.0, 200.0, 0.9),
    Req = #{sats => [{<<"s">>, sat_state(Sat)}], object => Obj, tca_s => 86400.0,
            target_m => 2000.0, horizon_s => 90000.0, step_s => 60.0},
    {ok, #{dv_mps := Dv0}} = swarm_avoid:plan(Req),
    {ok, #{dv_mps := Dv6, delay_s := 21600.0, predicted := [#{miss_after_m := A}]}} = swarm_avoid:plan(Req#{delay_s => 21600.0}),
    ?assert(Dv6 > Dv0 * 1.2),
    ?assert(A >= 2000.0).

too_little_warning_test() ->
    {Sat, Obj} = encounter(600.0, 100.0, 0.9),
    ?assertMatch({error, {no_safe_maneuver, _}},
                 swarm_avoid:plan(#{sats => [{<<"s">>, sat_state(Sat)}], object => Obj, tca_s => 600.0,
                                    target_m => 50000.0, horizon_s => 1200.0, step_s => 30.0})).

%% coordination between clusters. The object here has about the satellite's period, so
%% only a prograde maneuver clears it (retrograde meets it on an earlier orbit). A
%% neighbour on the same orbit 4 km behind, where the maneuver drifts the satellite:
%% known only by its position, the conflict is reported; given with its full state, it
%% joins the maneuver (the same burn at the same moment) and nobody comes close
neighbour({R, V}, Side, Km) ->
    {ok, Rn, Vn, _} = swarm_orbit:propagate(R, V, Side * Km * 1000 / swarm_orbit:norm(V)),
    {Rn, Vn}.

coordination_test_() ->
    {timeout, 120, fun() ->
        {Sat, Obj} = encounter(86400.0, 200.0, 0.9),
        Req = #{sats => [{<<"s">>, sat_state(Sat)}], object => Obj, tca_s => 86400.0,
                target_m => 2000.0, horizon_s => 90000.0, step_s => 60.0},
        {ok, #{direction := prograde, new_conjunctions := []}} = swarm_avoid:plan(Req),
        {Rn, Vn} = neighbour(Sat, -1, 4.0),
        {ok, #{direction := prograde, new_conjunctions := [#{other := <<"n">>, miss_m := M}], yield := []}} =
            swarm_avoid:plan(Req#{others => [{<<"n">>, Rn, Vn}]}),
        ?assert(M < 2000.0),
        %% a neighbour ahead is not in the way and does not join
        {Ra, Va} = neighbour(Sat, 1, 4.0),
        {ok, #{new_conjunctions := [], yield := Y, predicted := [#{miss_after_m := A}]}} =
            swarm_avoid:plan(Req#{others => [{<<"n">>, sat_state({Rn, Vn})}, {<<"a">>, sat_state({Ra, Va})}]}),
        ?assertEqual([<<"n">>], [I || #{sat := I} <- Y]),
        ?assert(A >= 2000.0)
    end}.

%% every escape blocked: the one whose satellites in the way can join is taken; when none
%% can (their managers refused: given without their full state), the one whose closest
%% new approach is farthest, reported in new_conjunctions
refused_test_() ->
    {timeout, 180, fun() ->
        %% an object on a faster orbit (as alternative_test_): both directions clear it
        {R, V} = Sat = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
        {ok, Rt, Vt, _} = swarm_orbit:propagate(R, V, 86400.0),
        U = swarm_orbit:unit(Rt),
        {ok, Ro0, Vo0, _} = swarm_orbit:propagate(swarm_orbit:add(Rt, swarm_orbit:scale(200.0, U)),
                                                  swarm_orbit:scale(1.015, rotate(Vt, U, 0.9)), -86400.0),
        Req = #{sats => [{<<"s">>, sat_state(Sat)}], object => {Ro0, Vo0}, tca_s => 86400.0,
                target_m => 2000.0, horizon_s => 90000.0, step_s => 60.0},
        {Rb, Vb} = neighbour(Sat, -1, 4.0),        %% behind: in the way of prograde
        {Ra, Va} = neighbour(Sat, 1, 4.0),         %% ahead: in the way of retrograde
        %% the one behind refused, the one ahead may join: retrograde, the one ahead joins
        {ok, #{direction := retrograde, yield := [#{sat := <<"a">>}], new_conjunctions := []}} =
            swarm_avoid:plan(Req#{others => [{<<"b">>, Rb, Vb}, {<<"a">>, sat_state({Ra, Va})}]}),
        %% both refused: no one joins, the close approach is accepted and reported
        {ok, #{yield := [], new_conjunctions := [#{miss_m := M}], rejected := Rej}} =
            swarm_avoid:plan(Req#{others => [{<<"b">>, Rb, Vb}, {<<"a">>, Ra, Va}]}),
        Farthest = lists:max([lists:min([X || #{miss_m := X} <- Cs]) || #{conflicts := Cs} <- Rej]),
        ?assertEqual(Farthest, M),
        ?assert(M > 10.0)
    end}.

%% with two possible maneuvers, the one that creates no new conjunction is taken
alternative_test_() ->
    {timeout, 120, fun() ->
        %% a crossing object a day ahead on a faster orbit (no pass every orbit): both
        %% directions clear it
        {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
        {ok, Rt, Vt, _} = swarm_orbit:propagate(R, V, 86400.0),
        U = swarm_orbit:unit(Rt),
        Ro = swarm_orbit:add(Rt, swarm_orbit:scale(200.0, U)),
        Vo = swarm_orbit:scale(1.015, rotate(Vt, U, 0.9)),
        {ok, Ro0, Vo0, _} = swarm_orbit:propagate(Ro, Vo, -86400.0),
        Req = #{sats => [{<<"s">>, sat_state({R, V})}], object => {Ro0, Vo0}, tca_s => 86400.0,
                target_m => 2000.0, horizon_s => 90000.0, step_s => 60.0},
        {ok, #{direction := Dir1}} = swarm_avoid:plan(Req),
        Side = case Dir1 of prograde -> -1; retrograde -> 1 end,
        {Rn, Vn} = neighbour({R, V}, Side, 4.0),
        {ok, #{direction := Dir2, new_conjunctions := [], yield := [], rejected := [#{direction := Dir1}]}} =
            swarm_avoid:plan(Req#{others => [{<<"n">>, Rn, Vn}]}),
        ?assertNotEqual(Dir1, Dir2)
    end}.

%% -- with the perturbations on ------------------------------------------------------

%% an object passing Miss metres radially above the satellite at Tca, placed with the
%% perturbed motion (as the scenario places its debris)
encounter_perturbed({R, V}, Tca, Miss, Angle) ->
    {Rt, Vt} = swarm_conjunction:advance({R, V}, Tca),
    U = swarm_orbit:unit(Rt),
    swarm_conjunction:advance({swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)), rotate(Vt, U, Angle)}, -Tca).

%% several objects screened at once: each finds the satellite it was placed to pass, at
%% the planned miss, and no other (under J2, which moves the orbits by kilometres an hour
%% from the two-body ones)
screen_many_perturbed_test_() ->
    {timeout, 120, fun() ->
        application:set_env(swarm, perturbations, j2),
        try
            Sats = [{I, R, V} || {I, Raan} <- [{1, 0.3}, {2, 1.5}, {3, 2.7}],
                                 {R, V} <- [swarm_orbit:circular(550000.0, 0.9, Raan, 1.0)]],
            Objs = [encounter_perturbed({R, V}, 7200.0, 300.0, 0.8) || {I, R, V} <- Sats, I =< 2],
            [{H1, _}, {H2, _}] = swarm_conjunction:screen_many(Sats, Objs, 10800.0, 5000.0, 60.0),
            ?assertMatch([#{sat := 1}], H1),
            ?assertMatch([#{sat := 2}], H2),
            [?assert(abs(M - 300.0) < 5.0) || #{miss_m := M} <- H1 ++ H2],
            [?assert(abs(T - 7200.0) < 1.0) || #{tca_s := T} <- H1 ++ H2]
        after application:unset_env(swarm, perturbations) end
    end}.

%% under J2 and drag at 550 km: the miss the plan predicts is the one the satellite's
%% own physics flies (the burn, then coasting to the pass), and it clears the target
plan_under_perturbations_test_() ->
    {timeout, 300, fun() ->
        application:set_env(swarm, perturbations, j2_drag),
        try
            Tca = 3 * 3600.0, H = Tca + 1800.0,
            Sat = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
            Obj = encounter_perturbed(Sat, Tca, 200.0, 0.9),
            ?assert(abs(maps:get(miss_m, swarm_conjunction:closest(Sat, Obj, 0.0, H, 60.0)) - 200.0) < 5.0),
            S = sat_state(Sat),
            {ok, #{direction := Dir, burns := [#{duration_s := Db}], predicted := [#{miss_after_m := A}]}} =
                swarm_avoid:plan(#{sats => [{<<"s">>, S}], object => Obj, tca_s => Tca, target_m => 2000.0,
                                   horizon_s => H, step_s => 60.0}),
            ?assert(A >= 2000.0),
            %% flown by the physics to two minutes before the pass, then the pass itself
            T1 = Tca - 120.0,
            #{state := #{pos_m := R1, vel_mps := V1}} =
                swarm_physics:advance(#{sat_id => <<"s">>, state_version => 0, from_ns => 0, to_ns => round(T1 * 1.0e9),
                                        state => maps:with([pos_m, vel_mps, mass_kg, propellant_kg], S),
                                        burn => #{start_ns => 0, end_ns => round(Db * 1.0e9), thrust_n => 0.05,
                                                  isp_s => 1500.0, direction => Dir}}),
            #{miss_m := Flown} = swarm_conjunction:closest({R1, V1}, swarm_conjunction:advance(Obj, T1), 0.0, 240.0, 1.0),
            ?assert(abs(Flown - A) < 0.02 * A)
        after application:unset_env(swarm, perturbations) end
    end}.
