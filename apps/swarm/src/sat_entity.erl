%% sat_entity.erl
%% A simulated satellite as an entity of eSE (ese_entity): what is particular
%% to a satellite. Its owner, the generic part (versions, commands, alerts,
%% safe hold, the Safety Validator, snapshots), is ese_owner; its API is
%% sat_owner's.
%%
%%   - Its limits (ese_limits): battery, temperature, propellant reserve, and
%%     a failed thruster, each an alert; a non-finite position or velocity, or
%%     propellant below zero, is not valid: safe_hold (SAT-010).
%%   - Its orbit and mass change only through the physics (swarm_physics): on
%%     each step the owner asks for the state at the step's time, from its own
%%     state and version, and the result is checked (its own version, the
%%     step's time, the model version and frame) before it is committed
%%     (SIM-008, §8.3).
%%   - Its one actuation is a burn (start, duration, direction, thrust and Isp
%%     from the satellite's spec); the physics integrates it, step by step, and
%%     the propellant used is what the physics says.
%%   - Station-keeping is a managed procedure (§15, SAT-008), proposed after a
%%     step (step_actions/2).
-module(sat_entity).
-behaviour(ese_entity).
-behaviour(ese_agent).

-export([init/1, telemetry/2, fault/2, limits/1, severity/1, valid/1, actions/0, validator_state/1,
         start_action/5, hold/1, advance/3, step_actions/2, report/2, summary/1, physics_state/1,
         limit_defaults/0, aggregate0/0, aggregate_merge/2, cluster_goal/2, procedures/0, plural/0]).
-export([profile/1, readings/2, api_command/3]).

-record(sat, {
    shell              :: binary(),
    plane              :: non_neg_integer(),
    cluster            :: non_neg_integer(),
    pos_m              :: {float(), float(), float()},
    vel_mps            :: {float(), float(), float()},
    mass_kg            :: float(),
    propellant_kg      :: float(),
    battery_wh         :: float(),
    temp_k             :: float(),
    thrust_n           :: float(),
    isp_s              :: float(),
    active_burn        :: undefined | map(),
    propulsion = ok    :: ok | failed,                    %% a fault injection can fail it
    orbit_fault = false :: boolean(),                     %% the orbit is not to be trusted
    battery_fault = false :: boolean()                    %% failed cells: capacity ?FAILED_BATTERY_WH
}).

-define(FAILED_BATTERY_WH, 200.0).            %% a battery with failed cells holds at most this

%% -- ese_entity -----------------------------------------------------------------

%% Spec: #{shell, plane, cluster, pos_m, vel_mps, mass_kg, propellant_kg, battery_wh, temp_k, and optionally
%% thrust_n, isp_s}.
init(Spec) ->
    {ok, #sat{shell = maps:get(shell, Spec), plane = maps:get(plane, Spec), cluster = maps:get(cluster, Spec),
              pos_m = maps:get(pos_m, Spec), vel_mps = maps:get(vel_mps, Spec),
              mass_kg = maps:get(mass_kg, Spec), propellant_kg = maps:get(propellant_kg, Spec),
              battery_wh = maps:get(battery_wh, Spec), temp_k = maps:get(temp_k, Spec),
              thrust_n = maps:get(thrust_n, Spec, maps:get(thrust_n, ese_limits:get())),
              isp_s = maps:get(isp_s, Spec, maps:get(isp_s, ese_limits:get()))}}.

