-module(swarm_physics_test).
-include_lib("eunit/include/eunit.hrl").

-define(NS, 1_000_000_000).
-define(ALT, 550000.0).

orbit() -> swarm_orbit:circular(?ALT, 53.0 * math:pi() / 180, 0.4, 1.1).

state() ->
    {R, V} = orbit(),
    #{pos_m => R, vel_mps => V, mass_kg => 800.0, propellant_kg => 40.0}.

req(FromS, ToS, Burn) ->
    #{sat_id => <<"s">>, state_version => 7, from_ns => FromS * ?NS, to_ns => ToS * ?NS,
      state => state(), burn => Burn}.

%% after one period a circular orbit is back where it started (two-body is exact)
one_period_returns_test() ->
    {R0, V0} = orbit(),
    T = swarm_orbit:period(swarm_orbit:earth_radius() + ?ALT),
    {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, T),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(R1, R0)) < 0.01),       %% 1 cm
    ?assert(swarm_orbit:norm(swarm_orbit:sub(V1, V0)) < 1.0e-5).

%% a quarter period moves the satellite 90 degrees along a circle
quarter_period_test() ->
    {R0, V0} = orbit(),
    T = swarm_orbit:period(swarm_orbit:earth_radius() + ?ALT),
    {ok, R1, _, _} = swarm_orbit:propagate(R0, V0, T / 4),
    ?assert(abs(swarm_orbit:dot(R0, R1)) / (swarm_orbit:norm(R0) * swarm_orbit:norm(R1)) < 1.0e-9),
    ?assert(abs(swarm_orbit:norm(R1) - swarm_orbit:norm(R0)) < 0.01).

%% coasting conserves energy and angular momentum; many short windows agree with one long one
coast_conserves_and_composes_test() ->
    {R0, V0} = orbit(),
    E0 = swarm_orbit:energy(R0, V0),
    #{status := ok, state := #{pos_m := R1, vel_mps := V1}} = swarm_physics:advance(req(0, 6000, undefined)),
    ?assert(abs(swarm_orbit:energy(R1, V1) - E0) / abs(E0) < 1.0e-12),
    Stepped = lists:foldl(fun(I, St) ->
        #{state := St1} = swarm_physics:advance(#{sat_id => <<"s">>, state_version => I, from_ns => I * 30 * ?NS,
                                                 to_ns => (I + 1) * 30 * ?NS, state => St}),
        St1 end, state(), lists:seq(0, 199)),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(maps:get(pos_m, Stepped), R1)) < 0.01).

%% a burn's delta-v matches the rocket equation, and its mass flow T/(Isp g0)
burn_follows_rocket_equation_test() ->
    T = 0.5, Isp = 1500.0, Dur = 600,
    Burn = #{start_ns => 100 * ?NS, end_ns => (100 + Dur) * ?NS, thrust_n => T, isp_s => Isp, direction => prograde},
    #{status := ok, state := #{mass_kg := M1, propellant_kg := P1}, consumed_propellant_kg := Used,
      burn_s := BurnS, input_state_version := 7, result_epoch_ns := Epoch} = swarm_physics:advance(req(0, 1000, Burn)),
    ?assertEqual(1000 * ?NS, Epoch),
    ?assert(abs(BurnS - Dur) < 1.0e-9),
    Expected = T / (Isp * 9.80665) * Dur,
    ?assert(abs(Used - Expected) < 1.0e-9),
    ?assert(abs((800.0 - M1) - Expected) < 1.0e-9),
    ?assert(abs(P1 - (40.0 - Expected)) < 1.0e-9),
    %% energy gained = what a tangential delta-v of Isp g0 ln(m0/m1) gives, to first order
    Dv = Isp * 9.80665 * math:log(800.0 / M1),
    {R0, V0} = orbit(),
    #{state := #{pos_m := R1, vel_mps := V1}} = swarm_physics:advance(req(0, 1000, Burn)),
    Gained = swarm_orbit:energy(R1, V1) - swarm_orbit:energy(R0, V0),
    ?assert(abs(Gained - swarm_orbit:norm(V0) * Dv) / (swarm_orbit:norm(V0) * Dv) < 0.01).

%% a burn longer than the propellant allows stops when it is used up
burn_runs_out_test() ->
    Burn = #{start_ns => 0, end_ns => 100000 * ?NS, thrust_n => 50.0, isp_s => 300.0, direction => retrograde},
    #{status := partial, state := #{propellant_kg := P}, diagnostics := #{why := propellant_exhausted}} =
        swarm_physics:advance(req(0, 3000, Burn)),
    ?assert(P >= -1.0e-9 andalso P < 1.0e-6).

%% the same request gives the same result, bit for bit (DET-001)
deterministic_test() ->
    Burn = #{start_ns => 10 * ?NS, end_ns => 70 * ?NS, thrust_n => 0.1, isp_s => 1600.0, direction => normal},
    ?assertEqual(swarm_physics:advance(req(0, 100, Burn)), swarm_physics:advance(req(0, 100, Burn))).

result_carries_provenance_test() ->
    #{model := <<"two-body+rk4-thrust+power-thermal">>, model_version := 2, frame := <<"ECI-J2000-twobody">>,
      sat_id := <<"s">>, input_state_version := 7} = swarm_physics:advance(req(0, 30, undefined)),
    ?assertMatch(#{status := failed}, swarm_physics:advance(#{sat_id => <<"s">>})).

%% inputs that make no physical sense are refused; nothing crashes the caller
invalid_inputs_fail_test() ->
    Bad = fun(St, Burn) -> maps:get(status, swarm_physics:advance(#{sat_id => <<"s">>, state_version => 0, from_ns => 0,
                                                                    to_ns => 30 * ?NS, state => maps:merge(state(), St),
                                                                    burn => Burn})) end,
    ?assertEqual(failed, Bad(#{mass_kg => 0.0}, undefined)),
    ?assertEqual(failed, Bad(#{propellant_kg => -1.0}, undefined)),
    ?assertEqual(failed, Bad(#{propellant_kg => 900.0}, undefined)),
    ?assertEqual(failed, Bad(#{pos_m => {0.0, 0.0, 0.0}}, undefined)),
    ?assertEqual(failed, Bad(#{vel_mps => {1, 2}}, undefined)),
    ?assertEqual(failed, Bad(#{}, #{start_ns => 0, end_ns => 10, thrust_n => -1.0, isp_s => 1500.0, direction => prograde})),
    ?assertEqual(failed, Bad(#{}, #{start_ns => 0, end_ns => 10 * ?NS, thrust_n => 0.1, isp_s => 1500.0, direction => up})),
    %% an extreme input that breaks the arithmetic is a failed result too
    ?assertEqual(failed, Bad(#{vel_mps => {1.0e300, 1.0e300, 1.0e300}}, undefined)).
