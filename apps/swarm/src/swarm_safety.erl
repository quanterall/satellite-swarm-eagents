%% swarm_safety.erl
%% The Safety Validator's decision (specification §12): a pure, deterministic
%% function of a command, a snapshot of the satellite's state and a versioned
%% policy. The same inputs give the same decision on every run and node.
%%
%% validate(Request, Policy) with Request:
%%   command_id, sat_id, type (burn), payload #{direction, duration_s},
%%   expected_state_version, source_epoch, deadline_sim_ns,
%%   state #{version, epoch, lifecycle, sim_ns, mass_kg, propellant_kg,
%%           battery_wh, temp_k, active_burn, thrust_n, isp_s, last_telemetry_ns}
%% returns #{decision, reason_codes, policy_version, command_id, sat_id,
%%           sim_ns, input_state_version, figures => #{delta_v_mps, propellant_kg,
%%           energy_wh, electrical_power_w}}
%% with decision (§12.3):
%%   approved    every check passes
%%   rejected    a deterministic check fails (bounds, propellant, power,
%%               thermal, conflict, a stale version, a malformed command)
%%   cancelled   the command expired
%%   safe_hold   the satellite is in safe_hold: no manoeuvre
%%   deferred    data the decision needs are stale (telemetry older than
%%               telemetry_max_age_s): decide again when they are fresh
%%
%% Electrical power is the kinetic jet power estimate of §10.5,
%% P = T * Isp * g0 / (2 * efficiency), labelled as such; the energy of the
%% burn must leave at least battery_min_wh in the battery.
-module(swarm_safety).

-export([validate/2, policy/0, load_policy/0, default_policy/0]).

-define(KEY, {?MODULE, policy}).
-define(G0, 9.80665).
-define(DIRECTIONS, [prograde, retrograde, radial_out, radial_in, normal, antinormal]).

default_policy() ->
    #{version => <<"safety-policy-1">>,
      max_delta_v_mps => 5.0,
      max_burn_s => 3600,
      min_propellant_reserve_kg => 2.0,
      efficiency => 0.5,                          %% synthetic thruster efficiency (§10.5)
      battery_min_wh => 400.0,
      temp_min_k => 230.0,
      temp_max_k => 340.0,
      telemetry_max_age_s => undefined,           %% undefined: no telemetry freshness check
      deferred_max_pending => 1000,               %% per shard (SAFE-008)
      deferred_max_age_s => 600}.

load_policy() ->
    persistent_term:put(?KEY, maps:merge(default_policy(), application:get_env(swarm, safety_policy, #{}))).

policy() -> persistent_term:get(?KEY, default_policy()).

validate(#{command_id := Cmd, sat_id := Sat, state := St} = Req, #{version := PV} = P) ->
    Base = #{command_id => Cmd, sat_id => Sat, policy_version => PV,
             sim_ns => maps:get(sim_ns, St, null), input_state_version => maps:get(version, St, null)},
    case schema(Req, P) of
        {error, Why} -> Base#{decision => rejected, reason_codes => Why, figures => #{}};
        {ok, Dir, Dur} -> checks(Req, St, Dir, Dur, P, Base)
    end;
validate(Req, #{version := PV}) ->
    #{command_id => maps:get(command_id, Req, null), sat_id => maps:get(sat_id, Req, null), policy_version => PV,
      decision => rejected, reason_codes => [malformed], figures => #{}}.

schema(#{type := burn, payload := #{direction := Dir, duration_s := D}, deadline_sim_ns := Dl,
         state := #{sim_ns := _, mass_kg := _, propellant_kg := _, thrust_n := _, isp_s := _}}, _P)
  when is_number(D), D > 0, is_integer(Dl) ->
    case lists:member(Dir, ?DIRECTIONS) of
        true -> {ok, Dir, D};
        false -> {error, [unknown_direction]}
    end;
schema(#{type := burn}, _) -> {error, [malformed]};
schema(_, _) -> {error, [not_a_propulsion_command]}.

checks(Req, St, _Dir, Dur, P, Base) ->
    #{sim_ns := Now, mass_kg := M, propellant_kg := Prop, thrust_n := T, isp_s := Isp} = St,
    Mdot = T / (Isp * ?G0),
    Used = Mdot * Dur,
    Dv = case M - Used > 0 of
        true -> Isp * ?G0 * math:log(M / (M - Used));
        false -> infinity
    end,
    PowerW = T * Isp * ?G0 / (2 * maps:get(efficiency, P)),
    EnergyWh = PowerW * Dur / 3600,
    Figures = #{delta_v_mps => Dv, propellant_kg => Used, electrical_power_w => PowerW, energy_wh => EnergyWh},
    Expected = maps:get(expected_state_version, Req, undefined),
    Version = maps:get(version, St, undefined),
    Stale = case maps:get(telemetry_max_age_s, P) of
        undefined -> false;
        MaxAge -> Now - maps:get(last_telemetry_ns, St, 0) > MaxAge * 1_000_000_000
    end,
    Reject = [R || {R, true} <- [
        {stale_state_version, Expected =/= Version},
        {obsolete_epoch, maps:get(source_epoch, Req, 0) < maps:get(epoch, St, 0)},
        {delta_v_exceeds_limit, Dv =:= infinity orelse Dv > maps:get(max_delta_v_mps, P)},
        {burn_too_long, Dur > maps:get(max_burn_s, P)},
        {propellant_reserve, Prop - Used < maps:get(min_propellant_reserve_kg, P)},
        {insufficient_power, maps:get(battery_wh, St, 0.0) - EnergyWh < maps:get(battery_min_wh, P)},
        {thermal_envelope, not in_range(maps:get(temp_k, St, null), maps:get(temp_min_k, P), maps:get(temp_max_k, P))},
        {conflicting_burn, overlaps(maps:get(active_burn, St, undefined), Now)},
        {propulsion_fault, maps:get(propulsion, St, ok) =/= ok}]],
    {Decision, Reasons} = if
        Now > map_get(deadline_sim_ns, Req) -> {cancelled, [command_expired]};
        map_get(lifecycle, St) =:= safe_hold -> {safe_hold, [safe_hold]};
        Reject =/= [] -> {rejected, Reject};
        Stale -> {deferred, [stale_telemetry]};
        true -> {approved, []}
    end,
    Base#{decision => Decision, reason_codes => Reasons, figures => Figures}.

in_range(V, Lo, Hi) when is_number(V) -> V >= Lo andalso V =< Hi;
in_range(_, _, _) -> false.

overlaps(#{end_ns := E}, Now) -> E > Now;
overlaps(_, _) -> false.
