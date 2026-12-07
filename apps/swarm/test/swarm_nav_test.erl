%%% swarm_nav_test.erl: measured states, absolute and relative errors
-module(swarm_nav_test).
-include_lib("eunit/include/eunit.hrl").

-define(NS, 1000000000).

exact_is_the_state_test() ->
    RV = {{7.0e6, 0.0, 0.0}, {0.0, 7500.0, 0.0}},
    ?assertEqual(RV, swarm_nav:measure(exact, <<"a">>, 0, RV)).

%% over many minutes: per axis, the absolute error has about the absolute sigma and the
%% difference between two satellites about the relative one; the same key, the same draw
errors_test() ->
    RV = {{7.0e6, 0.0, 0.0}, {0.0, 7500.0, 0.0}},
    Ms = [{swarm_nav:measure(gnss, <<"a">>, K * 60 * ?NS, RV), swarm_nav:measure(gnss, <<"b">>, K * 60 * ?NS, RV)}
          || K <- lists:seq(1, 2000)],
    X = fun({{P, _, _}, _}) -> P - 7.0e6 end,
    Abs = [X(A) || {A, _} <- Ms],
    Rel = [X(A) - X(B) || {A, B} <- Ms],
    Sd = fun(L) -> math:sqrt(lists:sum([E * E || E <- L]) / length(L)) end,
    ?assert(abs(Sd(Abs) - 5.0) < 0.5),
    ?assert(abs(Sd(Rel) - 1.0) < 0.1),
    ?assertEqual(swarm_nav:measure(gnss, <<"a">>, 60 * ?NS, RV), swarm_nav:measure(gnss, <<"a">>, 61 * ?NS, RV)).
