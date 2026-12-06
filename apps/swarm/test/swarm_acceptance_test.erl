-module(swarm_acceptance_test).
-include_lib("eunit/include/eunit.hrl").

%% The Phase 0 acceptance scenario (§20.2), small: 200 satellites, 24 simulated
%% hours. bench/acceptance runs it at 1,000 and writes the report.
acceptance_test_() ->
    {timeout, 600, fun() ->
        #{passed := P, total := T, tests := Tests} = swarm_acceptance:run(#{n => 200, hours => 24}),
        Failed = maps:filter(fun(_, #{pass := Pass}) -> not Pass end, Tests),
        ?assertEqual(#{}, Failed),
        ?assertEqual(T, P)
    end}.
