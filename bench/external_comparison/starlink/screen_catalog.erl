%% screen_catalog.erl: comparison B's screening (bench/external_comparison/starlink/catalog.sh). Each window's states
%% (catalog_states.py, by SGP4) screened with eSE's grid screening, Starlink against every other object, with eSE's
%% J2-J4 physics (zonal) over the window; for each conjunction under the threshold, the collision probability with an
%% assumed covariance for both bodies (the public GP data has none), for several assumptions; how many conjunctions
%% would be maneuvered for at SpaceX's threshold (3e-7). Writes Dir/conjunctions.json.
-module(screen_catalog).
-export([main/1]).

-define(THRESHOLD_M, 5000.0).
-define(DT, 10.0).
%% hard-body radius, combined (assumed: a Starlink satellite's span and a small object)
-define(HBR, 10.0).
%% 1-sigma radial, along-track, cross-track per body, metres (assumed: GP data is about a kilometre accurate)
-define(SIGMAS, [{low, {50.0, 200.0, 100.0}}, {mid, {100.0, 1000.0, 300.0}}, {high, {300.0, 3000.0, 1000.0}}]).
-define(SPACEX_PC, 3.0e-7).

main([Dir, Windows, Hours]) ->
    W = list_to_integer(Windows), H = list_to_float(Hours) * 3600,
    application:set_env(swarm, perturbations, zonal),
    %% the states are in SGP4's TEME frame, whose Z axis is the pole of date: the zonal terms about the frame's Z
    %% (a first run tilted the pole again by the precession since J2000)
    swarm_perturb:set_epoch(0.0),
    Admit = fun(starlink, other) -> true; (_, _) -> false end,
    Results = [window(Dir, K, H, Admit) || K <- lists:seq(0, W - 1)],
    Conj = lists:append([C || {_, C} <- Results]),
    Starlink = hd([N || {#{starlink := N}, _} <- Results]),
    Days = W * H / 86400,
    Per = fun(N) -> N / Starlink / Days * 365 end,
    Summary = #{windows => [M || {M, _} <- Results], days => Days, starlink => Starlink,
                conjunctions_under_5km => length(Conj),
                conjunctions_under_1km => length([x || #{miss_m := M} <- Conj, M < 1000]),
                per_starlink_per_year_under_5km => Per(length(Conj)),
                per_starlink_per_year_under_1km => Per(length([x || #{miss_m := M} <- Conj, M < 1000])),
                maneuvers_at_3e7 => maps:from_list([{Name, #{count => N, per_starlink_per_year => Per(N)}}
                                                    || {Name, _} <- ?SIGMAS,
                                                       N <- [length([x || #{pc := P} <- Conj, maps:get(Name, P) > ?SPACEX_PC])]])},
    ok = file:write_file(filename:join(Dir, "conjunctions.json"),
                         json:encode(#{summary => Summary, conjunctions => Conj})),
    io:format("~s~n", [json:encode(Summary)]).

window(Dir, K, H, Admit) ->
    {ok, Bin} = file:read_file(filename:join(Dir, "window-" ++ integer_to_list(K) ++ ".txt")),
    Bodies = [{binary_to_integer(Id), binary_to_atom(Tag), {{f(X), f(Y), f(Z)}, {f(U), f(V), f(Wv)}}}
              || L <- binary:split(Bin, <<"\n">>, [global, trim_all]),
                 [Id, Tag, X, Y, Z, U, V, Wv] <- [binary:split(L, <<" ">>, [global, trim_all])]],
    Ix = maps:from_list([{Id, S} || {Id, _, S} <- Bodies]),
    #{conjunctions := C, candidates := Nc, ms := Ms} = swarm_screen:screen(Bodies, Admit, H, ?THRESHOLD_M, ?DT),
    Out = [begin
               Sa = swarm_conjunction:advance(maps:get(A, Ix), T), Sb = swarm_conjunction:advance(maps:get(B, Ix), T),
               {Sl, Ot} = case {tag(A, Bodies), tag(B, Bodies)} of {starlink, _} -> {A, B}; _ -> {B, A} end,
               #{window => K, starlink => Sl, other => Ot, tca_s => T, miss_m => M, rel_speed_mps => Rv,
                 pc => maps:from_list([{Name, swarm_pc:pc(Sa, Sb, swarm_pc:add(swarm_pc:cov_rtn(Sa, Sg), swarm_pc:cov_rtn(Sb, Sg)), ?HBR, x)}
                                       || {Name, Sg} <- ?SIGMAS])}
           end || #{a := A, b := B, tca_s := T, miss_m := M, rel_speed_mps := Rv} <- C],
    Meta = #{window => K, bodies => length(Bodies), starlink => length([x || {_, starlink, _} <- Bodies]),
             conjunctions => length(Out), candidates => Nc, screen_ms => Ms},
    io:format("window ~p: ~p bodies, ~p conjunctions under 5 km, ~p s~n", [K, length(Bodies), length(Out), Ms div 1000]),
    {Meta, Out}.

tag(Id, Bodies) -> hd([T || {I, T, _} <- Bodies, I =:= Id]).

f(B) -> binary_to_float(B).
