%%% swarm_formation_test.erl: the formation controller, closed loop with exact two-body motion
-module(swarm_formation_test).
-include_lib("eunit/include/eunit.hrl").

%% an impulse on the deputy (the controller's burns are short)
push(Ch, Dep, Dir, Dv) ->
    {Rho, {Xd, Yd, Zd}} = swarm_relative:to_rtn(Ch, Dep),
    V = case Dir of prograde -> {Xd, Yd + Dv, Zd}; retrograde -> {Xd, Yd - Dv, Zd}; normal -> {Xd, Yd, Zd + Dv} end,
    swarm_relative:from_rtn(Ch, Rho, V).

step({Rc, Vc}, {Rd, Vd}, T) ->
    {ok, Rc1, Vc1, _} = swarm_orbit:propagate(Rc, Vc, T),
    {ok, Rd1, Vd1, _} = swarm_orbit:propagate(Rd, Vd, T),
    {{Rc1, Vc1}, {Rd1, Vd1}}.

%% K orbits: once an orbit the controller plans, its burns applied at their times
fly(Ch0, Dep0, N, M, K) ->
    Period = 2 * math:pi() / N,
    lists:foldl(fun(I, {Ch, Dep}) ->
        T = (I - 1) * Period,
        Plan = lists:keysort(1, swarm_formation:plan(N, swarm_relative:to_rtn(Ch, Dep), M, T, #{})),
        {Ch1, Dep1, Used} = lists:foldl(fun({Tau, Dir, Dv}, {C, D, Done}) ->
                                            {C1, D1} = step(C, D, Tau - Done),
                                            {C1, push(C1, D1, Dir, Dv), Tau}
                                        end, {Ch, Dep, 0.0}, [B || {Tau, _, _} = B <- Plan, Tau < Period]),
        {Ch2, Dep2} = step(Ch1, Dep1, Period - Used),
        %% burns beyond this orbit (the second of a pair): applied in the next
        lists:foldl(fun({Tau, Dir, Dv}, {C, D}) ->
                        {C1, D1} = step(C, D, 0.0), _ = Tau, {C1, push(C1, D1, Dir, Dv)} end,
                    {Ch2, Dep2}, [B || {Tau, _, _} = B <- Plan, Tau >= Period])
    end, {Ch0, Dep0}, lists:seq(1, K)).

%% a member 300 m out of place, drifting, its ellipse and cross-track motion off:
%% brought back on its target relative orbit
brings_back_test() ->
    Ch0 = swarm_orbit:circular(600000.0, 0.9, 1.2, 0.0),
    N = swarm_relative:mean_motion(Ch0),
    M = #{yc => 1000.0, rho => 200.0, alpha => 0.0},
    {{X, Y, Z}, {Xd, Yd, Zd}} = swarm_relative:pco(N, 1300.0, 200.0, 0.0, 0.0),
    Dep0 = swarm_relative:from_rtn(Ch0, {X + 30.0, Y, Z - 40.0}, {Xd, Yd + 0.004, Zd}),
    {ChE, DepE} = fly(Ch0, Dep0, N, M, 12),
    T = 12 * 2 * math:pi() / N,
    #{position_m := Err, drift_xc_m := Xc} = swarm_formation:error(N, swarm_relative:to_rtn(ChE, DepE), M, T),
    ?assert(Err < 20.0),
    ?assert(abs(Xc) < 3.0).

%% on its target: nothing to do
in_place_test() ->
    Ch = swarm_orbit:circular(600000.0, 0.9, 1.2, 0.0),
    N = swarm_relative:mean_motion(Ch),
    M = #{yc => -800.0, rho => 300.0, alpha => 1.0},
    {Rho, RhoD} = swarm_relative:pco(N, -800.0, 300.0, 1.0, 0.0),
    ?assertEqual([], swarm_formation:plan(N, {Rho, RhoD}, M, 0.0, #{})),
    #{position_m := E} = swarm_formation:error(N, {Rho, RhoD}, M, 0.0),
    ?assert(E < 1.0e-6).

%% a new reference: the members' positions relative to it are their old ones minus its own
rereference_keeps_geometry_test() ->
    N = 0.0011,
    Ms = [#{sat => a, yc => -1000.0, rho => 300.0, alpha => 0.4}, #{sat => b, yc => 0.0, rho => 500.0, alpha => 1.1},
          #{sat => c, yc => 1600.0, rho => 200.0, alpha => 2.5}],
    New = swarm_formation:rereference(Ms, b),
    ?assertEqual([a, c], [S || #{sat := S} <- New]),
    [begin
         {{Xa, Ya, Za}, _} = swarm_formation:target(N, Old, T),
         {{Xb, Yb, Zb}, _} = swarm_formation:target(N, hd([M || #{sat := b} = M <- Ms]), T),
         {{Xn, Yn, Zn}, _} = swarm_formation:target(N, hd([M || #{sat := S} = M <- New, S =:= maps:get(sat, Old)]), T),
         ?assert(abs(Xa - Xb - Xn) < 1.0e-6), ?assert(abs(Ya - Yb - Yn) < 1.0e-6), ?assert(abs(Za - Zb - Zn) < 1.0e-6)
     end || Old <- [hd(Ms), lists:last(Ms)], T <- [0.0, 1000.0, 3000.0]].

%% halfway between two arrangements; and the separation of a line of 800 m spacing
interpolate_and_separation_test() ->
    From = [#{sat => a, yc => -800.0, rho => 200.0, alpha => 0.0}, #{sat => b, yc => 800.0, rho => 200.0, alpha => 3.0}],
    To = [#{sat => a, yc => 0.0, rho => 1000.0, alpha => 0.0}, #{sat => b, yc => 0.0, rho => 1000.0, alpha => 3.0}],
    [#{yc := -400.0, rho := 600.0}, #{yc := 400.0, rho := 600.0}] = swarm_formation:interpolate(From, To, 0.5),
    Sep = swarm_formation:min_separation(0.0011, From, x),
    ?assert(Sep > 500.0 andalso Sep < 801.0).

%% the closest approach between samples is found: two targets on the same along-track
%% place and ellipse, phases slightly apart, are closest at a moment that falls between
%% the 72 samples of an orbit; the refined least distance is the analytic one
min_separation_between_samples_test() ->
    N = 0.00108,
    %% in-plane ellipses of rho, phases alpha and alpha + d, no cross-track: distance
    %% |rho/2 (cos a1 - cos a2), rho (sin a1 - sin a2)| is least (rho * sin(d/2)) where
    %% the along-track term vanishes
    Rho = 1000.0, D = 0.2,
    A = 2 * math:pi() / 144,                       %% halfway between two samples
    M1 = #{yc => 0.0, rho => Rho, alpha => A - D / 2, rho_z => 0.0, beta => 0.0},
    M2 = #{yc => 0.0, rho => Rho, alpha => A + D / 2, rho_z => 0.0, beta => 0.0},
    Min = swarm_formation:min_separation(N, [M1, M2], #{}),
    Exact = Rho * math:sin(D / 2),
    ?assert(abs(Min - Exact) < 0.5).

%% a planned burn that would bring a member close to another is seen before it is made
predicted_separation_test() ->
    N = 0.00108,
    Rels = [{a, swarm_relative:pco(N, -300.0, 0.0, 0.0, 0.0)}, {b, swarm_relative:pco(N, 300.0, 0.0, 0.0, 0.0)}],
    {Free, _} = swarm_formation:predicted_separation(N, Rels, [], 8000.0),
    ?assert(Free > 290.0),
    %% a retrograde push on a: it drifts ahead (3 dv t), and meets the reference first
    %% (at the origin, between a and b)
    {Pushed, {reference, a}} = swarm_formation:predicted_separation(N, Rels, [{a, [{60.0, {0.0, -0.02, 0.0}}]}], 8000.0),
    ?assert(Pushed < 100.0).
