-module(swarm_safety_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).
-define(G0, 9.80665).

%% -- the decision, pure -----------------------------------------------------------

state() ->
    #{version => 5, epoch => 1, lifecycle => active, sim_ns => 100 * ?S, mass_kg => 800.0, propellant_kg => 40.0,
      battery_wh => 3000.0, temp_k => 290.0, active_burn => undefined, thrust_n => 0.05, isp_s => 1500.0,
      last_telemetry_ns => 90 * ?S}.

req(Payload, St) ->
    #{command_id => <<"c">>, sat_id => <<"s">>, type => burn, payload => Payload, expected_state_version => 5,
      source_epoch => 1, deadline_sim_ns => 200 * ?S, state => St}.

decide(Payload) -> decide(Payload, #{}, #{}).
decide(Payload, StOver, PolOver) ->
    swarm_safety:validate(req(Payload, maps:merge(state(), StOver)), maps:merge(swarm_safety:default_policy(), PolOver)).

approved_with_figures_test() ->
    #{decision := approved, reason_codes := [], policy_version := <<"safety-policy-1">>,
      figures := #{delta_v_mps := Dv, propellant_kg := Used, electrical_power_w := P, energy_wh := E}} =
        decide(#{direction => prograde, duration_s => 600}),
    Mdot = 0.05 / (1500 * ?G0),
    ?assert(abs(Used - Mdot * 600) < 1.0e-12),
    ?assert(abs(Dv - 1500 * ?G0 * math:log(800 / (800 - Mdot * 600))) < 1.0e-9),
    ?assert(abs(P - 0.05 * 1500 * ?G0 / (2 * 0.5)) < 1.0e-9),
    ?assert(abs(E - P * 600 / 3600) < 1.0e-9).

each_check_test() ->
    Burn = #{direction => prograde, duration_s => 600},
    R = fun(St, Pol) -> maps:get(reason_codes, decide(Burn, St, Pol)) end,
    ?assertEqual([delta_v_exceeds_limit], R(#{}, #{max_delta_v_mps => 0.01})),
    ?assertEqual([burn_too_long], R(#{}, #{max_burn_s => 60})),
    ?assertEqual([propellant_reserve], R(#{propellant_kg => 2.001}, #{})),
    ?assertEqual([insufficient_power], R(#{battery_wh => 450.0}, #{})),
    ?assertEqual([thermal_envelope], R(#{temp_k => 350.0}, #{})),
    ?assertEqual([conflicting_burn], R(#{active_burn => #{end_ns => 150 * ?S}}, #{})),
    ?assertEqual([], R(#{active_burn => #{end_ns => 50 * ?S}}, #{})),     %% an earlier burn that ended
    ?assertEqual([stale_state_version], R(#{version => 6}, #{})),
    ?assertEqual([obsolete_epoch], R(#{epoch => 2}, #{})),
    %% several at once are all named
    ?assertEqual([propellant_reserve, thermal_envelope], R(#{propellant_kg => 2.0, temp_k => 100.0}, #{})).

outcomes_test() ->
    Burn = #{direction => prograde, duration_s => 600},
    ?assertMatch(#{decision := cancelled, reason_codes := [command_expired]}, decide(Burn, #{sim_ns => 300 * ?S}, #{})),
    ?assertMatch(#{decision := safe_hold}, decide(Burn, #{lifecycle => safe_hold}, #{})),
    ?assertMatch(#{decision := deferred, reason_codes := [stale_telemetry]},
                 decide(Burn, #{last_telemetry_ns => 0}, #{telemetry_max_age_s => 60})),
    ?assertMatch(#{decision := approved}, decide(Burn, #{last_telemetry_ns => 90 * ?S}, #{telemetry_max_age_s => 60})),
    %% a deterministic check that fails wins over stale data: no point waiting
    ?assertMatch(#{decision := rejected}, decide(Burn, #{last_telemetry_ns => 0, temp_k => 400.0}, #{telemetry_max_age_s => 60})).

malformed_test() ->
    ?assertMatch(#{decision := rejected, reason_codes := [unknown_direction]}, decide(#{direction => sideways, duration_s => 10})),
    ?assertMatch(#{decision := rejected, reason_codes := [malformed]}, decide(#{direction => prograde, duration_s => -1})),
    ?assertMatch(#{decision := rejected, reason_codes := [malformed]}, decide(#{duration_s => 10})),
    ?assertMatch(#{decision := rejected}, swarm_safety:validate(#{}, swarm_safety:default_policy())).

deterministic_test() ->
    B = #{direction => normal, duration_s => 321},
    ?assertEqual(decide(B), decide(B)).

%% -- through the owners and the shards --------------------------------------------------

-define(SPEC(Id), #{id => Id, shell => <<"S1">>, plane => 0, cluster => 0, sim_ns => 0,
                    pos_m => {6928000.0, 0.0, 0.0}, vel_mps => {0.0, 7585.0, 0.0},
                    mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}).

system_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [fun rejected_burn_leaves_no_burn/0,
      fun deferred_until_fresh_telemetry/0,
      fun deferral_expires_and_escalates/0,
      fun deferral_overflow_is_rejected/0,
      fun validator_down_rejects/0,
      fun every_decision_audited/0]}.

setup() ->
    Dir = filename:join(element(2, file:get_cwd()), "_build/test/audit_" ++ integer_to_list(erlang:unique_integer([positive]))),
    application:load(swarm),
    application:set_env(swarm, audit_dir, Dir),
    {ok, _} = application:ensure_all_started(swarm),
    Dir.

cleanup(Dir) ->
    catch swarm_clock:stop(),
    application:stop(swarm),
    application:unset_env(swarm, audit_dir),
    application:unset_env(swarm, safety_policy),
    file:del_dir_r(Dir).

policy(Over) ->
    application:set_env(swarm, safety_policy, Over),
    swarm_safety:load_policy().

burn(Pid, Key, Dur) ->
    #{state_version := V, sim_ns := Now, manager_epoch := E} = sat_owner:status(Pid),
    sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => burn, expected_state_version => V,
                             source_epoch => E, deadline_sim_ns => Now + 3600 * ?S,
                             payload => #{direction => prograde, duration_s => Dur}}).

rejected_burn_leaves_no_burn() ->
    {ok, Pid} = swarm:start_sat(?SPEC(<<"v1">>)),
    %% 99,999 s at 0.05 N: too long, too much delta-v and more energy than the battery has
    {rejected, #{decision := rejected, reason_codes := [delta_v_exceeds_limit, burn_too_long, insufficient_power],
                 policy_version := <<"safety-policy-1">>}} = burn(Pid, <<"too-long">>, 99999),
    #{active_burn := undefined} = sat_owner:physics_state(Pid),
    {accepted, #{decision := approved}} = burn(Pid, <<"ok">>, 60),
    #{active_burn := #{policy_version := <<"safety-policy-1">>}} = sat_owner:physics_state(Pid).

deferred_until_fresh_telemetry() ->
    policy(#{telemetry_max_age_s => 60}),
    {ok, Pid} = swarm:start_sat(maps:merge(?SPEC(<<"v2">>), #{sim_ns => 1000 * ?S})),
    {deferred, #{reason_codes := [stale_telemetry]}} = burn(Pid, <<"d1">>, 60),
    #{deferred := [<<"d1">>]} = sat_owner:status(Pid),
    #{active_burn := undefined} = sat_owner:physics_state(Pid),
    %% fresh telemetry: decided again, approved, and recorded for its key
    ok = sat_owner:telemetry_sync(Pid, #{sim_ns => 1000 * ?S}),
    #{deferred := [], last_command := {<<"d1">>, accepted}} = sat_owner:status(Pid),
    #{active_burn := #{}} = sat_owner:physics_state(Pid),
    {duplicate, #{status := accepted}} = burn(Pid, <<"d1">>, 60).

deferral_expires_and_escalates() ->
    policy(#{telemetry_max_age_s => 60, deferred_max_age_s => 90}),
    {ok, _} = swarm_provision:run(#{target => 60, planes_per_shell => 1, cluster_size => 10}),
    Id = <<"sat-S1-00-00003">>,
    Pid = swarm:whereis(Id),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"sv">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(3),                         %% 90 s: telemetry from 0 s is now stale
    {deferred, _} = burn(Pid, <<"late">>, 60),
    {ok, _} = swarm_clock:step(4),                         %% 120 s later: past 90 s
    wait(fun() -> maps:get(deferred, sat_owner:status(Pid)) =:= [] end, 100),
    #{last_command := {<<"late">>, rejected}} = sat_owner:status(Pid),
    {duplicate, #{reason_codes := [deferral_expired]}} = burn(Pid, <<"late">>, 60),
    #{escalations := 1, last_escalations := [#{sat_id := Id, reason := deferral_expired}]} =
        swarm_mgr:info(<<"c-S1-00-0000">>).

deferral_overflow_is_rejected() ->
    policy(#{telemetry_max_age_s => 60, deferred_max_pending => 2}),
    %% four satellites with the same routing key: one shard
    Pids = [begin {ok, P} = swarm:start_sat(maps:merge(?SPEC(<<"o", (integer_to_binary(I))/binary>>),
                               #{sim_ns => 1000 * ?S, cluster_mgr => <<"same-cluster">>})), P end || I <- lists:seq(1, 4)],
    Res = [element(1, burn(P, <<"x", (integer_to_binary(I))/binary>>, 60)) || {I, P} <- lists:enumerate(Pids)],
    ?assertEqual([deferred, deferred, rejected, rejected], Res),
    {rejected, #{reason_codes := [deferral_overflow]}} = burn(lists:last(Pids), <<"y">>, 60).

validator_down_rejects() ->
    {ok, Pid} = swarm:start_sat(?SPEC(<<"v5">>)),
    Sup = swarm_sup,
    Shard = swarm_safety_shard:shard(<<"v5">>),
    ok = supervisor:terminate_child(Sup, {safety, Shard}),
    {rejected, #{reason_codes := [validator_unavailable]}} = burn(Pid, <<"no-validator">>, 60),
    #{active_burn := undefined} = sat_owner:physics_state(Pid),
    {ok, _} = supervisor:restart_child(Sup, {safety, Shard}).

every_decision_audited() ->
    {ok, Pid} = swarm:start_sat(?SPEC(<<"v6">>)),
    {accepted, _} = burn(Pid, <<"a1">>, 60),
    {rejected, _} = burn(Pid, <<"a2">>, 99999),
    Shard = swarm_safety_shard:shard(<<"v6">>),
    #{requests := 2, decisions := #{approved := 1, rejected := 1}} = swarm_safety_shard:stats(Shard),
    Log = {swarm_safety_shard, Shard},
    ok = disk_log:sync(Log),
    {_, Records} = disk_log:chunk(Log, start),
    ?assertMatch([#{command_id := <<"a1">>, decision := approved}, #{command_id := <<"a2">>, decision := rejected}],
                 [maps:with([command_id, decision], R) || R <- Records]).

wait(_, 0) -> ok;
wait(F, N) -> case F() of true -> ok; false -> receive after 20 -> wait(F, N - 1) end end.
