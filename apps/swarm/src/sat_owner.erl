%% sat_owner.erl
%% The light owner of one simulated satellite: one process holding the
%% satellite's hot operational state (specification §8.4, Appendix A) and
%% deciding about it.
%%
%%   - It owns the state and its state_version (SAT-001): every change it
%%     commits increments the version.
%%   - Telemetry updates it, and each update is checked against the limits
%%     (swarm_limits): a violated limit raises an alert, a value back in its
%%     range clears it (SAT-004, SAT-005). At most max_active_alerts are kept.
%%   - Critical state that is not valid (a non-finite position or velocity,
%%     propellant below zero) puts it in safe_hold (SAT-010).
%%   - A command is accepted only for the current state_version, before its
%%     deadline, from the current manager epoch, and not in safe_hold unless
%%     it is essential (SAT-006). Its outcome and the resulting version are
%%     recorded (SAT-007). A repeated idempotency key returns the first
%%     outcome and repeats no effect (§14.5).
%%
%%   - Its orbit and mass change only through the physics (swarm_physics):
%%     on each step of the simulation clock its partition's stepper sends
%%     {advance, ToNs, ClockEpoch}; the owner asks the physics for the state at
%%     ToNs from its own state and version, checks the result (its own
%%     version, the step's time, the model version) and only then commits it
%%     as its next version (SIM-008, §8.3). A step from an older clock epoch
%%     than one already seen is refused (CLK-001 fencing).
%%   - An accepted burn command schedules a burn (start, duration, direction,
%%     thrust and Isp from the satellite's spec); the physics integrates it,
%%     step by step, and the propellant used is what the physics says.
%%
%%   - Every burn goes through the Safety Validator (swarm_safety_shard) with
%%     a snapshot of this state (SAFE-001). The only function that starts a
%%     burn, start_burn/3, takes the validator's approved decision as its
%%     argument: no other path can (SAFE-INV-01, SAFE-005). A deferred burn
%%     waits here (at most ?MAX_DEFERRED) and is decided again when fresh
%%     telemetry arrives, on the fresher state; the validator ends it if it
%%     waits too long ({deferral_ended, ...}). A validator that cannot be
%%     reached rejects the burn (validator_unavailable): it is never skipped.
%%
%% The only process an owner waits on is its Safety Validator shard, for a
%% burn. No model, no store.
-module(sat_owner).
-behaviour(gen_server).

-export([start_link/1, telemetry/2, telemetry_sync/2, command/2, status/1, hot_state/1, physics_state/1,
         inject_fault/2]).
-export([init/1, handle_continue/2, handle_call/3, handle_cast/2, handle_info/2]).

-record(sat, {
    id                 :: binary(),
    shell              :: binary(),
    plane              :: non_neg_integer(),
    cluster            :: non_neg_integer(),
    lifecycle = initializing :: provisioned | initializing | active | degraded | safe_hold | retiring,
    version = 0        :: non_neg_integer(),
    epoch = 0          :: non_neg_integer(),           %% manager epoch it obeys
    sim_ns = 0         :: integer(),
    pos_m              :: {float(), float(), float()},
    vel_mps            :: {float(), float(), float()},
    mass_kg            :: float(),
    propellant_kg      :: float(),
    battery_wh         :: float(),
    temp_k             :: float(),
    thrust_n           :: float(),
    isp_s              :: float(),
    clock_epoch = 0    :: non_neg_integer(),
    active_burn        :: undefined | map(),
    cluster_mgr        :: undefined | binary(),           %% its manager, for summaries
    objective          :: undefined | map(),              %% its current goal
    last_telemetry_ns = 0 :: integer(),
    propulsion = ok    :: ok | failed,                    %% a fault injection can fail it
    orbit_fault = false :: boolean(),                     %% the orbit is not to be trusted
    battery_fault = false :: boolean(),                   %% failed cells: capacity ?FAILED_BATTERY_WH
    deferred = []      :: [{binary(), map(), pid() | undefined}],  %% {CommandId, Envelope, ReplyTo}
    snapshot_ns = 0    :: integer(),                       %% simulation time of the last snapshot
    alerts = []        :: [{atom(), integer(), integer()}],  %% {Key, FirstSeenNs, LastSeenNs}
    recent = []        :: [{binary(), map()}],               %% {IdempotencyKey, Outcome}, newest first
    last_command       :: undefined | {binary(), atom()}
}).

%% a cache of the last few outcomes: the store's ledger answers every duplicate
%% exactly, so this only saves a lookup; at 16 entries it cost ~2.4 KB more per
%% owner at 100,000 satellites
-define(MAX_RECENT, 4).
-define(MAX_DEFERRED, 4).
-define(FAILED_BATTERY_WH, 200.0).            %% a battery with failed cells holds at most this

%% -- API ----------------------------------------------------------------------

%% Spec: #{id, shell, plane, cluster, pos_m, vel_mps, mass_kg, propellant_kg,
%% battery_wh, temp_k, sim_ns}.
start_link(Spec) -> gen_server:start_link(?MODULE, Spec, []).

%% A sensor sample: #{sim_ns, and any of battery_wh, temp_k}. The orbit, mass
%% and propellant are not sensor readings here: they change only through the
%% physics (or a fault injection). A sample older than the last one is
%% ignored, so a late sample never overwrites newer readings; a sample never
%% moves the owner's simulation time.
%% Asynchronous; telemetry_sync/2 waits for it and says whether it was used.
telemetry(Pid, Sample) -> gen_server:cast(Pid, {telemetry, Sample}).
telemetry_sync(Pid, Sample) -> gen_server:call(Pid, {telemetry, Sample}).

%% A command envelope (§14.2): #{command_id, idempotency_key, type,
%% expected_state_version, source_epoch, deadline_sim_ns, payload}.
%% {accepted | rejected, Outcome}.
command(Pid, Env) -> gen_server:call(Pid, {command, Env}).

