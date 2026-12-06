%%% swarm_orbit_keplerian_test.erl: elements from position and velocity
-module(swarm_orbit_keplerian_test).
-include_lib("eunit/include/eunit.hrl").

circular_test() ->
    {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
    {ok, #{a_m := A, e := E, i_rad := I, raan_rad := O, m_rad := M}} = swarm_orbit:keplerian(R, V),
    ?assert(abs(A - (swarm_orbit:earth_radius() + 550000.0)) < 1.0e-3),
    ?assert(E < 1.0e-9),
    ?assert(abs(I - 0.9) < 1.0e-9), ?assert(abs(O - 0.3) < 1.0e-9), ?assert(abs(M - 1.0) < 1.0e-9).

node_at_zero_is_zero_test() ->
    {R, V} = swarm_orbit:circular(550000.0, 0.5, 0.0, 0.4),
    {ok, #{raan_rad := O}} = swarm_orbit:keplerian(R, V),
    ?assert(O < 1.0e-9).

perigee_where_boosted_test() ->
    {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.3, 1.0),
    {ok, #{e := E, argp_rad := W, m_rad := M}} = swarm_orbit:keplerian(R, swarm_orbit:scale(1.01, V)),
    ?assert(E > 0.01),
    ?assert(abs(W - 1.0) < 1.0e-6),
    ?assert(M < 1.0e-6 orelse M > 2 * math:pi() - 1.0e-6).

round_trip_test() ->
    {R, V} = swarm_orbit:circular(700000.0, 1.2, 2.0, 4.0),
    {ok, R1, V1, _} = swarm_orbit:propagate(R, swarm_orbit:scale(1.02, V), 1234.0),
    {ok, #{a_m := A}} = swarm_orbit:keplerian(R1, V1),
    ?assert(abs(A - -swarm_orbit:mu() / (2 * swarm_orbit:energy(R1, V1))) < 1.0e-3).