%% A sample's battery_wh and temp_k; the orbit, mass and propellant change only through the physics.
telemetry(Sample, S) ->
    S#sat{battery_wh = maps:get(battery_wh, Sample, S#sat.battery_wh),
          temp_k = maps:get(temp_k, Sample, S#sat.temp_k)}.

fault(invalid_state, S) -> S#sat{orbit_fault = true};
fault(propulsion, S) -> S#sat{propulsion = failed, active_burn = undefined};
fault(battery, S) -> S#sat{battery_fault = true, battery_wh = min(S#sat.battery_wh, ?FAILED_BATTERY_WH)};
fault(clear, S) -> S#sat{orbit_fault = false, propulsion = ok, battery_fault = false}.

limits(S) ->
    L = ese_limits:get(),
    [K || {K, true} <- [
        {battery_low, S#sat.battery_wh < maps:get(battery_min_wh, L)},
        {temp_high, S#sat.temp_k > maps:get(temp_max_k, L)},
        {temp_low, S#sat.temp_k < maps:get(temp_min_k, L)},
        {propellant_reserve, S#sat.propellant_kg < maps:get(propellant_reserve_kg, L)},
        {propulsion_fault, S#sat.propulsion =/= ok}]].

severity(propulsion_fault) -> critical;
severity(_) -> warning.

valid(#sat{orbit_fault = true}) -> false;
valid(#sat{pos_m = P, vel_mps = V, propellant_kg = Prop}) ->
    finite3(P) andalso finite3(V) andalso is_float(Prop) andalso Prop >= 0.0.

finite3({X, Y, Z}) -> is_float(X) andalso is_float(Y) andalso is_float(Z);
finite3(_) -> false.

actions() -> [burn].

%% What the Safety Validator decides a burn on.
validator_state(S) ->
    #{mass_kg => S#sat.mass_kg, propellant_kg => S#sat.propellant_kg, battery_wh => S#sat.battery_wh,
      temp_k => S#sat.temp_k, active_burn => S#sat.active_burn, thrust_n => S#sat.thrust_n,
      isp_s => S#sat.isp_s, propulsion => S#sat.propulsion}.

%% A burn, with the approved decision's policy version.
start_action(#{decision := approved, policy_version := PV}, burn, #{direction := Dir, duration_s := D} = P,
             #{sim_ns := Now}, S) ->
    Start = max(Now, maps:get(start_ns, P, Now)),
    S#sat{active_burn = #{start_ns => Start, end_ns => Start + round(D * 1.0e9), direction => Dir,
                          thrust_n => S#sat.thrust_n, isp_s => S#sat.isp_s, policy_version => PV,
                          efficiency => maps:get(thruster_efficiency, ese_limits:get())}}.

hold(S) -> S#sat{active_burn = undefined}.

%% -- physics --------------------------------------------------------------------

advance(#{id := Id, version := V, sim_ns := From, lifecycle := Lifecycle}, To, S) ->
    L = ese_limits:get(),
    Req = #{sat_id => Id, state_version => V, from_ns => From, to_ns => To,
            state => #{pos_m => S#sat.pos_m, vel_mps => S#sat.vel_mps,
                       mass_kg => S#sat.mass_kg, propellant_kg => S#sat.propellant_kg},
            burn => S#sat.active_burn,
            power => #{battery_wh => S#sat.battery_wh,
                       capacity_wh => case S#sat.battery_fault of
                           true -> ?FAILED_BATTERY_WH;
                           false -> maps:get(battery_capacity_wh, L)
                       end,
                       solar_w => maps:get(solar_w, L), housekeeping_w => maps:get(housekeeping_w, L),
                       %% safe hold: the compute payload is off
                       payload_w => case Lifecycle of
                           safe_hold -> 0.0;
                           _ -> maps:get(payload_w, L)
                       end},
            thermal => #{temp_k => S#sat.temp_k, heat_capacity_j_per_k => maps:get(heat_capacity_j_per_k, L),
                         conductance_w_per_k => maps:get(conductance_w_per_k, L),
                         env_temp_k => maps:get(env_temp_k, L), absorbed_solar_w => maps:get(absorbed_solar_w, L)}},
    #{model_version := MV, frame := Frame} = swarm_physics:model(),
    case swarm_physics:advance(Req) of
        #{status := St, sat_id := Id, frame := Frame, input_state_version := V, result_epoch_ns := To, model_version := MV,
          state := #{pos_m := R, vel_mps := Vel, mass_kg := M, propellant_kg := P}, power := _} = Res when St =/= failed ->
            Burn = case S#sat.active_burn of
                #{end_ns := E} when E > To, St =:= ok -> S#sat.active_burn;
                _ -> undefined                                   %% done, or out of propellant
            end,
            #{power := #{battery_wh := Bat, temp_k := Temp}} = Res,
            {St, S#sat{pos_m = R, vel_mps = Vel, mass_kg = M, propellant_kg = P,
                       battery_wh = Bat, temp_k = Temp, active_burn = Burn}};
        Other ->
            {failed, {physics, maps:get(why, maps:get(diagnostics, Other, #{}), result_rejected)}}
    end.

%% -- station-keeping: a managed procedure (§15, SAT-008) ---------------------------
%%
%% With a goal #{goal_type := station_keeping, target_alt_km, tolerance_km}, after
%% each step, if no burn is running, its thruster works and it is active, the
%% satellite runs the station-keeping version its shell is assigned
%% (ese_procedures: the active one, or a canary): if its mean altitude
%% (semi-major axis minus the Earth's radius) is outside target ± tolerance, it
%% proposes a burn, prograde to rise or retrograde to sink, sized from the
%% change of semi-major axis it needs (Δv ≈ v·Δa / 2a), times the version's
%% gain, within its minimum and maximum burn. A version under test in simulation
%% is evaluated beside it, without executing, and the agreement counted. No
%% model is involved. The burn goes through the Safety Validator (ese_owner).
step_actions(#{objective := #{goal_type := station_keeping} = G, lifecycle := active, id := Sat, version := Ver},
             #sat{active_burn = undefined, propulsion = ok} = S) ->
    Id = <<"station-keeping">>,
    case ese_procedures:for(Id, S#sat.shell) of
        #{run := none} -> [];                                   %% no version in use
        #{run := {V, P}, shadow := Shadow} ->
            ets:update_counter(ese_procedure_stats, {Id, V, evaluations}, 1, {{Id, V, evaluations}, 0}),
            Run = sk_decision(G, P, S),
            _ = case Shadow of
                {SV, SP} when SV =/= V ->
                    Would = sk_decision(G, SP, S),
                    ese_procedures:shadow_report(Id, SV, agree(Run, Would), Would =/= none);
                _ -> ok
            end,
            case Run of
                none -> [];
                {Dir, Dur} ->
                    Key = iolist_to_binary(["sk/v", integer_to_binary(V), "/", Sat, "/", integer_to_binary(Ver)]),
                    [#{procedure => Id, version => V, key => Key, type => burn,
                       payload => #{direction => Dir, duration_s => Dur},
                       event => {procedure_burn, #{procedure => Id, version => V, direction => Dir, duration_s => Dur}}}]
            end
    end;
step_actions(_, _) -> [].

%% What a station-keeping version decides: none, or {Direction, Seconds}.
sk_decision(#{target_alt_km := Target} = G, P, S) ->
    Tol = maps:get(tolerance_km, G, 0.5),
    Alt = altitude_km(S),
    case abs(Alt - Target) > Tol of
        false -> none;
        true ->
            A = swarm_orbit:norm(S#sat.pos_m),
            Dv = swarm_orbit:norm(S#sat.vel_mps) * abs(Target - Alt) * 1000.0 / (2 * A),
            Dur = max(maps:get(min_burn_s, P), min(maps:get(max_burn_s, P),
                      round(maps:get(gain, P) * Dv * S#sat.mass_kg / S#sat.thrust_n))),
            {case Alt < Target of true -> prograde; false -> retrograde end, Dur}
    end.

agree(none, none) -> true;
agree({D, A}, {D, B}) -> abs(A - B) =< 0.1 * max(A, B);
agree(_, _) -> false.

altitude_km(#sat{pos_m = R, vel_mps = V}) ->
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    (A - swarm_orbit:earth_radius()) / 1000.0.

%% -- views ----------------------------------------------------------------------

%% Its figures in the summary its cluster manager aggregates.
report(_Ctx, S) ->
    Alt = altitude_km(S),
    #{alt_sum_km => Alt, alt_min_km => Alt, alt_max_km => Alt,
      propellant_min_kg => S#sat.propellant_kg, propellant_sum_kg => S#sat.propellant_kg}.

physics_state(S) ->
    #{pos_m => S#sat.pos_m, vel_mps => S#sat.vel_mps, mass_kg => S#sat.mass_kg, propellant_kg => S#sat.propellant_kg,
      active_burn => S#sat.active_burn}.

summary(S) ->
    #{shell => S#sat.shell, plane => S#sat.plane, cluster => S#sat.cluster,
      propellant_kg => S#sat.propellant_kg, battery_wh => S#sat.battery_wh, temp_k => S#sat.temp_k,
      burning => S#sat.active_burn =/= undefined}.

%% -- for the rest of the engine ---------------------------------------------------

%% Synthetic scenario defaults (§10.5, Appendix C).
limit_defaults() ->
    #{battery_min_wh => 400.0,
      temp_min_k => 220.0,
      temp_max_k => 350.0,
      propellant_reserve_kg => 2.0,
      %% the generic electric thruster every satellite has unless its spec says
      %% otherwise: synthetic values, not any operator's (§10.5)
      thrust_n => 0.05,
      isp_s => 1500.0,
      thruster_efficiency => 0.5,
      %% power and heat (swarm_power), synthetic: an orbital compute satellite whose
      %% solar power about balances its loads over an orbit with ~38% in shadow
      battery_capacity_wh => 5000.0,
      solar_w => 3000.0,
      housekeeping_w => 300.0,
      payload_w => 1500.0,
      heat_capacity_j_per_k => 2.0e5,
      conductance_w_per_k => 50.0,
      env_temp_k => 250.0,
      absorbed_solar_w => 1500.0}.

%% Altitude and propellant in the managers' aggregates.
aggregate0() ->
    #{alt_sum_km => 0.0, alt_min_km => null, alt_max_km => null, propellant_min_kg => null, propellant_sum_kg => 0.0}.

aggregate_merge(A, B) ->
    #{alt_sum_km => maps:get(alt_sum_km, A, 0.0) + maps:get(alt_sum_km, B, 0.0),
      alt_min_km => min_null(maps:get(alt_min_km, A, null), maps:get(alt_min_km, B, null)),
      alt_max_km => max_null(maps:get(alt_max_km, A, null), maps:get(alt_max_km, B, null)),
      propellant_min_kg => min_null(maps:get(propellant_min_kg, A, null), maps:get(propellant_min_kg, B, null)),
      propellant_sum_kg => maps:get(propellant_sum_kg, A, 0.0) + maps:get(propellant_sum_kg, B, 0.0)}.

max_null(null, B) -> B;
max_null(A, null) -> A;
max_null(A, B) -> max(A, B).

min_null(null, B) -> B;
min_null(A, null) -> A;
min_null(A, B) -> min(A, B).

%% A formation goal, at a cluster: keep station at the cluster's mean altitude,
%% from its latest aggregate (a radial formation: one altitude band per cluster).
cluster_goal(#{payload := #{goal_type := formation} = P} = Goal, #{n := N, alt_sum_km := Sum}) when N > 0 ->
    Goal#{payload := #{goal_type => station_keeping, target_alt_km => Sum / N,
                       tolerance_km => maps:get(tolerance_km, P, 0.5), formation => true}};
cluster_goal(Goal, _Latest) -> Goal.

%% Station-keeping v1, as Phase 0 built it.
procedures() ->
    [#{id => <<"station-keeping">>, version => 1,
       purpose => <<"keep the mean altitude within the goal's tolerance">>,
       trigger => <<"a station_keeping goal; after each clock step">>,
       preconditions => [active, propulsion_ok, no_burn_running],
       allowed_actions => [{burn, prograde}, {burn, retrograde}],
       params => #{gain => 1.0, min_burn_s => 60, max_burn_s => 3000},
       evidence => #{min_shadow_decisions => 100, min_executions => 50, max_failure_rate => 0.5,
                     max_safety_violations => 0},
       status => active, approvals => [#{by => <<"installation">>, scripted => true, for => active}],
       previous => none}].

plural() -> "satellites".

%% -- its eagent owner (ese_agent) -------------------------------------------------

%% A satellite's part of its eagent owner's profile (ese_eagent adds the device API, the
%% monitor, its cluster and the instructions around these).
profile(#{id := Id} = Spec) ->
    L = ese_limits:get(),
    Metric = fun(Name, Unit, Desc, Range) -> maps:merge(#{<<"name">> => Name, <<"unit">> => Unit, <<"description">> => Desc}, Range) end,
    #{owner_of => [<<"simulated satellite ">>, Id],
      name => <<"Satellite ", Id/binary>>,
      description => iolist_to_binary(["Simulated satellite in shell ", maps:get(shell, Spec), "."]),
      metrics => [Metric(<<"altitude_km">>, <<"km">>, <<"mean altitude">>, #{}),
                  Metric(<<"battery_wh">>, <<"Wh">>, <<"battery energy">>, #{<<"min">> => maps:get(battery_min_wh, L)}),
                  Metric(<<"temp_k">>, <<"K">>, <<"temperature">>, #{<<"min">> => maps:get(temp_min_k, L),
                                                                   <<"max">> => maps:get(temp_max_k, L)}),
                  Metric(<<"propellant_kg">>, <<"kg">>, <<"propellant left">>,
                         #{<<"min">> => maps:get(propellant_reserve_kg, L)})]
               %% a member of a physical formation: its distance from its place in it
               ++ [Metric(<<"formation_error_m">>, <<"m">>, <<"distance from its place in the formation">>,
                          #{<<"max">> => 30.0}) || is_map_key(formation, Spec)],
      manual => manual(L),
      depends_on => [F || F <- [maps:get(formation, Spec, undefined)], F =/= undefined]}.

%% The satellite's operating manual, when its owner may act on it.
manual(L) ->
    io_lib:format("~n~nThe satellite's API (device_api): GET /status returns its state; POST /commands with "
                  "{\"type\": \"safe_hold\"} puts it in safe hold (payload off, no burns), "
                  "{\"type\": \"resume\"} returns it to operation; {\"type\": \"burn\", \"direction\": "
                  "\"prograde\" or \"retrograde\", \"duration_s\": seconds} starts a thruster burn now (the "
                  "satellite's Safety Validator may refuse it). A command waits for your human owner's "
                  "approval before it is sent.~n"
                  "Burns are made only as the cluster's manager plans them (collision avoidance, station keeping): "
                  "send exactly the direction and duration it gives, after checking the satellite can do it.~n"
                  "A satellite in a formation: when the formation's manager asks for consent to a maneuver of the "
                  "whole formation (relocation, reshape), check the satellite (battery, propellant) and, if it can "
                  "take part, send {\"type\": \"formation_consent\", \"formation\": id, \"maneuver\": kind}.~n"
                  "Operating rule: if battery_wh is below its minimum of ~p Wh, the satellite is put in safe hold. "
                  "Check the readings yourself before acting; do not act on a report alone.",
                  [maps:get(battery_min_wh, L)]).

%% Its readings after a step, for its eagent owner.
readings(_Ctx, S) ->
    #{<<"altitude_km">> => altitude_km(S), <<"battery_wh">> => S#sat.battery_wh,
      <<"temp_k">> => S#sat.temp_k, <<"propellant_kg">> => S#sat.propellant_kg}.

%% A command its owner sends through the device API (ese_device_api), besides safe_hold and resume:
%% a burn that starts now, or its consent to its formation's maneuver (to the formation's manager).
api_command(_Id, #{<<"type">> := <<"burn">>, <<"direction">> := D, <<"duration_s">> := Dur}, #{sim_ns := Now})
  when (D =:= <<"prograde">> orelse D =:= <<"retrograde">>), is_number(Dur), Dur > 0 ->
    {command, burn, #{direction => binary_to_atom(D), duration_s => float(Dur), start_ns => Now}};
api_command(Id, #{<<"type">> := <<"formation_consent">>, <<"formation">> := F, <<"maneuver">> := K}, _Status) ->
    case swarm_formations:consent(Id, F, K) of
        ok -> {reply, 200, #{consent => recorded, formation => F, maneuver => K}};
        {error, Why} -> {reply, 409, #{error => Why}}
    end;
api_command(_, _, _) ->
    {error, <<"type must be safe_hold, resume, burn with direction (prograde or retrograde) and duration_s, "
              "or formation_consent with formation and maneuver">>}.
