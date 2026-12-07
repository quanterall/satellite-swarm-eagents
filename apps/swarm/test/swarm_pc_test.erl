%%% swarm_pc_test.erl: collision probability
-module(swarm_pc_test).
-include_lib("eunit/include/eunit.hrl").

%% two bodies crossing at right angles, isotropic covariance s^2 in every axis
cross(Miss) ->
    {{{7.0e6, 0.0, 0.0}, {0.0, 7500.0, 0.0}}, {{7.0e6 + Miss, 0.0, 0.0}, {0.0, 0.0, 7500.0}}}.

iso(S) -> [[S * S, 0.0, 0.0], [0.0, S * S, 0.0], [0.0, 0.0, S * S]].

%% a head-on hit with isotropic sigma: R^2 / (2 s^2)
zero_miss_test() ->
    {A, B} = cross(0.0),
    ?assert(abs(swarm_pc:pc(A, B, iso(100.0), 10.0, x) - 100.0 / (2 * 10000.0)) < 1.0e-9).

%% at a miss of k sigma: times exp(-k^2/2)
miss_test() ->
    {A, B} = cross(200.0),
    ?assert(abs(swarm_pc:pc(A, B, iso(100.0), 10.0, x) - 0.005 * math:exp(-2.0)) < 1.0e-9).

%% the required miss brings the probability to the threshold in the worst direction
required_miss_test() ->
    {A, B} = cross(0.0),
    {_, C2} = swarm_pc:plane(A, B, iso(300.0), x),
    D = swarm_pc:required_miss(C2, 10.0, 1.0e-4),
    {A2, B2} = cross(D),
    ?assert(abs(swarm_pc:pc(A2, B2, iso(300.0), 10.0, x) - 1.0e-4) < 1.0e-7),
    %% a small uncertainty: no miss needed beyond the hard body
    {_, C3} = swarm_pc:plane(A, B, iso(1.0), x),
    ?assert(swarm_pc:required_miss(C3, 0.5, 1.0e-4) > 0.0).

%% a covariance given in the radial / along-track / normal frame
cov_rtn_test() ->
    C = swarm_pc:cov_rtn({{7.0e6, 0.0, 0.0}, {0.0, 7500.0, 0.0}}, {10.0, 300.0, 50.0}),
    [[Xx, _, _], [_, Yy, _], [_, _, Zz]] = C,
    ?assert(abs(Xx - 100.0) < 1.0e-6 andalso abs(Yy - 90000.0) < 1.0e-6 andalso abs(Zz - 2500.0) < 1.0e-6).
