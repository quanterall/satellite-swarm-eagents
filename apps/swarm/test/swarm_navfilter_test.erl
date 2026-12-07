%%% swarm_navfilter_test.erl: the relative orbit from noisy positions
-module(swarm_navfilter_test).
-include_lib("eunit/include/eunit.hrl").

%% a member on a CW relative orbit, one known burn halfway; positions every 5 minutes for
%% two orbits with 1 m of noise per axis: the velocity now within 0.5 mm/s (a single
%% reading's own would have none), the position within 1 m
fit_test() ->
    N = 0.00108, Per = 2 * math:pi() / N,
    X0 = {{100.0, -800.0, 50.0}, {0.02, -0.2, 0.05}},
    Imp = [{Per, {0.0, 0.003, 0.0}}],
    Truth = fun(T) ->
                {P, V} = swarm_relative:hcw(N, X0, T),
                case T > Per of
                    true -> {Pi, Vi} = swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, {0.0, 0.003, 0.0}}, T - Per),
                            {swarm_orbit:add(P, Pi), swarm_orbit:add(V, Vi)};
                    false -> {P, V}
                end
            end,
    S0 = rand:seed_s(exsss, {1, 2, 3}),
    {Obs, _} = lists:foldl(fun(K, {Acc, S}) ->
                               T = K * 300.0,
                               {{X, Y, Z}, _} = Truth(T),
                               {A, S1} = rand:normal_s(S), {B, S2} = rand:normal_s(S1), {C, S3} = rand:normal_s(S2),
                               {[{T, {X + A, Y + B, Z + C}} | Acc], S3}
                           end, {[], S0}, lists:seq(0, round(2 * Per / 300))),
    Now = 2 * Per,
    {ok, {P, V}, Res} = swarm_navfilter:fit(N, Obs, Imp, Now),
    {Pt, Vt} = Truth(Now),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(P, Pt)) < 1.0),
    ?assert(swarm_orbit:norm(swarm_orbit:sub(V, Vt)) < 0.0005),
    ?assert(Res < 1.5).

too_few_test() ->
    ?assertEqual(insufficient, swarm_navfilter:fit(0.001, [{0.0, {0.0, 0.0, 0.0}}], [], 10.0)).
