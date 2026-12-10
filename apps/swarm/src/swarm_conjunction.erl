%% swarm_conjunction.erl
%% Conjunction screening (specification §10.9, Phase 3): when will a satellite
%% and another object pass closest, and how close. Pure and deterministic.
%%
%% States are {R, V} (metres, m/s, ECI-J2000) at a common epoch; times are seconds
%% after that epoch. Both bodies coast as the satellites do (advance/2: two-body, with
%% the run's perturbations if any, the objects' drag at the nominal coefficient): a burn
%% in the window is the caller's to model (swarm_avoid propagates a planned burn with
%% swarm_physics, then screens the coast after it).
%%
%% closest/5  the closest approach in [From, To]: the separation is sampled every
%%            Step seconds; every local minimum of the samples below ?REFINE_M is
%%            refined by golden-section search within one step on each side, and
%%            the least of them is the answer. A crossing at ~10 km/s moves several
%%            hundred km between samples, so a single best sample can belong to
%%            another pass: hence every local minimum, not the least sample.
%% screen/5   the satellites that come within Threshold of the object, cheapest
%%            first: a satellite whose radial band (perigee to apogee) does not
%%            meet the object's within Threshold cannot come close and is not
%%            propagated at all. The rest are screened in parallel.
%% screen_many/5  screen/5 for several objects, each satellite's trajectory computed
%%            once for all of them (trajectory/4, compared by closest_traj/2).
%%
%% With the perturbation modes that depend on the time (swarm_perturb:timed/1, the
%% geopotential: the Earth turns under the orbit), a prediction needs the common epoch's
%% simulation time T0 (seconds since the run's start): closest/6, screen/6,
%% screen_many/6, trajectory/5, advance/3, distance_at/4. Their forms without T0 refuse
%% those modes (a prediction with the Earth at the wrong angle would differ from the
%% satellites' own motion). A trajectory made with T0 carries it, {From, H, States, T0}.
-module(swarm_conjunction).

-export([closest/5, closest/6, screen/5, screen/6, screen_many/5, screen_many/6, radial_band/2,
         distance_at/3, distance_at/4, advance/2, advance/3, trajectory/4, trajectory/5, closest_traj/2]).

%% T0 for a prediction made without one: refused when the run's force depends on the time
untimed() ->
    case swarm_perturb:timed(swarm_perturb:enabled()) of
        true -> error({prediction_needs_time, swarm_perturb:enabled()});
        false -> 0.0
    end.

-define(REFINE_M, 1.0e6).        %% local minima below 1,000 km are refined
-define(GOLDEN_ITER, 60).
-define(PHI, 0.6180339887498949).

%% #{tca_s, miss_m, rel_speed_mps}
%% The bodies move as the satellites do (advance/2: with the run's perturbations; two-body
%% motion predicted the passes of a J2 run with the Earth's flattening left out). The
%% samples are taken walking forward, each from the one before; a minimum is refined
%% from the sample before it.
closest(A, B, From, To, Step) -> closest(A, B, From, To, Step, untimed()).

closest({_, _} = A, {_, _} = B, From, To, Step, T0) when To > From, Step > 0 ->
    closest_traj(trajectory(A, From, To, Step, T0), trajectory(B, From, To, Step, T0)).

%% a body's states at every sample of [From, To]: {From, H, [State], T0}
trajectory(S, From, To, Step) -> trajectory(S, From, To, Step, untimed()).

trajectory(S, From, To, Step, T0) ->
    N = max(1, ceil((To - From) / Step)),
    H = (To - From) / N,
    S0 = advance(S, T0, From),
    {_, _, Acc} = lists:foldl(fun(_, {Sx, Tx, L}) -> S1 = advance(Sx, T0 + Tx, H), {S1, Tx + H, [S1 | L]} end,
                              {S0, From, [S0]}, lists:seq(1, N)),
    {From, H, lists:reverse(Acc), T0}.

%% the closest approach of two bodies from their trajectories (the same samples)
closest_traj({From, H, La}, {From, H, Lb}) -> closest_traj({From, H, La, untimed()}, {From, H, Lb, untimed()});
closest_traj({From, H, La, T0}, {From, H, Lb, _}) ->
    {Sa, Sb} = {list_to_tuple(La), list_to_tuple(Lb)},
    N = tuple_size(Sa),
    To = From + H * (N - 1),
    Samples = [{From + H * (I - 1), swarm_orbit:norm(swarm_orbit:sub(element(1, element(I, Sa)), element(1, element(I, Sb))))}
               || I <- lists:seq(1, N)],
    At = {From, H, Sa, Sb, T0},
    Minima = local_minima(Samples),
    Refined = [refine(At, T, H, From, To) || {T, D} <- Minima, D < ?REFINE_M],
    {Tca, Miss} = lists:foldl(fun({T, D}, {_, BD}) when D < BD -> {T, D}; (_, Acc) -> Acc end,
                              hd(lists:keysort(2, Samples)), Refined),
    #{tca_s => Tca, miss_m => Miss, rel_speed_mps => rel_speed_from(At, Tca, H, From)}.

%% a body's state Dt seconds on, with the run's perturbations (swarm_perturb), as the
%% satellites move; with none, the exact two-body motion as before. advance/3: from
%% simulation time T (seconds since the run's start).
advance(S, Dt) -> advance(S, untimed(), Dt).

advance({R, V}, _T, Dt) when Dt == 0 -> {R, V};
advance({R, V}, T, Dt) ->
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    swarm_perturb:perturb(swarm_perturb:enabled(), null, {R, V}, {R1, V1}, Dt, T).

%% the least distance within one sample on each side of T, from the sample before
refine(At, T, H, From, To) ->
    Lo = max(From, T - H), Hi = min(To, T + H),
    {Base, {Sa, Sb}} = base(At, Lo, H, From),
    T0 = element(5, At),
    D = fun(X) -> swarm_orbit:norm(swarm_orbit:sub(element(1, advance(Sa, T0 + Base, X - Base)),
                                                   element(1, advance(Sb, T0 + Base, X - Base)))) end,
    golden(D, Lo, Hi, ?GOLDEN_ITER).

%% the sample at or before X: {its time, {A's state, B's state}}
base({From, H, Sa, Sb, _}, X, _, _) ->
    K = min(tuple_size(Sa) - 1, max(0, floor((X - From) / H + 1.0e-9))),
    {From + H * K, {element(K + 1, Sa), element(K + 1, Sb)}}.

rel_speed_from(At, T, H, From) ->
    {Base, {Sa, Sb}} = base(At, T, H, From),
    T0 = element(5, At),
    {_, Va} = advance(Sa, T0 + Base, T - Base), {_, Vb} = advance(Sb, T0 + Base, T - Base),
    swarm_orbit:norm(swarm_orbit:sub(Va, Vb)).

%% [#{sat, tca_s, miss_m, rel_speed_mps}] below Threshold, closest first, and how
%% many satellites the radial filter left out: {Hits, #{screened, filtered_out}}.
screen(Sats, Obj, Horizon, Threshold, Step) -> screen(Sats, Obj, Horizon, Threshold, Step, untimed()).

screen(Sats, Obj, Horizon, Threshold, Step, T0) ->
    hd(screen_many(Sats, [Obj], Horizon, Threshold, Step, T0)).

%% screen/5 for several objects at once: [{Hits, Stats}], one per object, in order. Every
%% satellite's trajectory is computed once and compared with every object whose radial
%% band it meets (with the run's perturbations a trajectory costs some ten times the
%% two-body one, and computed again for each object the screening fell behind the clock).
%% Each process computes, compares and drops its satellites' trajectories in turn.
screen_many(Sats, Objs, Horizon, Threshold, Step) -> screen_many(Sats, Objs, Horizon, Threshold, Step, untimed()).

screen_many(Sats, Objs, Horizon, Threshold, Step, T0) ->
    Bands = [radial_band(element(1, O), element(2, O)) || O <- Objs],
    Trajs = [trajectory(O, 0.0, Horizon, Step, T0) || O <- Objs],
    Indexed = lists:zip(lists:seq(1, length(Objs)), lists:zip(Bands, Trajs)),
    Near = fun(R, V) ->
               {Lo, Hi} = radial_band(R, V),
               [{K, Tr} || {K, {{OLo, OHi}, Tr}} <- Indexed, Lo - Threshold =< OHi andalso OLo =< Hi + Threshold]
           end,
    Self = self(),
    Chunks = chunks(Sats, max(1, ceil(length(Sats) / erlang:system_info(schedulers_online)))),
    Refs = [begin
                Ref = make_ref(),
                spawn_link(fun() ->
                    Self ! {Ref, lists:append(
                                   [case Near(R, V) of
                                        [] -> [];
                                        Ks ->
                                            Tr = trajectory({R, V}, 0.0, Horizon, Step, T0),
                                            [{near, K} || {K, _} <- Ks] ++
                                            [{hit, K, Hit#{sat => Id}} || {K, To} <- Ks,
                                                                          #{miss_m := M} = Hit <- [closest_traj(Tr, To)],
                                                                          M < Threshold]
                                    end || {Id, R, V} <- C])}
                end),
                Ref
            end || C <- Chunks],
    All = lists:append([receive {Ref, X} -> X end || Ref <- Refs]),
    [begin
         Hits = [H || {hit, K1, H} <- All, K1 =:= K],
         Screened = length([x || {near, K1} <- All, K1 =:= K]),
         {lists:sort(fun(#{miss_m := X}, #{miss_m := Y}) -> X =< Y end, Hits),
          #{screened => Screened, filtered_out => length(Sats) - Screened}}
     end || K <- lists:seq(1, length(Objs))].

%% Perigee and apogee radius of the orbit through {R, V}, metres.
radial_band(R, V) ->
    Mu = swarm_orbit:mu(),
    Rn = swarm_orbit:norm(R),
    E = swarm_orbit:dot(V, V) / 2 - Mu / Rn,
    Hm = swarm_orbit:norm(swarm_orbit:cross(R, V)),
    case E < 0 of
        true ->
            A = -Mu / (2 * E),
            Ecc = math:sqrt(max(0.0, 1 + 2 * E * Hm * Hm / (Mu * Mu))),
            {A * (1 - Ecc), A * (1 + Ecc)};
        false -> {Hm * Hm / (2 * Mu), infinity}      %% not bound: any radius beyond perigee
    end.

distance_at(A, B, T) -> distance_at(A, B, T, untimed()).

distance_at(A, B, T, T0) ->
    swarm_orbit:norm(swarm_orbit:sub(element(1, advance(A, T0, T)), element(1, advance(B, T0, T)))).

local_minima([_] = L) -> L;
local_minima([{_, D0} = F, {_, D1} | _] = L) ->
    First = [F || D0 =< D1],
    First ++ inner(L).

inner([{_, A}, {_, B} = M, {_, C} = N | Rest]) when B =< A, B =< C -> [M | inner([M, N | Rest])];
inner([_, M, N | Rest]) -> inner([M, N | Rest]);
inner([{_, A}, {_, B} = L]) when B =< A -> [L];
inner(_) -> [].

golden(D, Lo, Hi, 0) -> T = (Lo + Hi) / 2, {T, D(T)};
golden(D, Lo, Hi, K) ->
    X1 = Hi - ?PHI * (Hi - Lo),
    X2 = Lo + ?PHI * (Hi - Lo),
    case D(X1) < D(X2) of
        true -> golden(D, Lo, X2, K - 1);
        false -> golden(D, X1, Hi, K - 1)
    end.

chunks([], _) -> [];
chunks(L, N) when length(L) =< N -> [L];
chunks(L, N) -> {H, T} = lists:split(N, L), [H | chunks(T, N)].
