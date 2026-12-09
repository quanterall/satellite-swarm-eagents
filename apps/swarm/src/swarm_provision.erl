%% swarm_provision.erl
%% Builds a constellation from a scenario (specification Appendix C, §23.1):
%% satellites over the shells, each shell's satellites over its planes, each
%% plane's satellites into clusters; then a manager for every cluster, plane
%% and shell, and the constellation orchestrator. The same scenario gives the
%% same constellation, ids and orbits, on every run (SYS-006).
%%
%% A shell is {Name, {LoKm, HiKm}, InclinationDeg}, the satellites shared evenly among the
%% shells, or {Name, {LoKm, HiKm}, InclinationDeg, Count} with a count of its own (a layout
%% with shells of different sizes: layout/2). A named layout: layout(Name, Target).
%%
%% Orbits are circular: a shell's altitude band is spread over its planes,
%% its planes' ascending nodes evenly over 360 degrees, and a plane's
%% satellites evenly along it.
%%
%% Ids: sat-<shell>-<plane>-<slot>, c-<shell>-<plane>-<cluster>,
%% p-<shell>-<plane>, s-<shell>, constellation.
-module(swarm_provision).

-export([run/1, plan/1, layout/2, defaults/0, root/0]).

root() -> <<"constellation">>.

defaults() ->
    #{target => 1000, cluster_size => 10, planes_per_shell => 72, epoch => 1, fanout_limit => 1000,
      shells => [{<<"S1">>, {550, 568}, 29.0}, {<<"S2">>, {565, 585}, 97.7}, {<<"S3">>, {686, 718}, 30.0},
                 {<<"S4">>, {707, 744}, 97.2}, {<<"S5">>, {946, 978}, 30.0}, {<<"S6">>, {967, 1002}, 99.4}],
      sat => #{mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}}.

%% Named layouts. starlink-2026-12-08: the Starlink constellation's groups as the public
%% catalogue showed them on 8 December 2026 (CelesTrak GP data, 11,169 objects; the 10,495
%% in groups of at least 50 by inclination and mean altitude:
%% docs/results/starlink-baseline.md), scaled to Target. The 53-degree satellites at
%% 350-430 km, most likely raising or lowering, are one band.
layout(<<"starlink-2026-12-08">>, Target) ->
    Groups = [{<<"L43A">>, {480, 480}, 43.0, 3147}, {<<"L43B">>, {350, 350}, 43.0, 328},
              {<<"L53A">>, {460, 460}, 53.0, 3472}, {<<"L53B">>, {470, 470}, 53.0, 288},
              {<<"L53R">>, {350, 430}, 53.0, 989},
              {<<"L70A">>, {470, 470}, 70.0, 655}, {<<"L70B">>, {480, 480}, 70.0, 129}, {<<"L70C">>, {360, 360}, 70.0, 54},
              {<<"L97">>, {470, 470}, 97.5, 1433}],
    Total = lists:sum([C || {_, _, _, C} <- Groups]),
    Scaled = [{Sh, Alt, Inc, C * Target div Total} || {Sh, Alt, Inc, C} <- Groups],
    %% the satellites lost to rounding down, to the largest groups first
    Left = Target - lists:sum([C || {_, _, _, C} <- Scaled]),
    ByCount = lists:reverse(lists:keysort(4, Scaled)),
    Extra = maps:from_list([{Sh, 1} || {Sh, _, _, _} <- lists:sublist(ByCount, Left)]),
    [{Sh, Alt, Inc, C + maps:get(Sh, Extra, 0)} || {Sh, Alt, Inc, C} <- Scaled].

%% each shell's count: its own, or an even share of N among the shells without one
counts(N, Shells) ->
    Own = lists:sum([C || {_, _, _, C} <- Shells]),
    Even = [S || {_, _, _} = S <- Shells],
    NE = length(Even),
    {Out, _} = lists:mapfoldl(fun({Sh, Alt, Inc, C}, K) -> {{Sh, Alt, Inc, C}, K};
                                 ({Sh, Alt, Inc}, K) -> {{Sh, Alt, Inc, share(max(0, N - Own), NE, K)}, K + 1}
                              end, 0, Shells),
    Out.

