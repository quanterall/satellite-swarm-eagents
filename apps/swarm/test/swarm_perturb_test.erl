%%% swarm_perturb_test.erl: J2 and drag against their analytic secular rates
-module(swarm_perturb_test).
-include_lib("eunit/include/eunit.hrl").

day(Mode, Id, {R, V}) ->
    lists:foldl(fun(_, {R0, V0}) ->
                    {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, 30.0),
                    swarm_perturb:perturb(Mode, Id, {R0, V0}, {R1, V1}, 30.0)
                end, {R, V}, lists:seq(1, 2880)).

%% the node regresses at -3/2 n J2 (Re/a)^2 cos i: within 1% over a day
nodal_regression_test() ->
    Inc = 0.9, Alt = 550000.0,
    {R, V} = swarm_orbit:circular(Alt, Inc, 0.3, 1.0),
    {R1, V1} = day(j2, <<"s">>, {R, V}),
    {ok, #{raan_rad := O0}} = swarm_orbit:keplerian(R, V),
    {ok, #{raan_rad := O1}} = swarm_orbit:keplerian(R1, V1),
    A = swarm_orbit:earth_radius() + Alt,
    N = math:sqrt(swarm_orbit:mu() / (A * A * A)),
    Expected = -1.5 * N * swarm_perturb:j2() * math:pow(swarm_orbit:earth_radius() / A, 2) * math:cos(Inc) * 86400,
    ?assert(abs((O1 - O0) - Expected) < 0.01 * abs(Expected)).

%% drag lowers a circular orbit at da/dt = -B rho sqrt(mu a): within 10% over a day. The
%% semi-major axis from the instantaneous orbit oscillates by kilometres under the full
%% J2 force, so drag's share is J2 + drag against J2 alone, at the same moment
drag_decay_test() ->
    Alt = 450000.0,
    {R, V} = swarm_orbit:circular(Alt, 0.9, 0.3, 1.0),
    A0 = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    Sma = fun({Rx, Vx}) -> -swarm_orbit:mu() / (2 * swarm_orbit:energy(Rx, Vx)) end,
    Lost = Sma(day(j2, <<"s">>, {R, V})) - Sma(day(j2_drag, <<"s">>, {R, V})),
    Rate = swarm_perturb:ballistic(<<"s">>) * swarm_perturb:density(Alt / 1000) * math:sqrt(swarm_orbit:mu() * A0),
    ?assert(Lost > 0),
    ?assert(abs(Lost - Rate * 86400) < 0.1 * Rate * 86400).

%% the ballistic coefficient differs by satellite, within +-10%
ballistic_spread_test() ->
    Bs = [swarm_perturb:ballistic(integer_to_binary(I)) || I <- lists:seq(1, 200)],
    B0 = 2.2 * 4.0 / 800.0,
    ?assert(lists:max(Bs) =< 1.1 * B0 + 1.0e-12 andalso lists:min(Bs) >= 0.9 * B0 - 1.0e-12),
    ?assert(lists:max(Bs) - lists:min(Bs) > 0.1 * B0).

%% the physics model says which
model_test() ->
    application:unset_env(swarm, perturbations),
    #{model_version := 2, perturbations := none} = swarm_physics:model(),
    application:set_env(swarm, perturbations, j2_drag),
    #{model_version := 4, model := M, frame := <<"ECI-J2000">>} = swarm_physics:model(),
    ?assertNotEqual(nomatch, binary:match(M, <<"J2+drag">>)),
    application:unset_env(swarm, perturbations).

%% a burning satellite advances with J2 as a coasting one: two identical satellites,
%% one burning for 20 minutes with a tiny thrust, stay within metres of each other
burn_perturbed_test() -> burn_perturbed(j2), burn_perturbed(j2_drag).

%% and the burn itself is not lost: a real one moves the satellite away from the coasting one
burn_effective_test() ->
    [begin
         application:set_env(swarm, perturbations, Mode),
         {R, V} = swarm_orbit:circular(600000.0, 0.9, 0.3, 1.0),
         St = #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0},
         Ns = 1000000000,
         Calc = fun(Burn) -> #{status := ok, state := #{pos_m := P}} =
                                 swarm_physics:advance(#{sat_id => <<"x">>, state_version => 1, from_ns => 0,
                                                         to_ns => 3000 * Ns, state => St, burn => Burn}), P end,
         D = swarm_orbit:norm(swarm_orbit:sub(Calc(undefined),
                                              Calc(#{start_ns => 0, end_ns => 600 * Ns, thrust_n => 0.05, isp_s => 1500.0,
                                                     direction => prograde}))),
         application:unset_env(swarm, perturbations),
         ?assert(D > 50.0)
     end || Mode <- [j2, j2_drag]].

