%%% swarm_screen_test.erl: the grid screening finds what pair-by-pair screening finds
-module(swarm_screen_test).
-include_lib("eunit/include/eunit.hrl").

same_as_pair_by_pair_test_() ->
    {timeout, 300, fun() ->
        rand:seed(exsss, {7, 8, 9}),
        Orbit = fun() -> {R, V} = swarm_orbit:circular(400000.0 + 200000.0 * rand:uniform(), 0.5 + 1.2 * rand:uniform(),
                                                       6.28 * rand:uniform(), 6.28 * rand:uniform()),
                         {R, swarm_orbit:scale(1.0 + 0.003 * (rand:uniform() - 0.5), V)} end,
        Sats = [{I, sat, Orbit()} || I <- lists:seq(1, 600)],
        Objs = [{100000 + I, obj, Orbit()} || I <- lists:seq(1, 300)],
        H = 3 * 3600.0, Thr = 10000.0,
        #{conjunctions := G} = swarm_screen:screen(Sats ++ Objs, fun(sat, obj) -> true; (_, _) -> false end, H, Thr, 10.0),
        Gp = lists:foldl(fun(#{a := A, b := B, miss_m := M}, Acc) -> maps:update_with({A, B}, fun(X) -> min(X, M) end, M, Acc) end,
                         #{}, G),
        Res = swarm_conjunction:screen_many([{I, R, V} || {I, _, {R, V}} <- Sats], [S || {_, _, S} <- Objs], H, Thr, 60.0),
        Sp = maps:from_list([{{I, Oid}, M} || {{Hits, _}, {Oid, _, _}} <- lists:zip(Res, Objs), #{sat := I, miss_m := M} <- Hits]),
        ?assert(maps:size(Sp) > 5),
        ?assertEqual(lists:sort(maps:keys(Sp)), lists:sort(maps:keys(Gp))),
        [?assert(abs(maps:get(K, Gp) - maps:get(K, Sp)) < 1.0) || K <- maps:keys(Sp)],
        %% pairs the rule does not admit (satellite against satellite) are not reported
        ?assertEqual([], [x || #{a := A, b := B} <- G, A < 100000, B < 100000])
    end}.
