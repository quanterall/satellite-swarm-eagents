%% swarm_power.erl
%% Simplified power and thermal models (specification §10.6, SIM-005, SIM-006):
%% pure, deterministic, with every coefficient a scenario parameter. The values
%% the scenarios use are synthetic, not any spacecraft's.
%%
%% advance(#{from_ns, to_ns, pos_m, vel_mps, burn, power, thermal}) ->
%%   #{battery_wh, temp_k, sunlit_s, eclipse_s, propulsion_wh, exhausted}
%% with
%%   power   #{battery_wh, capacity_wh, solar_w, housekeeping_w, payload_w, shed_payload_during_burn}
%%   thermal #{temp_k, heat_capacity_j_per_k, conductance_w_per_k, env_temp_k, absorbed_solar_w}
%%   burn    undefined | #{start_ns, end_ns, thrust_n, isp_s, efficiency}  (already clipped to the window)
%%
%% The window is cut into segments of at most ?SEG_S seconds. In each segment:
%%   - sunlight: the satellite is in the Earth's shadow when it is behind the
%%     Earth (r . s < 0) and within the Earth's radius of the Sun line
%%     (cylindrical shadow, no penumbra), decided at the segment's midpoint.
%%     The Sun's direction s turns once a year in the equatorial plane (the
%%     ecliptic's 23.4° tilt is ignored). The midpoint position is the window's
%%     start state coasted to it: a burn's change of trajectory inside one
%%     window is ignored for this decision.
%%   - power: solar_w in sunlight, minus housekeeping, payload and, for the part
%%     of the segment a burn runs, the thruster's electrical power
%%     T * Isp * g0 / (2 * efficiency) (the kinetic jet power estimate of
%%     §10.5). With shed_payload_during_burn (default true) the compute payload
%%     pauses for the part of the segment a burn runs: the satellite's solar
%%     power about balances its loads, so a manoeuvre is paid for by the payload.
%%     The battery is held between 0 and its capacity; reaching 0 is reported
%%     (exhausted).
%%   - heat: a first-order lumped model, C dT/dt = Q_in - G (T - T_env), with
%%     Q_in the absorbed sunlight (in sunlight) plus every electrical load
%%     (which ends as heat), solved exactly for the segment:
%%     T = T_eq + (T - T_eq) e^(-dt G / C), T_eq = T_env + Q_in / G.
-module(swarm_power).

-export([advance/1, in_sun/2, sun/1]).

-define(SEG_S, 60.0).
-define(NS, 1_000_000_000).
-define(G0, 9.80665).
-define(YEAR_S, 31557600.0).

advance(#{from_ns := From, to_ns := To, pos_m := R0, vel_mps := V0, power := P, thermal := Th} = Req) ->
    Burn = maps:get(burn, Req, undefined),
    Total = (To - From) / ?NS,
    N = max(1, ceil(Total / ?SEG_S)),
    Dt = Total / N,
    lists:foldl(fun(I, Acc) -> segment(I, Dt, From, R0, V0, Burn, P, Th, Acc) end,
                #{battery_wh => float(maps:get(battery_wh, P)), temp_k => float(maps:get(temp_k, Th)),
                  sunlit_s => 0.0, eclipse_s => 0.0, propulsion_wh => 0.0, exhausted => false},
                lists:seq(0, N - 1)).

segment(_I, Dt, _From, _R0, _V0, _Burn, _P, _Th, Acc) when Dt =< 0.0 -> Acc;
segment(I, Dt, From, R0, V0, Burn, P, Th, Acc) ->
    S0 = From + round(I * Dt * ?NS),
    S1 = From + round((I + 1) * Dt * ?NS),
    Mid = (S0 + S1) div 2,
    {ok, Rm, _, _} = swarm_orbit:propagate(R0, V0, (Mid - From) / ?NS),
    Lit = in_sun(Rm, sun(Mid)),
    {PropW, BurnFrac} = case Burn of
        #{start_ns := Bs, end_ns := Be, thrust_n := T, isp_s := Isp} = B ->
            Frac = max(0, min(Be, S1) - max(Bs, S0)) / ?NS / Dt,
            {T * Isp * ?G0 / (2 * maps:get(efficiency, B, 0.5)) * Frac, Frac};
        undefined -> {0.0, 0.0}
    end,
    Payload = case maps:get(shed_payload_during_burn, P, true) of
        true -> maps:get(payload_w, P) * (1 - BurnFrac);
        false -> maps:get(payload_w, P)
    end,
    Load = maps:get(housekeeping_w, P) + Payload + PropW,
    Solar = case Lit of true -> maps:get(solar_w, P); false -> 0.0 end,
    E0 = maps:get(battery_wh, Acc),
    E1 = E0 + (Solar - Load) * Dt / 3600,
    Cap = float(maps:get(capacity_wh, P)),
    Qin = (case Lit of true -> maps:get(absorbed_solar_w, Th); false -> 0.0 end) + Load,
    G = maps:get(conductance_w_per_k, Th),
    Teq = maps:get(env_temp_k, Th) + Qin / G,
    T0 = maps:get(temp_k, Acc),
    T1 = Teq + (T0 - Teq) * math:exp(-Dt * G / maps:get(heat_capacity_j_per_k, Th)),
    Acc#{battery_wh := min(Cap, max(0.0, E1)), temp_k := T1,
         sunlit_s := maps:get(sunlit_s, Acc) + (case Lit of true -> Dt; false -> 0.0 end),
         eclipse_s := maps:get(eclipse_s, Acc) + (case Lit of true -> 0.0; false -> Dt end),
         propulsion_wh := maps:get(propulsion_wh, Acc) + PropW * Dt / 3600,
         exhausted := maps:get(exhausted, Acc) orelse E1 =< 0.0}.

%% Cylindrical shadow: behind the Earth and within its radius of the Sun line.
in_sun(R, S) ->
    D = swarm_orbit:dot(R, S),
    D >= 0.0 orelse swarm_orbit:norm(swarm_orbit:sub(R, swarm_orbit:scale(D, S))) > swarm_orbit:earth_radius().

%% The Sun's direction at a simulation time: once around per year, equatorial.
sun(Ns) ->
    A = 2 * math:pi() * (Ns / ?NS) / ?YEAR_S,
    {math:cos(A), math:sin(A), 0.0}.
