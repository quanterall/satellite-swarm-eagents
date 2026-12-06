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
