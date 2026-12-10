-module(swarm_geopotential_test).
-include_lib("eunit/include/eunit.hrl").

%% The field's math is PQCF's, certified there; these check the wiring.

-define(EPOCH, 802872000.0).        %% 2025-06-11T00:00 UTC, seconds after J2000

setup() -> swarm_geopotential:set_epoch(?EPOCH).

%% the split frame (W R3(GST) N P B, the slow parts at the middle of the hour) is PQCF's
%% full transformation within 3e-8 rad (0.2 m at the surface), at the hour's middle within
%% rounding, on the first day and ten days on
frame_test() ->
    setup(),
    [?assert(max_diff(swarm_geopotential:matrix(T), full(T)) < Tol)
     || {T, Tol} <- [{?EPOCH + 1800.0, 1.0e-14}, {?EPOCH + 86400.0 + 1800.0, 1.0e-14}, {?EPOCH, 3.0e-8},
                     {?EPOCH + 3599.0, 3.0e-8}, {?EPOCH + 864000.0 + 12.0, 3.0e-8}]].

full(T) ->
    {Xp, Yp, Dut1} = pq_frames:eop_at(pq_frames:read_eop(filename:join(code:priv_dir(swarm), "finals2000A.all")),
                                      51544.5 + T / 86400),
    As = math:pi() / (180 * 3600),
    pq_frames:gcrs_to_itrs({2451545.0, (T + Dut1) / 86400}, {2451545.0, (T + 69.184) / 86400}, Xp * As, Yp * As, #{}).

%% TT - UTC from PQCF's time scales: 32.184 s plus the leap seconds (37 since 2017, 32 in 2000)
tt_minus_utc_test() ->
    swarm_geopotential:set_epoch(?EPOCH),
    #{dtt := D2025} = swarm_geopotential:slow_parts(?EPOCH),
    ?assert(abs(D2025 - 69.184) < 1.0e-6),
    swarm_geopotential:set_epoch(3600.0),
    #{dtt := D2000} = swarm_geopotential:slow_parts(3600.0),
    ?assert(abs(D2000 - 64.184) < 1.0e-6).

%% the acceleration is the field's, turned back from the Earth-fixed frame
accel_is_the_field_turned_test() ->
    setup(),
    R = {3000000.0, 4000000.0, 4500000.0}, T = ?EPOCH + 1234.5,
    M = swarm_geopotential:matrix(T),
    Expect = pq_frames:mvec(pq_frames:transpose(M), swarm_geopotential:field(pq_frames:mvec(M, R))),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(swarm_geopotential:accel(R, T), Expect)) < 1.0e-18).

%% the zonal modes' pole is PQCF's precession's third row
pole_test() ->
    {_, _, Row3} = pq_frames:prec76(?EPOCH / (36525 * 86400)),
    ?assertEqual(Row3, swarm_perturb:pole_of(?EPOCH)).

%% a step of the timed modes needs its time: without it the field would face the wrong longitudes
needs_time_test() ->
    setup(),
    {R, V} = swarm_orbit:circular(550000.0, 0.9, 0.2, 0.4),
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, 30.0),
    ?assertError({perturbation_needs_time, geopotential}, swarm_perturb:perturb(geopotential, null, {R, V}, {R1, V1}, 30.0)),
    {_, _} = swarm_perturb:perturb(geopotential, null, {R, V}, {R1, V1}, 30.0, 0.0).

max_diff({A1, A2, A3}, {B1, B2, B3}) ->
    lists:max([abs(X - Y) || {Ra, Rb} <- [{A1, B1}, {A2, B2}, {A3, B3}], {X, Y} <- lists:zip(tuple_to_list(Ra), tuple_to_list(Rb))]).
