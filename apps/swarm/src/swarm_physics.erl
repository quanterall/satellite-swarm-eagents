%% swarm_physics.erl
%% The physics service's contract (specification §10.8, SIM-007): a pure,
%% deterministic calculation from a versioned input to a versioned result.
%% It mutates nothing: the satellite's owner checks the result and commits it
%% (SIM-008).
%%
%% advance(Request) with Request:
%%   sat_id, state_version          whose state, at which version
%%   from_ns, to_ns                 the window, integer nanoseconds of simulation time
%%   state                          #{pos_m, vel_mps, mass_kg, propellant_kg}
%%   burn                           undefined | #{start_ns, end_ns, thrust_n, isp_s, direction, efficiency}
%%   power, thermal                 optional: the power and thermal state (swarm_power); with
%%                                  them the result has power => #{battery_wh, temp_k, sunlit_s,
%%                                  eclipse_s, propulsion_wh, exhausted}
%% returns
%%   #{status => ok | partial | failed, model => ?MODEL, model_version => ?VERSION,
%%     sat_id, input_state_version, result_epoch_ns, frame,
%%     state => #{pos_m, vel_mps, mass_kg, propellant_kg},
%%     consumed_propellant_kg, burn_s, diagnostics => #{kepler_iterations, rk4_steps, why}}
%%
%% Coasting is the exact two-body solution (swarm_orbit:propagate/3). A burn
%% is integrated with fourth-order Runge-Kutta in steps of at most ?BURN_STEP_S
%% seconds: gravity plus thrust T/m along the burn's direction, taken from the
%% current state in each step (prograde, retrograde, radial_out, radial_in,
%% normal, antinormal), and mass flow m_dot = T / (Isp * g0), g0 = 9.80665 m/s^2.
%% A burn that would use more propellant than is left stops when it is used
%% up: status partial.
-module(swarm_physics).

-export([advance/1, model/0]).

-define(MODEL, <<"two-body+rk4-thrust+power-thermal">>).
-define(VERSION, 2).          %% 2: power and thermal (swarm_power)
-define(G0, 9.80665).
-define(BURN_STEP_S, 1.0).
-define(NS, 1_000_000_000).

model() -> #{model => ?MODEL, model_version => ?VERSION, frame => swarm_orbit:frame(), g0 => ?G0}.

advance(#{sat_id := Id, state_version := Ver, from_ns := From, to_ns := To, state := St} = Req)
  when is_integer(From), is_integer(To), To >= From ->
    Base = #{model => ?MODEL, model_version => ?VERSION, sat_id => Id, input_state_version => Ver,
             result_epoch_ns => To, frame => swarm_orbit:frame()},
    case check_inputs(St, maps:get(burn, Req, undefined)) of
        ok -> run(From, To, St, Req, Base);
        {error, Why} -> Base#{status => failed, diagnostics => #{why => Why}}
    end;
advance(Req) ->
    #{status => failed, model => ?MODEL, model_version => ?VERSION,
      sat_id => maps:get(sat_id, Req, null), diagnostics => #{why => malformed_request}}.

run(From, To, St, Req, Base) ->
    Burn = clip(maps:get(burn, Req, undefined), From, To),
    try segments(From, To, Burn, St, #{kepler_iterations => 0, rk4_steps => 0, burn_s => 0.0, why => null}) of
        {St1, Diag} ->
            Used = maps:get(propellant_kg, St) - maps:get(propellant_kg, St1),
            R0 = Base#{status => case maps:get(why, Diag) of null -> ok; _ -> partial end,
                       state => St1, consumed_propellant_kg => Used,
                       burn_s => maps:get(burn_s, Diag), diagnostics => maps:remove(burn_s, Diag)},
            case Req of
                #{power := P, thermal := Th} ->
                    %% the burn as it actually ran: shortened if the propellant ran out
                    PBurn = case Burn of
                        undefined -> undefined;
                        #{start_ns := Bs} = B -> B#{end_ns := Bs + round(maps:get(burn_s, Diag) * ?NS)}
                    end,
                    R0#{power => swarm_power:advance(#{from_ns => From, to_ns => To, pos_m => maps:get(pos_m, St),
                                                       vel_mps => maps:get(vel_mps, St), burn => PBurn,
                                                       power => P, thermal => Th})};
                _ -> R0
            end
    catch
        throw:{failed, Why} -> Base#{status => failed, diagnostics => #{why => Why}};
        %% anything else (an arithmetic error on extreme inputs) is a failed result
        %% too, never a crash of the owner that asked
        C:E -> Base#{status => failed, diagnostics => #{why => {C, E}}}
    end.