%% Faults for tests and scenarios (§14.3 FaultInjection):
%%   invalid_state   the orbit becomes invalid: safe hold (SAT-010)
%%   propulsion      the thruster fails: alert, no burn approved
%%   battery         battery cells fail: its capacity drops to ?FAILED_BATTERY_WH, below
%%                   the battery limit, so the satellite stays degraded until cleared
%%   clear           both cleared (a held satellite still needs a resume)
inject_fault(Pid, Fault) -> gen_server:call(Pid, {fault, Fault}).

%% The physical state, for checks and replay comparisons.
physics_state(Pid) -> gen_server:call(Pid, physics_state).

%% A concise summary (§8.1: no histories in routine status).
status(Pid) -> gen_server:call(Pid, status).

%% The hot state, serialized as it would be checkpointed (SAT-011).
hot_state(Pid) -> gen_server:call(Pid, hot_state).

%% -- gen_server ---------------------------------------------------------------

%% A new satellite from its spec, or {restore, Id}: its last committed state
%% from the store, after a crash (REC-002). A restored owner first catches up
%% with the clock's committed time, through the physics, before it handles any
%% message: no command is ever judged against its older time.
init({restore, Id}) ->
    case swarm:register(Id, self()) of
        ok ->
            case swarm_store:snapshot(Id) of
                {ok, {sat_v1, S}} -> {ok, S#sat{deferred = [], recent = []}, {continue, catch_up}};
                none -> {stop, {no_snapshot, Id}}
            end;
        {error, already_running} -> {stop, {already_running, Id}}
    end;
init(#{id := Id} = Spec) ->
    case swarm:register(Id, self()) of
        ok ->
            {ok, S} = init_state(Id, Spec),
            ok = store(S, undefined),
            {ok, S};
        {error, already_running} -> {stop, {already_running, Id}}
    end.

init_state(Id, Spec) ->
    S = #sat{id = Id,
             shell = maps:get(shell, Spec), plane = maps:get(plane, Spec), cluster = maps:get(cluster, Spec),
             sim_ns = maps:get(sim_ns, Spec, 0),
             pos_m = maps:get(pos_m, Spec), vel_mps = maps:get(vel_mps, Spec),
             mass_kg = maps:get(mass_kg, Spec), propellant_kg = maps:get(propellant_kg, Spec),
             battery_wh = maps:get(battery_wh, Spec), temp_k = maps:get(temp_k, Spec),
             thrust_n = maps:get(thrust_n, Spec, maps:get(thrust_n, swarm_limits:get())),
             isp_s = maps:get(isp_s, Spec, maps:get(isp_s, swarm_limits:get())),
             cluster_mgr = maps:get(cluster_mgr, Spec, undefined),
             epoch = maps:get(manager_epoch, Spec, 0)},
    {ok, evaluate(S#sat{lifecycle = active})}.

handle_continue(catch_up, S) ->
    case catch swarm_clock:now() of
        #{sim_ns := T, clock_epoch := E} when T > S#sat.sim_ns ->
            {_, S1} = advance(T, E, S),
            {noreply, S1};
        _ ->
            {noreply, S}
    end.

handle_call({telemetry, Sample}, _From, S) ->
    swarm_metrics:incr(telemetry),
    case apply_telemetry(Sample, S) of
        {stale, S1} -> {reply, {ignored, stale}, S1};
        S1 -> {reply, ok, S1}
    end;
handle_call({fault, Fault}, _From, S) ->
    S1 = fault(Fault, S),
    ok = store(S1, undefined),
    {reply, ok, S1};
handle_call({command, Env}, _From, S) ->
    T0 = erlang:monotonic_time(microsecond),
    {Reply, S1} = handle_command(Env, undefined, S),
    command_done(T0),
    {reply, Reply, S1};
handle_call(status, _From, S) ->
    {reply, summary(S), S};
handle_call(hot_state, _From, S) ->
    {reply, term_to_binary(S), S};
handle_call(physics_state, _From, S) ->
    {reply, #{sim_ns => S#sat.sim_ns, state_version => S#sat.version, pos_m => S#sat.pos_m,
              vel_mps => S#sat.vel_mps, mass_kg => S#sat.mass_kg, propellant_kg => S#sat.propellant_kg,
              active_burn => S#sat.active_burn}, S};
handle_call(_Req, _From, S) ->
    {reply, {error, unknown_request}, S}.

handle_cast({telemetry, Sample}, S) ->
    swarm_metrics:incr(telemetry),
    case apply_telemetry(Sample, S) of
        {stale, S1} -> {noreply, S1};
        S1 -> {noreply, S1}
    end;
handle_cast({command, Env, ReplyTo}, S) ->
    %% a command from a manager: the outcome goes back as a message (§14.4)
    T0 = erlang:monotonic_time(microsecond),
    {{Status, _}, S1} = handle_command(Env, ReplyTo, S),
    command_done(T0),
    %% a deferred command is answered when it is finally decided
    Status =:= deferred orelse (ReplyTo ! {command_ack, maps:get(command_id, Env), Status}),
    {noreply, S1};
%% its manager started again with a newer epoch (earlier epochs refused from
%% now on), or another manager took it over (its own epoch counts from now on)
handle_cast({membership, Mgr, Epoch}, #sat{cluster_mgr = Cur, epoch = E} = S) when Mgr =/= Cur; Epoch >= E ->
    S1 = S#sat{cluster_mgr = Mgr, epoch = Epoch},
    ok = store(S1, undefined),
    {noreply, S1};
handle_cast({membership, _, _}, S) ->
    {noreply, S};
handle_cast({deferral_ended, Cmd, Why}, #sat{deferred = D} = S) ->
    case lists:keytake(Cmd, 1, D) of
        {value, {_, Env, ReplyTo}, D1} ->
            Outcome = #{command_id => Cmd, status => rejected, reason_codes => [Why],
                        observed_state_version => S#sat.version, sim_ns => S#sat.sim_ns},
            {noreply, finalize(Env, ReplyTo, rejected, Outcome, S#sat{deferred = D1})};
        false ->
            {noreply, S}
    end;
handle_cast({advance, To, Epoch, From, Ref}, S) ->
    T0 = erlang:monotonic_time(microsecond),
    {Outcome, S1} = advance(To, Epoch, S),
    swarm_metrics:incr(advance),
    swarm_metrics:observe(advance_us, erlang:monotonic_time(microsecond) - T0),
    From ! {advanced, Ref, self(), Outcome},
    report(S1),
    %% idle until the next step: hibernating compacts the heap the physics
    %% left garbage in (without it an owner grows to ~32 KB in a simulation)
    {noreply, S1, hibernate};
handle_cast(_Msg, S) ->
    {noreply, S}.

handle_info(_Info, S) ->
    {noreply, S}.

%% -- telemetry and health -------------------------------------------------------

%% A sample is stamped with its own simulation time; it never moves the owner's
%% time, which only the physics advances. One older than the last sample is stale.
apply_telemetry(#{sim_ns := T}, #sat{last_telemetry_ns = Last} = S) when T < Last ->
    {stale, S};
apply_telemetry(Sample, S) ->
    T = maps:get(sim_ns, Sample, S#sat.sim_ns),
    S1 = S#sat{last_telemetry_ns = max(S#sat.last_telemetry_ns, T),
               battery_wh = maps:get(battery_wh, Sample, S#sat.battery_wh),
               temp_k = maps:get(temp_k, Sample, S#sat.temp_k)},
    redecide(evaluate(S1#sat{version = S#sat.version + 1})).

fault(invalid_state, S) -> evaluate(S#sat{orbit_fault = true, version = S#sat.version + 1});
fault(propulsion, S) -> evaluate(S#sat{propulsion = failed, active_burn = undefined, version = S#sat.version + 1});
fault(battery, S) ->
    evaluate(S#sat{battery_fault = true, battery_wh = min(S#sat.battery_wh, ?FAILED_BATTERY_WH),
                   version = S#sat.version + 1});
fault(clear, S) ->
    evaluate(S#sat{orbit_fault = false, propulsion = ok, battery_fault = false, version = S#sat.version + 1}).

%% The limits, the alerts they raise or clear, and safe_hold on invalid state.
evaluate(#sat{sim_ns = Now} = S) ->
    L = swarm_limits:get(),
    Violated = [K || {K, true} <- [
        {battery_low, S#sat.battery_wh < maps:get(battery_min_wh, L)},
        {temp_high, S#sat.temp_k > maps:get(temp_max_k, L)},
        {temp_low, S#sat.temp_k < maps:get(temp_min_k, L)},
        {propellant_reserve, S#sat.propellant_kg < maps:get(propellant_reserve_kg, L)},
        {propulsion_fault, S#sat.propulsion =/= ok}]],
    Kept = [A || {K, _, _} = A <- S#sat.alerts, lists:member(K, Violated)],
    Seen = [{K, F, Now} || {K, F, _} <- Kept],
    New = [{K, Now, Now} || K <- Violated, not lists:keymember(K, 1, Kept)],
    Alerts = lists:sublist(Seen ++ New, maps:get(max_active_alerts, L)),
    Lifecycle = case valid_critical(S) of
        false -> safe_hold;
        true when S#sat.lifecycle =:= safe_hold -> safe_hold;     %% leaves only by a resume command
        true when Alerts =/= [] -> degraded;
        true -> active
    end,
    %% events on a change only (swarm_events)
    [swarm_events:emit(alert_raised, severity(K), [S#sat.id], #{alert => K}) || {K, _, _} <- New],
    [swarm_events:emit(alert_cleared, info, [S#sat.id], #{alert => K})
     || {K, _, _} <- S#sat.alerts, not lists:keymember(K, 1, Kept)],
    _ = Lifecycle =/= S#sat.lifecycle andalso
        swarm_events:emit(lifecycle_changed, case Lifecycle of active -> info; _ -> warning end, [S#sat.id],
                          #{from => S#sat.lifecycle, to => Lifecycle}),
    S#sat{alerts = Alerts, lifecycle = Lifecycle}.

severity(propulsion_fault) -> critical;
severity(_) -> warning.

valid_critical(#sat{orbit_fault = true}) -> false;
valid_critical(#sat{pos_m = P, vel_mps = V, propellant_kg = Prop}) ->
    finite3(P) andalso finite3(V) andalso is_float(Prop) andalso Prop >= 0.0.

finite3({X, Y, Z}) -> is_float(X) andalso is_float(Y) andalso is_float(Z);
finite3(_) -> false.

owner_readings(#sat{id = Id} = S, Alt) ->
    _ = swarm_eagent:enabled() andalso
        swarm_eagent:readings(Id, #{<<"altitude_km">> => Alt, <<"battery_wh">> => S#sat.battery_wh,
                                    <<"temp_k">> => S#sat.temp_k, <<"propellant_kg">> => S#sat.propellant_kg}),
    ok.

%% The summary its cluster manager aggregates (§14.3 TelemetrySummary).
%% With eagent owners the readings go to the satellite's eagent instance, whether or
%% not it has a cluster manager (a formation's satellites have none: without this
%% their owners had no readings at all).
report(#sat{cluster_mgr = undefined} = S) -> owner_readings(S, altitude_km(S));
report(#sat{cluster_mgr = M, id = Id, sim_ns = T} = S) ->
    Alt = altitude_km(S),
    owner_readings(S, Alt),
    L = S#sat.lifecycle,
    Agg = #{n => 1, active => one(L =:= active), degraded => one(L =:= degraded),
            safe_hold => one(L =:= safe_hold), other => one(not lists:member(L, [active, degraded, safe_hold])),
            alerts => length(S#sat.alerts), alert_kinds => maps:from_list([{K, 1} || {K, _, _} <- S#sat.alerts]),
            alt_sum_km => Alt, alt_min_km => Alt, alt_max_km => Alt,
            propellant_min_kg => S#sat.propellant_kg,
            propellant_sum_kg => S#sat.propellant_kg},
    swarm_metrics:incr(summary),
    swarm_mgr:summary(M, Id, T, Agg).

command_done(T0) ->
    swarm_metrics:incr(command),
    swarm_metrics:observe(command_us, erlang:monotonic_time(microsecond) - T0).

one(true) -> 1;
one(false) -> 0.

%% -- physics --------------------------------------------------------------------

advance(_To, Epoch, #sat{clock_epoch = Seen} = S) when Epoch < Seen ->
    {stale_clock, S};
advance(To, _Epoch, #sat{sim_ns = Now} = S) when To < Now ->
    {behind, S};
advance(To, Epoch, #sat{sim_ns = To} = S) ->
    %% already there: a repeated step changes nothing
    {ok, S#sat{clock_epoch = max(Epoch, S#sat.clock_epoch)}};
advance(To, Epoch, #sat{lifecycle = safe_hold} = S) ->
    %% held: the orbit still moves, but no burn runs
    commit(To, Epoch, S#sat{active_burn = undefined});
advance(To, Epoch, S) ->
    commit(To, Epoch, S).

commit(To, Epoch, #sat{version = V} = S) ->
    L = swarm_limits:get(),
    Req = #{sat_id => S#sat.id, state_version => V, from_ns => S#sat.sim_ns, to_ns => To,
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
                       payload_w => case S#sat.lifecycle of
                           safe_hold -> 0.0;
                           _ -> maps:get(payload_w, L)
                       end},
            thermal => #{temp_k => S#sat.temp_k, heat_capacity_j_per_k => maps:get(heat_capacity_j_per_k, L),
                         conductance_w_per_k => maps:get(conductance_w_per_k, L),
                         env_temp_k => maps:get(env_temp_k, L), absorbed_solar_w => maps:get(absorbed_solar_w, L)}},
    #{model_version := MV, frame := Frame} = swarm_physics:model(),
    Id = S#sat.id,
    case swarm_physics:advance(Req) of
        #{status := St, sat_id := Id, frame := Frame, input_state_version := V, result_epoch_ns := To, model_version := MV,
          state := #{pos_m := R, vel_mps := Vel, mass_kg := M, propellant_kg := P}, power := _} = Res when St =/= failed ->
            Burn = case S#sat.active_burn of
                #{end_ns := E} when E > To, St =:= ok -> S#sat.active_burn;
                _ -> undefined                                   %% done, or out of propellant
            end,
            #{power := #{battery_wh := Bat, temp_k := Temp}} = Res,
            S1 = evaluate(S#sat{pos_m = R, vel_mps = Vel, mass_kg = M, propellant_kg = P, sim_ns = To,
                                battery_wh = Bat, temp_k = Temp,
                                clock_epoch = Epoch, active_burn = Burn, version = V + 1}),
            {St, maybe_snapshot(station_keep(S1))};
        Other ->
            %% the result is not one this owner can commit: nothing changes but its health
            Why = maps:get(why, maps:get(diagnostics, Other, #{}), result_rejected),
            logger:warning("[sat_owner] ~s: physics result not committed: ~0p", [S#sat.id, Why]),
            {failed, S#sat{lifecycle = safe_hold, clock_epoch = Epoch}}
    end.

%% -- station-keeping: a managed procedure (§15, SAT-008) ---------------------------
%%
%% With a goal #{goal_type := station_keeping, target_alt_km, tolerance_km}, after
%% each step, if no burn is running, its thruster works and it is active, the
%% satellite runs the station-keeping version its shell is assigned
%% (swarm_procedures: the active one, or a canary): if its mean altitude
%% (semi-major axis minus the Earth's radius) is outside target ± tolerance, it
%% proposes a burn, prograde to rise or retrograde to sink, sized from the
%% change of semi-major axis it needs (Δv ≈ v·Δa / 2a), times the version's
%% gain, within its minimum and maximum burn. A version under test in simulation
%% is evaluated beside it, without executing, and the agreement counted. No
%% model is involved.
station_keep(#sat{objective = #{goal_type := station_keeping} = G, active_burn = undefined,
                  propulsion = ok, lifecycle = active} = S) ->
    Id = <<"station-keeping">>,
    case swarm_procedures:for(Id, S#sat.shell) of
        #{run := none} -> S;                                    %% no version in use
        #{run := {V, P}, shadow := Shadow} ->
            ets:update_counter(swarm_procedure_stats, {Id, V, evaluations}, 1, {{Id, V, evaluations}, 0}),
            Run = sk_decision(G, P, S),
            _ = case Shadow of
                {SV, SP} when SV =/= V ->
                    Would = sk_decision(G, SP, S),
                    swarm_procedures:shadow_report(Id, SV, agree(Run, Would), Would =/= none);
                _ -> ok
            end,
            case Run of
                none -> S;
                {Dir, Dur} -> sk_execute(Id, V, Dir, Dur, S)
            end
    end;
station_keep(S) -> S.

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

%% The burn goes through the Safety Validator like any other (SAFE-005); what
%% it led to is reported to the procedure registry (LRN, §15.4).
sk_execute(Id, V, Dir, Dur, S) ->
    Key = iolist_to_binary(["sk/v", integer_to_binary(V), "/", S#sat.id, "/", integer_to_binary(S#sat.version)]),
    Env = #{command_id => Key, idempotency_key => Key, type => burn, expected_state_version => S#sat.version,
            source_epoch => S#sat.epoch, deadline_sim_ns => S#sat.sim_ns + 60_000_000_000,
            payload => #{direction => Dir, duration_s => Dur}},
    Base = #{command_id => Key, observed_state_version => S#sat.version, sim_ns => S#sat.sim_ns},
    swarm_metrics:incr(procedure),
    Ctx = #{sat => S#sat.id, cluster => S#sat.cluster_mgr},
    case validated(Env, undefined, Base, S) of
        {accepted, Outcome, S1} ->
            ok = store(S1, {Key, Outcome, S1#sat.sim_ns + 60_000_000_000}),
            swarm_procedures:report(Id, V, accepted, Ctx),
            swarm_events:emit(procedure_burn, info, [S#sat.id],
                              #{procedure => Id, version => V, direction => Dir, duration_s => Dur}),
            S1;
        {deferred, _, S1} ->
            swarm_procedures:report(Id, V, deferred, Ctx),
            S1;
        {rejected, #{reason_codes := Rs}, S1} ->
            swarm_procedures:report(Id, V, {rejected, Rs}, Ctx),
            S1
    end.

altitude_km(#sat{pos_m = R, vel_mps = V}) ->
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    (A - swarm_orbit:earth_radius()) / 1000.0.

%% A snapshot every snapshot_interval_s of simulation time (default 300 s): a
%% restored owner replays at most that much of its orbit, deterministically.
maybe_snapshot(#sat{sim_ns = T, snapshot_ns = Last} = S) ->
    case T - Last >= application:get_env(swarm, snapshot_interval_s, 300) * 1_000_000_000 of
        true -> S1 = S#sat{snapshot_ns = T}, ok = store(S1, undefined), S1;
        false -> S
    end.

%% -- commands -------------------------------------------------------------------

%% A command's key is looked up in the recent ones, then in the store's
%% ledger, which outlives restarts and keeps every outcome until the command's
%% deadline has passed: a repeat never has a second effect (§14.5).
handle_command(#{idempotency_key := Key} = Env, ReplyTo, #sat{recent = Recent} = S) ->
    Known = case lists:keyfind(Key, 1, Recent) of
        {_, O} -> {ok, O};
        false -> swarm_store:outcome(S#sat.id, Key)
    end,
    case Known of
        {ok, Outcome} -> {{duplicate, Outcome}, S};          %% no effect repeated
        none ->
            {Status, Outcome, S1} = decide(Env, ReplyTo, S),
            %% the commands that change the satellite; goals (frequent, from managers) are not events
            Type = maps:get(type, Env, undefined),
            _ = Type =/= set_goal andalso
                swarm_events:emit(command_decided, case Status of accepted -> info; _ -> warning end, [S#sat.id],
                                  maps:merge(#{command_id => maps:get(command_id, Env, null), type => Type, status => Status,
                                               reason_codes => maps:get(reason_codes, Outcome, [])},
                                             maps:with([direction, duration_s, start_ns], maps:get(payload, Env, #{})))),
            Recent1 = lists:sublist([{Key, Outcome} | Recent], ?MAX_RECENT),
            S2 = S1#sat{recent = Recent1, last_command = {maps:get(command_id, Env), Status}},
            %% the effect and its record are stored together, before the answer
            _ = case Status of
                deferred -> ok;
                _ -> store(S2, {Key, Outcome, maps:get(deadline_sim_ns, Env, S2#sat.sim_ns)})
            end,
            {{Status, Outcome}, S2}
    end.

%% The state as committed, and a command's outcome with it (swarm_store).
store(S, Cmd) ->
    swarm_store:put(S#sat.id, {sat_v1, S#sat{deferred = [], recent = []}}, Cmd).

decide(#{type := Type, source_epoch := Epoch, deadline_sim_ns := Deadline, command_id := Cmd} = Env, ReplyTo, S) ->
    %% a goal changes no physical state and may come without a version; a burn may not
    Expected = maps:get(expected_state_version, Env, undefined),
    Reasons = [R || {R, true} <- [
        {version_required, Expected =:= undefined andalso Type =/= set_goal},
        {stale_state_version, Expected =/= undefined andalso Expected =/= S#sat.version},
        {not_my_manager, not_my_manager(Env, S)},
        {obsolete_epoch, Epoch < S#sat.epoch andalso not not_my_manager(Env, S)},
        {command_expired, Deadline < S#sat.sim_ns},
        %% the ledger keeps an outcome until its deadline: a bounded horizon keeps it bounded
        {deadline_too_far, Deadline > S#sat.sim_ns + horizon_ns()},
        {safe_hold, S#sat.lifecycle =:= safe_hold andalso not essential(Type)},
        {unknown_command, not lists:member(Type, [set_goal, burn, safe_hold, resume])}]],
    Base = #{command_id => Cmd, observed_state_version => S#sat.version, sim_ns => S#sat.sim_ns},
    case Reasons of
        [] when Type =:= burn ->
            validated(Env, ReplyTo, Base, S);
        [] ->
            S1 = effect(Type, maps:get(payload, Env, #{}), S#sat{epoch = max(Epoch, S#sat.epoch)}),
            S2 = evaluate(S1#sat{version = S#sat.version + 1}),
            {accepted, Base#{status => accepted, state_version => S2#sat.version}, S2};
        _ ->
            {rejected, Base#{status => rejected, reason_codes => Reasons}, S}
    end;
decide(#{command_id := Cmd}, _ReplyTo, S) ->
    {rejected, #{command_id => Cmd, status => rejected, reason_codes => [malformed]}, S}.

horizon_ns() -> application:get_env(swarm, command_horizon_s, 3600) * 1_000_000_000.

%% A command naming the manager that sent it must come from the satellite's own
%% manager: after a transfer, the old one's commands are refused, whatever its epoch.
not_my_manager(#{source_id := Src}, #sat{cluster_mgr = M}) when M =/= undefined -> Src =/= M;
not_my_manager(_, _) -> false.

essential(safe_hold) -> true;
essential(resume) -> true;
essential(_) -> false.

effect(safe_hold, _, S) -> S#sat{lifecycle = safe_hold, active_burn = undefined};
effect(resume, _, S) ->
    case valid_critical(S) of
        true -> S#sat{lifecycle = active};          %% evaluate/1 sets degraded if alerts remain
        false -> S
    end;
%% a goal that only asks to be acknowledged (a liveness check) leaves the objective as it is
effect(set_goal, #{goal_type := acknowledge}, S) -> S;
effect(set_goal, P, S) -> S#sat{objective = P}.

%% -- the Safety Validator ---------------------------------------------------------

validated(#{command_id := Cmd, source_epoch := Epoch} = Env, ReplyTo, Base, S) ->
    Req = #{command_id => Cmd, sat_id => S#sat.id, type => burn, payload => maps:get(payload, Env, #{}),
            expected_state_version => maps:get(expected_state_version, Env), source_epoch => Epoch,
            deadline_sim_ns => maps:get(deadline_sim_ns, Env), state => snapshot(S)},
    Key = case S#sat.cluster_mgr of undefined -> S#sat.id; M -> M end,
    Verdict = try swarm_safety_shard:validate(Key, Req)
              catch _:_ -> #{decision => rejected, reason_codes => [validator_unavailable], policy_version => null}
              end,
    Out = Base#{decision => maps:get(decision, Verdict), policy_version => maps:get(policy_version, Verdict),
                reason_codes => maps:get(reason_codes, Verdict)},
    case Verdict of
        #{decision := approved} ->
            S1 = start_burn(Verdict, maps:get(payload, Env), S#sat{epoch = max(Epoch, S#sat.epoch)}),
            S2 = evaluate(S1#sat{version = S#sat.version + 1}),
            {accepted, Out#{status => accepted, state_version => S2#sat.version}, S2};
        #{decision := deferred} ->
            D = lists:keydelete(Cmd, 1, S#sat.deferred),
            case length(D) >= ?MAX_DEFERRED of
                true -> {rejected, Out#{status => rejected, reason_codes => [too_many_deferred]}, S};
                false -> {deferred, Out#{status => deferred}, S#sat{deferred = D ++ [{Cmd, Env, ReplyTo}]}}
            end;
        _ ->
            {rejected, Out#{status => rejected}, S}
    end.

%% The one place a burn starts: only with an approved decision.
start_burn(#{decision := approved, policy_version := PV}, #{direction := Dir, duration_s := D} = P, S) ->
    Start = max(S#sat.sim_ns, maps:get(start_ns, P, S#sat.sim_ns)),
    S#sat{active_burn = #{start_ns => Start, end_ns => Start + round(D * 1.0e9), direction => Dir,
                          thrust_n => S#sat.thrust_n, isp_s => S#sat.isp_s, policy_version => PV,
                          efficiency => maps:get(thruster_efficiency, swarm_limits:get())}}.

%% What the validator decides on.
snapshot(S) ->
    #{version => S#sat.version, epoch => S#sat.epoch, lifecycle => S#sat.lifecycle, sim_ns => S#sat.sim_ns,
      mass_kg => S#sat.mass_kg, propellant_kg => S#sat.propellant_kg, battery_wh => S#sat.battery_wh,
      temp_k => S#sat.temp_k, active_burn => S#sat.active_burn, thrust_n => S#sat.thrust_n,
      isp_s => S#sat.isp_s, last_telemetry_ns => S#sat.last_telemetry_ns, propulsion => S#sat.propulsion}.

%% Fresh telemetry: deferred burns are decided again. Each was checked against
%% its version when it came; it is now decided on the fresher state.
redecide(#sat{deferred = []} = S) -> S;
redecide(#sat{deferred = D} = S) ->
    lists:foldl(fun({Cmd, Env, ReplyTo}, Acc) ->
                    Base = #{command_id => Cmd, observed_state_version => Acc#sat.version, sim_ns => Acc#sat.sim_ns},
                    Acc0 = Acc#sat{deferred = lists:keydelete(Cmd, 1, Acc#sat.deferred)},
                    case validated(Env#{expected_state_version => Acc#sat.version}, ReplyTo, Base, Acc0) of
                        {deferred, _, Acc1} -> Acc1;
                        {Status, Outcome, Acc1} -> finalize(Env, ReplyTo, Status, Outcome, Acc1)
                    end
                end, S, D).

%% A deferred command's final outcome: recorded for its idempotency key, and
%% sent to whoever is waiting for it.
finalize(#{idempotency_key := Key, command_id := Cmd} = Env, ReplyTo, Status, Outcome, S) ->
    S1 = S#sat{recent = lists:keystore(Key, 1, S#sat.recent, {Key, Outcome}), last_command = {Cmd, Status}},
    ok = store(S1, {Key, Outcome, maps:get(deadline_sim_ns, Env, S1#sat.sim_ns)}),
    is_pid(ReplyTo) andalso (ReplyTo ! {command_ack, Cmd, Status}),
    S1.

%% -- views ----------------------------------------------------------------------

summary(S) ->
    #{id => S#sat.id, shell => S#sat.shell, plane => S#sat.plane, cluster => S#sat.cluster,
      lifecycle => S#sat.lifecycle, state_version => S#sat.version, manager_epoch => S#sat.epoch,
      sim_ns => S#sat.sim_ns, propellant_kg => S#sat.propellant_kg, battery_wh => S#sat.battery_wh,
      temp_k => S#sat.temp_k, alerts => [K || {K, _, _} <- S#sat.alerts],
      burning => S#sat.active_burn =/= undefined,
      cluster_mgr => S#sat.cluster_mgr, objective => S#sat.objective,
      deferred => [C || {C, _, _} <- S#sat.deferred],
      last_command => S#sat.last_command}.