burn_perturbed(Mode) ->
    application:set_env(swarm, perturbations, Mode),
    {R, V} = swarm_orbit:circular(600000.0, 0.9, 0.3, 1.0),
    St = #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0},
    Ns = 1000000000,
    Calc = fun(Burn) -> #{status := ok, state := #{pos_m := P}} =
                            swarm_physics:advance(#{sat_id => <<"x">>, state_version => 1, from_ns => 0,
                                                    to_ns => 1200 * Ns, state => St, burn => Burn}), P end,
    Coast = Calc(undefined),
    Burn = Calc(#{start_ns => 0, end_ns => 1200 * Ns, thrust_n => 1.0e-9, isp_s => 220.0, direction => prograde}),
    application:unset_env(swarm, perturbations),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(Coast, Burn)) < 1.0).

%% a formation's targets move at the reference's own rate along its orbit: with J2 a
%% little faster than its two-body mean motion at this inclination (cos^2 i > 1/4)
u_rate_test() ->
    {R, V} = swarm_orbit:circular(600000.0, 0.9, 0.3, 1.0),
    N = swarm_perturb:u_rate(none, {R, V}),
    Nj = swarm_perturb:u_rate(j2, {R, V}),
    ?assert(Nj > N),
    ?assert((Nj - N) / N < 0.002).

%% drag does not depend on the step: a day at 450 km in 30 s and in 300 s steps ends
%% within a metre (applied whole at each step's end, as at first: 16 m apart)
drag_step_independent_test() ->
    {R, V} = swarm_orbit:circular(450000.0, 0.9, 0.3, 1.0),
    Fly = fun(Dt) -> lists:foldl(fun(_, {R0, V0}) ->
                                     {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, Dt),
                                     swarm_perturb:perturb(j2_drag, <<"s">>, {R0, V0}, {R1, V1}, Dt)
                                 end, {R, V}, lists:seq(1, round(86400 / Dt))) end,
    {A, _} = Fly(30.0),
    {B, _} = Fly(300.0),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(A, B)) < 1.0).

%% -- J2-J4 about the pole of date --------------------------------------------------------

%% degree 2 about the Z axis is the J2 force exactly
zonal_degree2_is_j2_test() ->
    [begin
         A = swarm_perturb:zonal_accel(R, {0.0, 0.0, 1.0}, [2]),
         B = swarm_perturb_j2(R),
         ?assert(swarm_orbit:norm(swarm_orbit:sub(A, B)) =< 1.0e-12 * swarm_orbit:norm(B))
     end || R <- [{7.0e6, 0.0, 0.0}, {4.0e6, 3.0e6, 5.0e6}, {-2.0e6, 1.0e6, -6.5e6}]].

swarm_perturb_j2({X, Y, Z} = R) ->
    R2 = swarm_orbit:dot(R, R), Rn = math:sqrt(R2), Re = swarm_orbit:earth_radius(),
    K = -swarm_orbit:mu() / (R2 * Rn) * 1.5 * swarm_perturb:j2() * Re * Re / R2,
    Z2 = Z * Z / R2,
    {K * X * (1 - 5 * Z2), K * Y * (1 - 5 * Z2), K * Z * (3 - 5 * Z2)}.

%% the pole is the J2000 axis at J2000, and 0.141 degrees from it 25.4 years later (about
%% 20" a year; the 50" a year of precession is the equinox's, along the ecliptic)
pole_of_date_test() ->
    {X0, Y0, Z0} = swarm_perturb:pole_of(0.0),
    ?assert(abs(X0) < 1.0e-15 andalso abs(Y0) < 1.0e-15 andalso abs(Z0 - 1.0) < 1.0e-15),
    {_, _, Z} = swarm_perturb:pole_of(25.4 * 365.25 * 86400),
    Deg = math:acos(Z) * 180 / math:pi(),
    ?assert(Deg > 0.135 andalso Deg < 0.147).

%% the zonal force keeps the energy of its own potential (about a tilted pole, a day at
%% 600 km): the acceleration and the potential agree
zonal_energy_kept_test() ->
    K = swarm_perturb:pole_of(25.4 * 365.25 * 86400),
    persistent_term:put({swarm_perturb, pole}, K),
    {R, V} = swarm_orbit:circular(600000.0, 0.9, 0.3, 1.0),
    E = fun({Ra, Va}) -> swarm_orbit:dot(Va, Va) / 2 - swarm_orbit:mu() / swarm_orbit:norm(Ra) - swarm_perturb:zonal_potential(Ra, K) end,
    S1 = lists:foldl(fun(_, {R0, V0}) ->
                         {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, 30.0),
                         swarm_perturb:perturb(zonal, null, {R0, V0}, {R1, V1}, 30.0)
                     end, {R, V}, lists:seq(1, 2880)),
    persistent_term:erase({swarm_perturb, pole}),
    ?assert(abs((E(S1) - E({R, V})) / E({R, V})) < 1.0e-9).