%% {ok, #{satellites, clusters, planes, shells, ms}}.
run(Cfg0) ->
    Cfg = maps:merge(defaults(), Cfg0),
    #{target := N, shells := Shells, planes_per_shell := P, cluster_size := C, epoch := E, fanout_limit := F} = Cfg,
    T0 = erlang:monotonic_time(millisecond),
    Plan = counts(N, Shells),
    Tree = [shell(Sh, Alt, Inc, Count, P, C, Cfg) || {Sh, Alt, Inc, Count} <- Plan, Count > 0],
    SatIds = [maps:get(id, Sp) || {_, Planes} <- Tree, {_, Clusters} <- Planes, {_, Specs} <- Clusters, Sp <- Specs],
    Running = [Id || Id <- SatIds, swarm:whereis(Id) =/= undefined],
    case {length(lists:usort(SatIds)) =:= length(SatIds), Running} of
        {false, _} -> {error, duplicate_ids_in_scenario};
        {true, [_ | _]} -> {error, {already_running, length(Running), hd(Running)}};
        {true, []} ->
            %% if anything fails part-way, what was started is stopped again (no half constellation)
            %% keyed per process: a bag with every satellite under one key would make each insert O(N)
            Started = ets:new(started, [set]),
            try build(Tree, E, F, Started) of
                Counts -> ets:delete(Started), {ok, Counts#{ms => erlang:monotonic_time(millisecond) - T0}}
            catch
                C1:Why ->
                    rollback(Started),
                    ets:delete(Started),
                    {error, {provisioning_failed, C1, Why}}
            end
    end.

%% Satellites first, then managers bottom-up: each manager starts with its children existing.
build(Tree, E, F, Started) ->
    %% with eagent owners: each cluster's and each satellite's eagent instance first
    _ = case swarm_eagent:enabled() of
        true ->
            [swarm_eagent:attach_cluster(CId, PId) || {_, Planes} <- Tree, {PId, Clusters} <- Planes, {CId, _} <- Clusters],
            [swarm_eagent:attach(Spec) || {_, Planes} <- Tree, {_, Clusters} <- Planes, {_, Specs} <- Clusters, Spec <- Specs];
        false -> ok
    end,
    Sats = [begin {ok, P} = swarm:start_sat(Spec), ets:insert(Started, {{sat, maps:get(id, Spec)}, P}), P end
            || {_, Planes} <- Tree, {_, Clusters} <- Planes, {_, Specs} <- Clusters, Spec <- Specs],
    Mgr = fun(Id, Level, Parent, Kids, Kind) ->
              {ok, P} = swarm_mgr_sup:start_mgr(#{id => Id, level => Level, parent => Parent, children => Kids,
                                                  child_kind => Kind, epoch => E, fanout_limit => F}),
              ets:insert(Started, {{mgr, Id}, P}),
              P
          end,
    Cl = [Mgr(CId, cluster, PId, [maps:get(id, S) || S <- Specs], sat)
          || {_, Planes} <- Tree, {PId, Clusters} <- Planes, {CId, Specs} <- Clusters],
    Pl = [Mgr(PId, plane, ShId, [CId || {CId, _} <- Clusters], mgr) || {ShId, Planes} <- Tree, {PId, Clusters} <- Planes],
    ShM = [Mgr(ShId, shell, root(), [PId || {PId, _} <- Planes], mgr) || {ShId, Planes} <- Tree],
    Mgr(root(), constellation, undefined, [ShId || {ShId, _} <- Tree], mgr),
    #{satellites => length(Sats), clusters => length(Cl), planes => length(Pl), shells => length(ShM)}.

rollback(Started) ->
    [supervisor:terminate_child(swarm_mgr_sup:name(swarm:partition(Id)), P) || {{mgr, Id}, P} <- ets:tab2list(Started)],
    [begin supervisor:terminate_child(swarm_part_sup:name(swarm:partition(Id)), P), swarm:forget(Id) end
     || {{sat, Id}, P} <- ets:tab2list(Started)],
    ok.

%% What a scenario would build, without starting anything (§23.1, the sizing
%% table): satellites, managers per level, and the minimum process count
%% before auxiliary services (N + managers).
plan(Cfg0) ->
    Cfg = maps:merge(defaults(), Cfg0),
    #{target := N, shells := Shells, planes_per_shell := P, cluster_size := C} = Cfg,
    Counts = [Count || {_, _, _, Count} <- counts(N, Shells)],
    PlanesPer = [min(P, Count) || Count <- Counts, Count > 0],
    Clusters = lists:sum([(share(Count, Used, Pl) + C - 1) div C
                          || {Count, Used} <- lists:zip([X || X <- Counts, X > 0], PlanesPer),
                             Pl <- lists:seq(0, Used - 1)]),
    Planes = lists:sum(PlanesPer),
    Sh = length(PlanesPer),
    #{satellites => lists:sum(Counts), clusters => Clusters, planes => Planes, shells => Sh,
      managers => Clusters + Planes + Sh + 1, processes_min => N + Clusters + Planes + Sh + 1}.