%% The inputs a calculation needs, all physically meaningful (SIM-007).
check_inputs(#{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P}, Burn) ->
    Checks = [{position, vec(R) andalso swarm_orbit:norm(R) > 0.0},
              {velocity, vec(V)},
              {mass, is_float(M) andalso M > 0.0},
              {propellant, is_float(P) andalso P >= 0.0 andalso is_float(M) andalso P < M},
              {burn, burn_ok(Burn)}],
    case [K || {K, false} <- Checks] of
        [] -> ok;
        Bad -> {error, {invalid_input, Bad}}
    end;
check_inputs(_, _) -> {error, {invalid_input, [state]}}.

vec({X, Y, Z}) -> is_float(X) andalso is_float(Y) andalso is_float(Z);
vec(_) -> false.

burn_ok(undefined) -> true;
burn_ok(#{start_ns := S, end_ns := E, thrust_n := T, isp_s := I, direction := _})
  when is_integer(S), is_integer(E), E > S, is_number(T), T > 0, is_number(I), I > 0 -> true;
burn_ok(_) -> false.

%% The part of a burn inside the window.
clip(undefined, _, _) -> undefined;
clip(#{start_ns := S, end_ns := E} = B, From, To) when E > From, S < To ->
    B#{start_ns := max(S, From), end_ns := min(E, To)};
clip(_, _, _) -> undefined.

%% coast to the burn, burn, coast to the end
segments(From, To, undefined, St, D) -> coast(From, To, St, D);
segments(From, To, #{start_ns := S, end_ns := E} = B, St, D) ->
    {St1, D1} = coast(From, S, St, D),
    {St2, D2} = burn(S, E, B, St1, D1),
    coast(E, To, St2, D2).

coast(From, To, St, D) when To =< From -> {St, D};
coast(From, To, #{pos_m := R, vel_mps := V} = St, D) ->
    case swarm_orbit:propagate(R, V, (To - From) / ?NS) of
        {ok, R1, V1, It} -> {St#{pos_m := R1, vel_mps := V1}, D#{kepler_iterations := maps:get(kepler_iterations, D) + It}};
        {error, Why} -> throw({failed, Why})
    end.

burn(From, To, _B, St, D) when To =< From -> {St, D};
burn(From, To, #{thrust_n := T, isp_s := Isp, direction := Dir} = B, St, D) ->
    Mdot = T / (Isp * ?G0),
    Dt = min(?BURN_STEP_S, (To - From) / ?NS),
    #{propellant_kg := P} = St,
    case P =< 0.0 of
        true ->
            coast(From, To, St, D#{why := propellant_exhausted});
        false ->
            H = min(Dt, P / Mdot),                       %% the last step uses what is left
            St1 = rk4(St, H, T, Mdot, Dir),
            Next = From + round(H * ?NS),
            D1 = D#{rk4_steps := maps:get(rk4_steps, D) + 1, burn_s := maps:get(burn_s, D) + H},
            case H < Dt of
                true -> {St2, D2} = coast(Next, To, St1, D1), {St2, D2#{why := propellant_exhausted}};
                false -> burn(Next, To, B, St1, D1)
            end
    end.

%% One RK4 step of y = (r, v, m) under gravity and thrust along Dir.
rk4(#{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = St, H, T, Mdot, Dir) ->
    F = fun({Ri, Vi, Mi}) -> {Vi, accel(Ri, Vi, Mi, T, Dir), -Mdot} end,
    Y = {R, V, M},
    K1 = F(Y),
    K2 = F(step(Y, K1, H / 2)),
    K3 = F(step(Y, K2, H / 2)),
    K4 = F(step(Y, K3, H)),
    {R1, V1, M1} = combine(Y, K1, K2, K3, K4, H),
    St#{pos_m := R1, vel_mps := V1, mass_kg := M1, propellant_kg := P - (M - M1)}.

accel(R, V, M, T, Dir) ->
    G = swarm_orbit:scale(-swarm_orbit:mu() / math:pow(swarm_orbit:norm(R), 3), R),
    swarm_orbit:add(G, swarm_orbit:scale(T / M, direction(Dir, R, V))).

direction(prograde, _R, V) -> swarm_orbit:unit(V);
direction(retrograde, _R, V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(V));
direction(radial_out, R, _V) -> swarm_orbit:unit(R);
direction(radial_in, R, _V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(R));
direction(normal, R, V) -> swarm_orbit:unit(swarm_orbit:cross(R, V));
direction(antinormal, R, V) -> swarm_orbit:scale(-1.0, swarm_orbit:unit(swarm_orbit:cross(R, V)));
direction(Other, _, _) -> throw({failed, {unknown_direction, Other}}).

step({R, V, M}, {DR, DV, DM}, H) ->
    {swarm_orbit:add(R, swarm_orbit:scale(H, DR)), swarm_orbit:add(V, swarm_orbit:scale(H, DV)), M + H * DM}.

combine({R, V, M}, {R1, V1, M1}, {R2, V2, M2}, {R3, V3, M3}, {R4, V4, M4}, H) ->
    W = fun(A, B, C, D) -> swarm_orbit:scale(H / 6, swarm_orbit:add(swarm_orbit:add(A, swarm_orbit:scale(2.0, B)),
                                                                     swarm_orbit:add(swarm_orbit:scale(2.0, C), D))) end,
    {swarm_orbit:add(R, W(R1, R2, R3, R4)), swarm_orbit:add(V, W(V1, V2, V3, V4)),
     M + H / 6 * (M1 + 2 * M2 + 2 * M3 + M4)}.
