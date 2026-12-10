%% swarm_screen.erl
%% Screening many bodies against many at once, with a spatial filter: for a catalogue-
%% sized problem (10,000 satellites against 20,000 objects over a day) comparing every
%% pair sample by sample, as swarm_conjunction:screen_many/5 does, is far too slow.
%%
%% The bodies are advanced together in steps of Dt (swarm_conjunction:advance/2: the run's
%% perturbations); each body's path over a step, a segment, is boxed and widened by the
%% threshold and a margin for the path's curvature, and the box is put into every cubic
%% cell of side ?CELL_M it meets. Only bodies sharing a cell in the same step can come
%% within the threshold in it; each such pair, if the pair rule admits it, is refined
%% with swarm_conjunction:closest/5 around that step. The time span is split into chunks
%% screened in parallel, each from the bodies' states carried to its start.
%%
%% screen(Bodies, Admit, Horizon, Threshold, Dt) ->
%%     #{conjunctions => [#{a, b, tca_s, miss_m, rel_speed_mps}], candidates, steps, ms}
%%   Bodies: [{Id, Tag, {R, V}}] at time 0; Admit(TagA, TagB) -> boolean() (which pairs
%%   count, for example a satellite of one constellation against anything else); every
%%   pair once, the closest approach of each encounter (passes more than an orbit apart
%%   are separate encounters).
-module(swarm_screen).

-export([screen/5, screen/6]).

-define(CELL_M, 100000.0).

screen(Bodies, Admit, Horizon, Threshold, Dt) -> screen(Bodies, Admit, Horizon, Threshold, Dt, untimed()).

