%% sat_rules.erl
%% A satellite's burns, judged for eSE's Safety Validator (ese_rules): a burn
%% in a known direction, within the policy's Δv and duration, leaving the
%% propellant reserve and the battery's minimum, in the thermal envelope, not
%% overlapping a running burn, with a working thruster.
%%
%% Electrical power is the kinetic jet power estimate of §10.5,
%% P = T * Isp * g0 / (2 * efficiency), labelled as such; the energy of the
%% burn must leave at least battery_min_wh in the battery.
-module(sat_rules).
-behaviour(ese_rules).

-export([default_policy/0, schema/2, checks/4, violations/0]).

-define(G0, 9.80665).
-define(DIRECTIONS, [prograde, retrograde, radial_out, radial_in, normal, antinormal]).

%% What a procedure's burn must never be rejected for.
violations() ->
    [delta_v_exceeds_limit, burn_too_long, propellant_reserve, thermal_envelope, conflicting_burn,
     unknown_direction, malformed].

default_policy() ->
    #{version => <<"safety-policy-1">>,
      max_delta_v_mps => 5.0,
      max_burn_s => 3600,
      min_propellant_reserve_kg => 2.0,
      efficiency => 0.5,                          %% synthetic thruster efficiency (§10.5)
      battery_min_wh => 400.0,
      temp_min_k => 230.0,
      temp_max_k => 340.0}.

schema(#{type := burn, payload := #{direction := Dir, duration_s := D}, deadline_sim_ns := Dl,
         state := #{sim_ns := _, mass_kg := _, propellant_kg := _, thrust_n := _, isp_s := _}}, _P)
  when is_number(D), D > 0, is_integer(Dl) ->
    case lists:member(Dir, ?DIRECTIONS) of
        true -> {ok, D};
        false -> {error, [unknown_direction]}
    end;
schema(#{type := burn}, _) -> {error, [malformed]};
schema(_, _) -> {error, [not_a_propulsion_command]}.

checks(_Req, St, Dur, P) ->
    #{sim_ns := Now, mass_kg := M, propellant_kg := Prop, thrust_n := T, isp_s := Isp} = St,
    Mdot = T / (Isp * ?G0),
    Used = Mdot * Dur,
    Dv = case M - Used > 0 of
        true -> Isp * ?G0 * math:log(M / (M - Used));
        false -> infinity
    end,
    PowerW = T * Isp * ?G0 / (2 * maps:get(efficiency, P)),
    EnergyWh = PowerW * Dur / 3600,
    Reject = [R || {R, true} <- [
        {delta_v_exceeds_limit, Dv =:= infinity orelse Dv > maps:get(max_delta_v_mps, P)},
        {burn_too_long, Dur > maps:get(max_burn_s, P)},
        {propellant_reserve, Prop - Used < maps:get(min_propellant_reserve_kg, P)},
        {insufficient_power, maps:get(battery_wh, St, 0.0) - EnergyWh < maps:get(battery_min_wh, P)},
        {thermal_envelope, not in_range(maps:get(temp_k, St, null), maps:get(temp_min_k, P), maps:get(temp_max_k, P))},
        {conflicting_burn, overlaps(maps:get(active_burn, St, undefined), Now)},
        {propulsion_fault, maps:get(propulsion, St, ok) =/= ok}]],
    {Reject, #{delta_v_mps => Dv, propellant_kg => Used, electrical_power_w => PowerW, energy_wh => EnergyWh}}.

in_range(V, Lo, Hi) when is_number(V) -> V >= Lo andalso V =< Hi;
in_range(_, _, _) -> false.

overlaps(#{end_ns := E}, Now) -> E > Now;
overlaps(_, _) -> false.
