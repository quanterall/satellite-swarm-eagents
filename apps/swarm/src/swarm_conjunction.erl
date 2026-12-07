%% swarm_conjunction.erl
%% Conjunction screening (specification §10.9, Phase 3): when will a satellite
%% and another object pass closest, and how close. Pure and deterministic.
%%
%% States are {R, V} (metres, m/s, ECI-J2000-twobody) at a common epoch; times are
%% seconds after that epoch. Both bodies coast (two-body, swarm_orbit:propagate/3):
%% a burn in the window is the caller's to model (swarm_avoid propagates a
%% planned burn with swarm_physics, then screens the coast after it).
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
-module(swarm_conjunction).

-export([closest/5, screen/5, radial_band/2, distance_at/3]).

-define(REFINE_M, 1.0e6).        %% local minima below 1,000 km are refined
-define(GOLDEN_ITER, 60).
-define(PHI, 0.6180339887498949).

%% #{tca_s, miss_m, rel_speed_mps}
closest({_, _} = A, {_, _} = B, From, To, Step) when To > From, Step > 0 ->
    N = max(1, ceil((To - From) / Step)),
    Ts = [From + (To - From) * I / N || I <- lists:seq(0, N)],
    Ds = [distance_at(A, B, T) || T <- Ts],
    Samples = lists:zip(Ts, Ds),
    H = (To - From) / N,
    Minima = local_minima(Samples),
    Refined = [golden(A, B, max(From, T - H), min(To, T + H)) || {T, D} <- Minima, D < ?REFINE_M],
    {Tca, Miss} = lists:foldl(fun({T, D}, {_, BD}) when D < BD -> {T, D}; (_, Acc) -> Acc end,
                              hd(lists:keysort(2, Samples)), Refined),
    #{tca_s => Tca, miss_m => Miss, rel_speed_mps => rel_speed(A, B, Tca)}.

%% [#{sat, tca_s, miss_m, rel_speed_mps}] below Threshold, closest first, and how
%% many satellites the radial filter left out: {Hits, #{screened, filtered_out}}.
screen(Sats, Obj, Horizon, Threshold, Step) ->
    {OLo, OHi} = radial_band(element(1, Obj), element(2, Obj)),
    Near = [S || {_, R, V} = S <- Sats,
                 begin {Lo, Hi} = radial_band(R, V), Lo - Threshold =< OHi andalso OLo =< Hi + Threshold end],
    Self = self(),
    Chunks = chunks(Near, max(1, ceil(length(Near) / erlang:system_info(schedulers_online)))),
    Refs = [begin
                Ref = make_ref(),
                spawn_link(fun() ->
                    Self ! {Ref, [Hit#{sat => Id} || {Id, R, V} <- C,
                                  #{miss_m := M} = Hit <- [closest({R, V}, Obj, 0.0, Horizon, Step)],
                                  M < Threshold]}
                end),
                Ref
            end || C <- Chunks],
    Hits = lists:append([receive {Ref, H} -> H end || Ref <- Refs]),
    {lists:sort(fun(#{miss_m := X}, #{miss_m := Y}) -> X =< Y end, Hits),
     #{screened => length(Near), filtered_out => length(Sats) - length(Near)}}.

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

distance_at({Ra, Va}, {Rb, Vb}, T) ->
    {ok, A, _, _} = swarm_orbit:propagate(Ra, Va, T),
    {ok, B, _, _} = swarm_orbit:propagate(Rb, Vb, T),
    swarm_orbit:norm(swarm_orbit:sub(A, B)).

rel_speed({Ra, Va}, {Rb, Vb}, T) ->
    {ok, _, A, _} = swarm_orbit:propagate(Ra, Va, T),
    {ok, _, B, _} = swarm_orbit:propagate(Rb, Vb, T),
    swarm_orbit:norm(swarm_orbit:sub(A, B)).

local_minima([_] = L) -> L;
local_minima([{_, D0} = F, {_, D1} | _] = L) ->
    First = [F || D0 =< D1],
    First ++ inner(L).

inner([{_, A}, {_, B} = M, {_, C} = N | Rest]) when B =< A, B =< C -> [M | inner([M, N | Rest])];
inner([_, M, N | Rest]) -> inner([M, N | Rest]);
inner([{_, A}, {_, B} = L]) when B =< A -> [L];
inner(_) -> [].

golden(A, B, Lo, Hi) -> golden(A, B, Lo, Hi, ?GOLDEN_ITER).
golden(A, B, Lo, Hi, 0) -> T = (Lo + Hi) / 2, {T, distance_at(A, B, T)};
golden(A, B, Lo, Hi, K) ->
    X1 = Hi - ?PHI * (Hi - Lo),
    X2 = Lo + ?PHI * (Hi - Lo),
    case distance_at(A, B, X1) < distance_at(A, B, X2) of
        true -> golden(A, B, Lo, X2, K - 1);
        false -> golden(A, B, X1, Hi, K - 1)
    end.

chunks([], _) -> [];
chunks(L, N) when length(L) =< N -> [L];
chunks(L, N) -> {H, T} = lists:split(N, L), [H | chunks(T, N)].
