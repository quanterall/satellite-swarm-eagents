-module(swarm_power_test).
-include_lib("eunit/include/eunit.hrl").

-define(NS, 1_000_000_000).
-define(ALT, 550000.0).

power(Bat) -> #{battery_wh => Bat, capacity_wh => 5000.0, solar_w => 3000.0, housekeeping_w => 300.0, payload_w => 1500.0}.
thermal(T) -> #{temp_k => T, heat_capacity_j_per_k => 2.0e5, conductance_w_per_k => 50.0, env_temp_k => 250.0,
                absorbed_solar_w => 1500.0}.

run(R, V, Secs, Bat, Temp, Burn) ->
    swarm_power:advance(#{from_ns => 0, to_ns => round(Secs * ?NS), pos_m => R, vel_mps => V, burn => Burn,
                          power => power(Bat), thermal => thermal(Temp)}).

period() -> swarm_orbit:period(swarm_orbit:earth_radius() + ?ALT).

%% equatorial orbit, the Sun in its plane: the shadow is asin(Re / r) / pi of the orbit
eclipse_fraction_test() ->
    {R, V} = swarm_orbit:circular(?ALT, 0.0, 0.0, 0.0),
    #{eclipse_s := E, sunlit_s := L} = run(R, V, period(), 3000.0, 290.0, undefined),
    Expected = math:asin(swarm_orbit:earth_radius() / (swarm_orbit:earth_radius() + ?ALT)) / math:pi(),
    ?assert(abs(E / (E + L) - Expected) < 0.01).

%% the battery's change is the solar energy in sunlight minus the loads
energy_balance_test() ->
    {R, V} = swarm_orbit:circular(?ALT, 0.0, 0.0, 0.0),
    T = period(),
    #{battery_wh := B, sunlit_s := L} = run(R, V, T, 2000.0, 290.0, undefined),
    ?assert(abs(B - (2000.0 + (3000.0 * L - 1800.0 * T) / 3600)) < 1.0e-6).

%% a burn draws T Isp g0 / (2 eta), and the payload pauses while it runs
burn_draws_power_test() ->
    {R, V} = swarm_orbit:circular(?ALT, 0.0, 0.0, 0.0),
    Burn = #{start_ns => 0, end_ns => 600 * ?NS, thrust_n => 0.1, isp_s => 1500.0, efficiency => 0.5},
    #{battery_wh := B1, propulsion_wh := P} = run(R, V, 600, 3000.0, 290.0, Burn),
    #{battery_wh := B0} = run(R, V, 600, 3000.0, 290.0, undefined),
    W = 0.1 * 1500.0 * 9.80665 / (2 * 0.5),
    ?assert(abs(P - W * 600 / 3600) < 1.0e-6),
    %% with the payload paused: B0 - B1 = (propulsion - payload) * 600 s
    ?assert(abs((B0 - B1) - (W - 1500.0) * 600 / 3600) < 1.0e-6).

%% a dawn-dusk orbit (its plane square to the Sun) is always lit: the temperature
%% settles at T_env + (absorbed + loads) / G
dawn_dusk_equilibrium_test() ->
    {R, V} = swarm_orbit:circular(?ALT, math:pi() / 2, math:pi() / 2, 0.0),
    %% 12 h is 10.8 time constants (C / G = 4,000 s): within 0.002 K of equilibrium
    #{temp_k := T, eclipse_s := E} = run(R, V, 12 * 3600, 3000.0, 200.0, undefined),
    ?assertEqual(0.0, E),
    ?assert(abs(T - (250.0 + (1500.0 + 1800.0) / 50.0)) < 0.05).

%% the battery stops at its capacity, and at zero, saying it ran dry
battery_bounds_test() ->
    {R, V} = swarm_orbit:circular(?ALT, math:pi() / 2, math:pi() / 2, 0.0),
    #{battery_wh := Full} = run(R, V, 6 * 3600, 4900.0, 290.0, undefined),
    ?assertEqual(5000.0, Full),
    {Re, Ve} = swarm_orbit:circular(?ALT, 0.0, 0.0, math:pi()),      %% in the shadow
    #{battery_wh := Empty, exhausted := true} = run(Re, Ve, 600, 10.0, 290.0, undefined),
    ?assertEqual(0.0, Empty).

deterministic_test() ->
    {R, V} = swarm_orbit:circular(?ALT, 0.9, 0.3, 1.0),
    ?assertEqual(run(R, V, 3000, 2500.0, 280.0, undefined), run(R, V, 3000, 2500.0, 280.0, undefined)).
