-module(swarm_procedures_test).
-include_lib("eunit/include/eunit.hrl").

-define(S, 1_000_000_000).
-define(SK, <<"station-keeping">>).

procedures_test_() ->
    {foreach, fun setup/0, fun cleanup/1,
     [{timeout, 120, fun lifecycle_shadow_canary_promote_rollback/0},
      {timeout, 120, fun safety_violation_disables_at_once/0}]}.

setup() ->
    application:load(swarm),
    application:set_env(swarm, responsible_owners, #{<<"S1">> => <<"ana">>, <<"S2">> => <<"ben">>,
                                                     <<"S3">> => <<"cai">>, <<"S4">> => <<"dee">>,
                                                     <<"S5">> => <<"eli">>, <<"S6">> => <<"fay">>}),
    {ok, _} = application:ensure_all_started(swarm),
    {ok, _} = swarm_provision:run(#{target => 120, planes_per_shell => 2, cluster_size => 10, alt_jitter_km => 1.5}),
    {ok, C} = swarm_clock:start_link(#{run_id => <<"proc">>, step_ns => 30 * ?S}), unlink(C),
    {ok, _} = swarm_clock:step(1),
    %% every shell keeps station at its band's middle: burns are needed everywhere
    [{ok, _} = swarm_mgr:run_goal(<<"s-", Sh/binary>>, #{goal_id => <<"sk-", Sh/binary>>, deadline_sim_ns => 3600 * ?S,
                                                         payload => #{goal_type => station_keeping, target_alt_km => Mid,
                                                                      tolerance_km => 0.2}}, 10000)
     || {Sh, Mid} <- [{<<"S1">>, 559.0}, {<<"S2">>, 575.0}, {<<"S3">>, 702.0}, {<<"S4">>, 725.0},
                      {<<"S5">>, 962.0}, {<<"S6">>, 984.0}]],
    ok.

cleanup(_) ->
    catch swarm_clock:stop(),
    application:stop(swarm),
    application:unset_env(swarm, responsible_owners).

v(N, Params) ->
    #{id => ?SK, version => N, purpose => <<"test">>, trigger => <<"goal">>, preconditions => [], allowed_actions => [],
      params => Params, evidence => #{min_shadow_decisions => 20, min_executions => 5, max_failure_rate => 0.5,
                                      max_safety_violations => 0}}.

executions(V) -> maps:get(executions, swarm_procedures:stats(?SK, V), 0).

lifecycle_shadow_canary_promote_rollback() ->
    #{run := {1, _}} = swarm_procedures:for(?SK, <<"S1">>),
    ok = swarm_procedures:propose(v(2, #{gain => 0.5, min_burn_s => 60, max_burn_s => 1500})),
    ?assertMatch({error, {not_allowed, candidate, canary}},
                 swarm_procedures:canary(?SK, 2, [<<"S1">>], #{by => <<"ana">>})),
    ok = swarm_procedures:shadow(?SK, 2),
    %% not enough shadow evidence yet
    ?assertMatch({error, {not_enough_evidence, shadow_decisions, _}},
                 swarm_procedures:canary(?SK, 2, [<<"S1">>], #{by => <<"ana">>})),
    {ok, _} = swarm_clock:step(10),
    #{shadow_decisions := SD} = swarm_procedures:stats(?SK, 2),
    ?assert(SD >= 20),
    ?assertEqual(0, executions(2)),                              %% shadowed, never executed
    %% HUM-001: S1's responsible owner, nobody else
    ?assertEqual({error, approval_required}, swarm_procedures:canary(?SK, 2, [<<"S1">>], #{})),
    ?assertEqual({error, {not_the_responsible_owner, [<<"S1">>]}},
                 swarm_procedures:canary(?SK, 2, [<<"S1">>], #{by => <<"ben">>})),
    ok = swarm_procedures:canary(?SK, 2, [<<"S1">>], #{by => <<"ana">>}),
    #{run := {2, _}} = swarm_procedures:for(?SK, <<"S1">>),
    #{run := {1, _}} = swarm_procedures:for(?SK, <<"S2">>),
    {ok, _} = swarm_clock:step(120),
    ?assert(executions(2) >= 5),
    %% promotion needs every shell's owner
    ?assertMatch({error, {not_the_responsible_owner, _}}, swarm_procedures:promote(?SK, 2, #{by => <<"ana">>})),
    ok = swarm_procedures:promote(?SK, 2, #{scripted => true}),
    #{status := active, previous := 1} = swarm_procedures:get(?SK, 2),
    #{status := superseded} = swarm_procedures:get(?SK, 1),
    #{run := {2, _}} = swarm_procedures:for(?SK, <<"S6">>),
    ok = swarm_procedures:rollback(?SK, #{scripted => true}),
    #{status := rolled_back} = swarm_procedures:get(?SK, 2),
    #{run := {1, _}} = swarm_procedures:for(?SK, <<"S6">>),
    #{decisions_without_model_share := Share} = swarm_procedures:effectiveness(),
    ?assert(Share > 0.9).

%% a version whose every burn breaks a safety rule: disabled at its first violation
safety_violation_disables_at_once() ->
    ok = swarm_procedures:propose(v(3, #{gain => 1.0, min_burn_s => 99999, max_burn_s => 99999})),
    ok = swarm_procedures:shadow(?SK, 3),
    {ok, _} = swarm_clock:step(10),
    ok = swarm_procedures:canary(?SK, 3, [<<"S2">>], #{by => <<"ben">>}),
    %% S2's satellites propose again once their running burns end
    step_until(fun() -> maps:get(status, swarm_procedures:get(?SK, 3)) =:= disabled end, 400),
    #{status := disabled, why := {safety_violation, Rs}} = swarm_procedures:get(?SK, 3),
    ?assert(lists:member(burn_too_long, Rs)),
    #{safety_violations := V} = swarm_procedures:stats(?SK, 3),
    ?assert(V >= 1),
    %% S2 is back on the active version, and its cluster managers heard of it
    #{run := {1, _}} = swarm_procedures:for(?SK, <<"S2">>),
    Esc = lists:sum([maps:get(escalations, swarm_mgr:info(Id)) || {Id, _} <- ets:tab2list(swarm_managers),
                                                                 binary:match(Id, <<"c-S2-">>) =/= nomatch]),
    ?assert(Esc >= 1).

step_until(_, 0) -> error(not_reached);
step_until(F, N) -> case F() of true -> ok; false -> {ok, _} = swarm_clock:step(1), step_until(F, N - 1) end.
