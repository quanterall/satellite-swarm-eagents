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

%% least squares by QR on a badly scaled problem (a cubic in t over two orbits: columns
%% from 1 to ~1e12): the exact solution recovered to 1e-12 (measured 1e-14); the normal
%% equations square the condition number
lsq_badly_scaled_test() ->
    Ts = [K * 300.0 || K <- lists:seq(0, 40)],
    X = [3.0, -2.0e-3, 5.0e-7, -1.0e-10],
    Rows = [{Row, lists:sum([A * B || {A, B} <- lists:zip(Row, X)])} || T <- Ts, Row <- [[math:pow(T, K) || K <- lists:seq(0, 3)]]],
    {ok, Xs, _} = swarm_navfilter:lsq(Rows),
    [?assert(abs(A - B) =< 1.0e-12 * abs(B)) || {A, B} <- lists:zip(Xs, X)].

%% the covariance is honest: over 30 fits with independent white noise (1 m a axis),
%% the position errors now agree with the reported covariance (normalised errors
%% squared averaging 3, the dimension) and the reported 1-sigma with the errors' spread
covariance_honest_test_() ->
    {timeout, 300, fun() ->
        Ch0 = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
        N = math:sqrt(swarm_orbit:mu() / math:pow(swarm_orbit:earth_radius() + 600000.0, 3)),
        Rel0 = {{100.0, -800.0, 50.0}, {0.02, -0.2, 0.05}},
        Dep0 = swarm_relative:from_curv(Ch0, element(1, Rel0), element(2, Rel0)),
        Per = 2 * math:pi() / N,
        Times = [K * 300.0 || K <- lists:seq(0, round(2 * Per / 300))],
        Now = lists:last(Times),
        At = fun({R, V}, T) -> {ok, R1, V1, _} = swarm_orbit:propagate(R, V, T), {R1, V1} end,
        Truth = [{T, At(Ch0, T), swarm_relative:curv_position(At(Ch0, T), At(Dep0, T))} || T <- Times],
        {TrueNow, _} = swarm_relative:to_curv(At(Ch0, Now), At(Dep0, Now)),
        Trials = lists:map(fun(K) ->
            S0 = rand:seed_s(exsss, {K, 7, 11}),
            {Obs, _} = lists:foldl(fun({T, Ch, {X, Y, Z}}, {Acc, S}) ->
                                       {A, S1} = rand:normal_s(S), {B, S2} = rand:normal_s(S1), {C, S3} = rand:normal_s(S2),
                                       {[{T, {X + A, Y + B, Z + C}, Ch} | Acc], S3}
                                   end, {[], S0}, Truth),
            {ok, {P, _}, _, Cov} = swarm_navfilter:fit_physics_cov(none, N, lists:reverse(Obs), [], Now),
            E = swarm_orbit:sub(P, TrueNow),
            {E, [lists:sublist(Row, 3) || Row <- lists:sublist(Cov, 3)]}
        end, lists:seq(1, 30)),
        Nees = [nees(E, C) || {E, C} <- Trials],
        Mean = lists:sum(Nees) / length(Nees),
        ?assert(Mean > 1.5 andalso Mean < 4.5),
        %% along the track: the reported sigma against the errors' own spread
        Ey = [element(2, E) || {E, _} <- Trials],
        Spread = math:sqrt(lists:sum([Y * Y || Y <- Ey]) / length(Ey)),
        Sig = math:sqrt(lists:sum([lists:nth(2, lists:nth(2, C)) || {_, C} <- Trials]) / length(Trials)),
        ?assert(Spread / Sig > 0.6 andalso Spread / Sig < 1.6)
    end}.

%% e' C^-1 e for a 3-vector and a 3x3 covariance
nees({A, B, C}, Cov) ->
    {ok, X, _} = swarm_navfilter:lsq([{Row, V} || {Row, V} <- lists:zip(Cov, [A, B, C])]),
    A * lists:nth(1, X) + B * lists:nth(2, X) + C * lists:nth(3, X).
