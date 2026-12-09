%% supgp_compare.erl: comparison C. Each sampled Starlink satellite's state (supgp_states.py) propagated by eSE in the
%% modes none, j2_drag and zonal_drag to 1, 3, 6 and 12 hours. The states are in SGP4's TEME frame, whose Z axis is the
%% Earth's pole of date already: the zonal terms are taken about it (the frame's Z), not tilted again by the precession
%% since J2000 (a first run did that, and zonal_drag came out worse than j2_drag); written as
%% Dir/ese.txt (id mode hours x y z) for the comparison with the SupGP reference.
-module(supgp_compare).
-export([main/1]).

main([Dir]) ->
    {ok, B} = file:read_file(filename:join(Dir, "supgp_start.txt")),
    Rows = [{Id, {{f(X), f(Y), f(Z)}, {f(U), f(V), f(W)}}, Ep}
            || L <- binary:split(B, <<"\n">>, [global, trim_all]),
               [Id, X, Y, Z, U, V, W, Ep] <- [binary:split(L, <<" ">>, [global, trim_all])]],
    Out = [[line(Id, Mode, H, S1) || {H, S1} <- propagate(Mode, S, Ep)] || {Id, S, Ep} <- Rows, Mode <- [none, j2_drag, zonal_drag]],
    ok = file:write_file(filename:join(Dir, "ese.txt"), Out),
    io:format("~p satellites propagated~n", [length(Rows)]).

%% 30 s steps, as the satellites take them
propagate(Mode, S0, Ep) ->
    application:set_env(swarm, perturbations, Mode),
    _ = epoch(Ep),
    swarm_perturb:set_epoch(0.0),                         %% the pole along the frame's Z (TEME)
    {_, Acc} = lists:foldl(fun(K, {S, A}) ->
                               {ok, R1, V1, _} = swarm_orbit:propagate(element(1, S), element(2, S), 30.0),
                               S1 = swarm_perturb:perturb(Mode, null, S, {R1, V1}, 30.0),
                               case lists:member(K * 30, [3600, 10800, 21600, 43200]) of
                                   true -> {S1, [{K * 30 div 3600, S1} | A]};
                                   false -> {S1, A}
                               end
                           end, {S0, []}, lists:seq(1, 43200 div 30)),
    lists:reverse(Acc).

epoch(<<Y:4/binary, "-", Mo:2/binary, "-", D:2/binary, "T", H:2/binary, ":", Mi:2/binary, ":", Se:2/binary, _/binary>>) ->
    I = fun binary_to_integer/1, {{I(Y), I(Mo), I(D)}, {I(H), I(Mi), I(Se)}}.

line(Id, Mode, H, {{X, Y, Z}, _}) -> io_lib:format("~s ~s ~p ~.3f ~.3f ~.3f~n", [Id, Mode, H, X, Y, Z]).

f(B) -> binary_to_float(B).