%% shell I's share of N, the remainder to the first shells
share(N, NS, I) -> N div NS + (case I < N rem NS of true -> 1; false -> 0 end).

shell(Sh, {Lo, Hi}, Inc, Count, P, C, Cfg) ->
    ShId = <<"s-", Sh/binary>>,
    Used = min(P, Count),                                        %% no empty planes
    Planes = [plane(Sh, ShId, Pl, Used, Lo + (Hi - Lo) * Pl / max(1, Used), Inc, share(Count, Used, Pl), C, Cfg)
              || Pl <- lists:seq(0, Used - 1)],
    {ShId, Planes}.

plane(Sh, _ShId, Pl, Used, AltKm, IncDeg, Count, C, Cfg) ->
    PId = iolist_to_binary(io_lib:format("p-~s-~2..0B", [Sh, Pl])),
    Raan = 2 * math:pi() * Pl / Used,
    Specs = [sat(Sh, Pl, Slot, AltKm, IncDeg, Raan, 2 * math:pi() * Slot / Count, C, Cfg) || Slot <- lists:seq(0, Count - 1)],
    Clusters = group(Specs, C, Sh, Pl),
    {PId, Clusters}.

sat(Sh, Pl, Slot, AltKm0, IncDeg, Raan, U, C, #{sat := Base, epoch := E} = Cfg) ->
    %% alt_jitter_km: each satellite off its plane's altitude by a fixed amount
    %% derived from its id, within ±alt_jitter_km (a scenario for station-keeping)
    Id = iolist_to_binary(io_lib:format("sat-~s-~2..0B-~5..0B", [Sh, Pl, Slot])),
    J = maps:get(alt_jitter_km, Cfg, 0.0),
    AltKm = AltKm0 + J * (erlang:phash2(Id, 2001) - 1000) / 1000,
    {R, V} = swarm_orbit:circular(AltKm * 1000.0, IncDeg * math:pi() / 180, Raan, U),
    Base#{id => Id,
          shell => Sh, plane => Pl, cluster => Slot div C, sim_ns => 0, pos_m => R, vel_mps => V,
          cluster_mgr => cluster_id(Sh, Pl, Slot div C), manager_epoch => E}.

cluster_id(Sh, Pl, K) -> iolist_to_binary(io_lib:format("c-~s-~2..0B-~4..0B", [Sh, Pl, K])).

group(Specs, _C, Sh, Pl) ->
    Groups = maps:groups_from_list(fun(#{cluster := K}) -> K end, Specs),
    [{cluster_id(Sh, Pl, K), Ss} || {K, Ss} <- lists:keysort(1, maps:to_list(Groups))].
