%%% swarm_relative_test.erl: relative motion against the two-body propagator
-module(swarm_relative_test).
-include_lib("eunit/include/eunit.hrl").

chief() -> swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0).

dist({A, B, C}, {D, E, F}) -> math:sqrt((A - D) * (A - D) + (B - E) * (B - E) + (C - F) * (C - F)).

%% inertial -> RTN -> inertial is exact
round_trip_test() ->
    Ch = chief(),
    Rho = {120.0, -340.0, 55.0}, RhoD = {0.02, -0.11, 0.07},
    Dep = swarm_relative:from_rtn(Ch, Rho, RhoD),
    {Rho1, RhoD1} = swarm_relative:to_rtn(Ch, Dep),
    ?assert(dist(Rho, Rho1) < 1.0e-6),
    ?assert(dist(RhoD, RhoD1) < 1.0e-9).

%% a deputy on a projected circular orbit (1 km along-track, radius 500 m): the
%% exact two-body motion of both satellites agrees with Clohessy-Wiltshire to a
%% few metres over one orbit, and the deputy stays near its place over ten
propagate_both({Rc, Vc}, {Rd, Vd}, T) ->
    {ok, Rc1, Vc1, _} = swarm_orbit:propagate(Rc, Vc, T),
    {ok, Rd1, Vd1, _} = swarm_orbit:propagate(Rd, Vd, T),
    swarm_relative:to_rtn({Rc1, Vc1}, {Rd1, Vd1}).

hcw_agrees_with_two_body_test() ->
    Ch = chief(),
    N = swarm_relative:mean_motion(Ch),
    {Rho0, RhoD0} = swarm_relative:pco(N, 1000.0, 500.0, 0.3, 0.0),
    Dep = swarm_relative:from_rtn(Ch, Rho0, RhoD0),
    Period = 2 * math:pi() / N,
    Worst = lists:max([begin
                           {Rho, _} = propagate_both(Ch, Dep, T),
                           {RhoH, _} = swarm_relative:hcw(N, {Rho0, RhoD0}, T),
                           dist(Rho, RhoH)
                       end || T <- [Period * K / 12 || K <- lists:seq(1, 12)]]),
    ?assert(Worst < 5.0),
    %% ten orbits: still on its projected circular orbit, within tens of metres
    {Rho10, RhoD10} = propagate_both(Ch, Dep, 10 * Period),
    {_, Yc} = swarm_relative:centres(N, {Rho10, RhoD10}),
    ?assert(abs(Yc - 1000.0) < 50.0).

%% a deputy 10 m higher (its mean orbit) drifts back -3/2 n x_c: about -3 pi 10 m an orbit
drift_test() ->
    Ch = chief(),
    N = swarm_relative:mean_motion(Ch),
    Rho0 = {10.0, 0.0, 0.0}, RhoD0 = {0.0, -1.5 * N * 10.0, 0.0},   %% x_c = 10, no oscillation
    {Xc, _} = swarm_relative:centres(N, {Rho0, RhoD0}),
    ?assert(abs(Xc - 10.0) < 1.0e-9),
    Dep = swarm_relative:from_rtn(Ch, Rho0, RhoD0),
    Period = 2 * math:pi() / N,
    {{_, Y1, _}, _} = propagate_both(Ch, Dep, Period),
    ?assert(abs(Y1 - (-3 * math:pi() * 10.0)) < 0.05 * 3 * math:pi() * 10.0).

%% a deputy 3.2 km behind on the same orbit: in straight RTN it seems to drift
%% (x_c ~ 3 m), in curvilinear coordinates it does not
curvilinear_same_orbit_test() ->
    Ch = chief(),
    N = swarm_relative:mean_motion(Ch),
    Dep = swarm_relative:from_curv(Ch, {0.0, -3200.0, 0.0}, {0.0, 0.0, 0.0}),
    {XcStraight, _} = swarm_relative:centres(N, swarm_relative:to_rtn(Ch, Dep)),
    {XcCurv, YcCurv} = swarm_relative:centres(N, swarm_relative:to_curv(Ch, Dep)),
    ?assert(abs(XcStraight) > 1.0),
    ?assert(abs(XcCurv) < 0.05),
    ?assert(abs(YcCurv + 3200.0) < 1.0),
    %% and it keeps its place over ten orbits
    Period = 2 * math:pi() / N,
    {ok, Rc, Vc, _} = swarm_orbit:propagate(element(1, Ch), element(2, Ch), 10 * Period),
    {ok, Rd, Vd, _} = swarm_orbit:propagate(element(1, Dep), element(2, Dep), 10 * Period),
    {_, Yc10} = swarm_relative:centres(N, swarm_relative:to_curv({Rc, Vc}, {Rd, Vd})),
    ?assert(abs(Yc10 + 3200.0) < 2.0).

%% curvilinear placement on a projected circular orbit, measured back
curvilinear_round_trip_test() ->
    Ch = chief(),
    N = swarm_relative:mean_motion(Ch),
    {Rho, RhoD} = swarm_relative:pco(N, 2400.0, 300.0, 0.7, 0.0),
    {Rho1, RhoD1} = swarm_relative:to_curv(Ch, swarm_relative:from_curv(Ch, Rho, RhoD)),
    ?assert(dist(Rho, Rho1) < 1.0),
    ?assert(dist(RhoD, RhoD1) < 0.002).