%% screen/5 with the bodies' common simulation time Ts (seconds since the run's start), for the
%% perturbation modes whose force depends on the time (swarm_perturb:timed/1); screen/5
%% refuses those
screen(Bodies, Admit, Horizon, Threshold, Dt, Ts) ->
    T0 = erlang:monotonic_time(millisecond),
    Steps = max(1, ceil(Horizon / Dt)),
    Chunks = erlang:system_info(schedulers_online),
    Per = ceil(Steps / Chunks),
    %% the sagitta of a path over Dt (v^2 Dt^2 / 8 r: under 0.2 km at 10 s in low orbit)
    %% and a kilometre more, as the margin
    Margin = Threshold + 1000.0 + 8000.0 * 8000.0 * Dt * Dt / (8 * 6.5e6),
    Ix = maps:from_list([{Id, {Tag, S}} || {Id, Tag, S} <- Bodies]),
    Self = self(),
    Refs = [begin
                Ref = make_ref(),
                spawn_link(fun() -> Self ! {Ref, chunk(Bodies, Admit, K * Per, min(Steps, (K + 1) * Per), Dt, Margin, Ts)} end),
                Ref
            end || K <- lists:seq(0, Chunks - 1), K * Per < Steps],
    Cands = lists:usort(lists:append([receive {Ref, C} -> C end || Ref <- Refs])),
    %% the steps where a pair met, merged into encounters (steps within an orbit's tenth)
    ByPair = maps:groups_from_list(fun({P, _}) -> P end, fun({_, K}) -> K end, Cands),
    Windows = [{A, B, Ks} || {{A, B}, Ks0} <- maps:to_list(ByPair), Ks <- encounters(lists:usort(Ks0))],
    Found = pmap(fun({A, B, Ks}) ->
                     {_, Sa} = maps:get(A, Ix), {_, Sb} = maps:get(B, Ix),
                     From = max(0.0, (hd(Ks) - 1) * Dt), To = min(Horizon, (lists:last(Ks) + 2) * Dt),
                     #{miss_m := M} = C = swarm_conjunction:closest(Sa, Sb, From, To, Dt, Ts),
                     case M < Threshold of true -> [C#{a => A, b => B}]; false -> [] end
                 end, Windows),
    #{conjunctions => lists:sort(fun(#{miss_m := X}, #{miss_m := Y}) -> X =< Y end, lists:append(Found)),
      candidates => length(Windows), steps => Steps, ms => erlang:monotonic_time(millisecond) - T0}.

%% the candidate {Pair, Step} of steps [K0, K1)
chunk(Bodies, Admit, K0, K1, Dt, Margin, Ts) ->
    S0 = [{Id, Tag, swarm_conjunction:advance(S, Ts, K0 * Dt)} || {Id, Tag, S} <- Bodies],
    {_, Acc} = lists:foldl(
                 fun(K, {States, Acc0}) ->
                     Next = [{Id, Tag, swarm_conjunction:advance(S, Ts + K * Dt, Dt)} || {Id, Tag, S} <- States],
                     {Next, step(States, Next, Admit, K, Margin, Acc0)}
                 end, {S0, []}, lists:seq(K0, K1 - 1)),
    Acc.

%% the pairs sharing a cell over step K whose paths, as straight segments, come within
%% the margin of each other (the segments' closest distance: a quadratic in the step's
%% fraction; without this test a cell's neighbours 100 km apart were all refined)
step(States, Next, Admit, K, Margin, Acc) ->
    Cells = lists:foldl(
              fun({{Id, Tag, {{Xa, Ya, Za} = P0, _}}, {_, _, {{Xb, Yb, Zb} = P1, _}}}, M) ->
                  Lo = fun(P, Q) -> floor((min(P, Q) - Margin) / ?CELL_M) end,
                  Hi = fun(P, Q) -> floor((max(P, Q) + Margin) / ?CELL_M) end,
                  E = {Id, Tag, P0, P1},
                  lists:foldl(fun(C, M1) -> maps:update_with(C, fun(L) -> [E | L] end, [E], M1) end, M,
                              [{I, J, L} || I <- lists:seq(Lo(Xa, Xb), Hi(Xa, Xb)), J <- lists:seq(Lo(Ya, Yb), Hi(Ya, Yb)),
                                            L <- lists:seq(Lo(Za, Zb), Hi(Za, Zb))])
              end, #{}, lists:zip(States, Next)),
    maps:fold(fun(_, [_, _ | _] = In, A0) ->
                      [{pair(Ia, Ib), K} || {Ia, Ta, A0a, A1a} <- In, {Ib, Tb, B0, B1} <- In, Ia < Ib,
                                            Admit(Ta, Tb) orelse Admit(Tb, Ta),
                                            segments_min(A0a, A1a, B0, B1) < Margin] ++ A0;
                 (_, _, A0) -> A0
              end, Acc, Cells).

%% the least distance of two points moving uniformly from A0 to A1 and B0 to B1 over the
%% same step
segments_min(A0, A1, B0, B1) ->
    D0 = swarm_orbit:sub(A0, B0),
    W = swarm_orbit:sub(swarm_orbit:sub(A1, A0), swarm_orbit:sub(B1, B0)),
    Ww = swarm_orbit:dot(W, W),
    T = case Ww > 0.0 of true -> max(0.0, min(1.0, -swarm_orbit:dot(D0, W) / Ww)); false -> 0.0 end,
    swarm_orbit:norm(swarm_orbit:add(D0, swarm_orbit:scale(T, W))).

pair(A, B) when A < B -> {A, B};
pair(A, B) -> {B, A}.

%% consecutive steps (gaps of at most 3) as one encounter
encounters([]) -> [];
encounters([K | Ks]) ->
    {Cur, Rest} = lists:foldl(fun(X, {[H | _] = C, R}) when X - H =< 3 -> {[X | C], R};
                                 (X, {C, R}) -> {[X], [lists:reverse(C) | R]}
                              end, {[K], []}, Ks),
    lists:reverse([lists:reverse(Cur) | Rest]).

pmap(F, L) ->
    N = erlang:system_info(schedulers_online),
    Chunks = chunks(L, max(1, ceil(length(L) / N))),
    Self = self(),
    Refs = [begin R = make_ref(), spawn_link(fun() -> Self ! {R, lists:map(F, C)} end), R end || C <- Chunks],
    lists:append([receive {R, X} -> X end || R <- Refs]).

chunks([], _) -> [];
chunks(L, N) when length(L) =< N -> [L];
chunks(L, N) -> {A, B} = lists:split(N, L), [A | chunks(B, N)].

untimed() ->
    case swarm_perturb:timed(swarm_perturb:enabled()) of
        true -> error({prediction_needs_time, swarm_perturb:enabled()});
        false -> 0.0
    end.
