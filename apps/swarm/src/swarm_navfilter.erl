%% swarm_navfilter.erl
%% A member's relative orbit estimated from many noisy relative positions, as a
%% formation's navigation would (not from one noisy reading: an along-track velocity
%% error of 1 mm/s reads as an offset of the mean orbit of ~1.8 m). Pure.
%%
%% Batch least squares in the Clohessy-Wiltshire model (swarm_relative:hcw/3): the
%% relative state X0 at the window's first time t0 is fitted to the positions measured
%% since, the member's own burns entering as known impulses (at their middle, their
%% commanded delta-v, in the frame's axes); the state now is X0 carried forward with
%% them. Velocities are not measured at all: they come from the positions' course.
%% With a large residual (a burn the manager did not command: a misfire) the fit is
%% not used. (A seventh parameter, an along-track drift of its own for J2, was tried
%% and made it worse: over two orbits of noisy positions drift and offset are hard
%% to tell apart.)
-module(swarm_navfilter).

-export([fit/4, fit_physics/5]).

%% Obs: [{T_s, {X, Y, Z}}] (curvilinear, metres), Imp: [{T_s, {Dvx, Dvy, Dvz}}], Now_s
%% -> {ok, {Pos, Vel}, ResidualRms_m} | insufficient | {inconsistent, ResidualRms_m}
fit(N, Obs, Imp, Now) when length(Obs) >= 8 ->
    T0 = lists:min([T || {T, _} <- Obs]),
    Basis = [{{1.0, 0.0, 0.0}, {0.0, 0.0, 0.0}}, {{0.0, 1.0, 0.0}, {0.0, 0.0, 0.0}}, {{0.0, 0.0, 1.0}, {0.0, 0.0, 0.0}},
             {{0.0, 0.0, 0.0}, {1.0, 0.0, 0.0}}, {{0.0, 0.0, 0.0}, {0.0, 1.0, 0.0}}, {{0.0, 0.0, 0.0}, {0.0, 0.0, 1.0}}],
    Rows = lists:append([begin
                             Cols = [pos(swarm_relative:hcw(N, B, T - T0)) || B <- Basis],
                             {Ix, Iy, Iz} = impulses(N, Imp, T0, T),
                             [{[element(1, C) || C <- Cols], X - Ix}, {[element(2, C) || C <- Cols], Y - Iy},
                              {[element(3, C) || C <- Cols], Z - Iz}]
                         end || {T, {X, Y, Z}} <- Obs]),
    case solve(normal(Rows)) of
        {ok, X0} ->
            Res = math:sqrt(lists:sum([sq(dot(A, X0) - B) || {A, B} <- Rows]) / length(Rows)),
            [A1, A2, A3, A4, A5, A6] = X0,
            put(swarm_navfilter_x0, {T0, {{A1, A2, A3}, {A4, A5, A6}}}),
            {P, V} = swarm_relative:hcw(N, {{A1, A2, A3}, {A4, A5, A6}}, Now - T0),
            {Ip, Iv} = impulses_state(N, Imp, T0, Now),
            {ok, {swarm_orbit:add(P, Ip), swarm_orbit:add(V, Iv)}, Res};
        singular -> insufficient
    end;
fit(_, _, _, _) -> insufficient.

pos({P, _}) -> P.

%% the position the impulses after T0 have added by T
impulses(N, Imp, T0, T) ->
    lists:foldl(fun({Tb, Dv}, Acc) when Tb > T0, Tb < T ->
                        swarm_orbit:add(Acc, pos(swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb)));
                   (_, Acc) -> Acc
                end, {0.0, 0.0, 0.0}, Imp).

impulses_state(N, Imp, T0, T) ->
    lists:foldl(fun({Tb, Dv}, {Ap, Av}) when Tb > T0, Tb < T ->
                        {P, V} = swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb),
                        {swarm_orbit:add(Ap, P), swarm_orbit:add(Av, V)};
                   (_, Acc) -> Acc
                end, {{0.0, 0.0, 0.0}, {0.0, 0.0, 0.0}}, Imp).

%% the normal equations A'A x = A'b, as an augmented 6x7 matrix
normal([{A0, _} | _] = Rows) ->
    Idx = lists:seq(1, length(A0)),
    [[lists:sum([lists:nth(I, A) * lists:nth(J, A) || {A, _} <- Rows]) || J <- Idx]
     ++ [lists:sum([lists:nth(I, A) * B || {A, B} <- Rows])] || I <- Idx].

%% Gaussian elimination with partial pivoting
solve(M) -> solve(M, 1, length(M)).
solve(M, K, Nn) when K > Nn -> {ok, back(M, Nn)};
solve(M, K, Nn) ->
    {Below, _} = lists:split(K - 1, M),
    Rest = lists:nthtail(K - 1, M),
    Pivot = lists:foldl(fun(R, Best) -> case abs(lists:nth(K, R)) > abs(lists:nth(K, Best)) of true -> R; false -> Best end end,
                        hd(Rest), Rest),
    P = lists:nth(K, Pivot),
    case abs(P) < 1.0e-12 of
        true -> singular;
        false ->
            Others = lists:delete(Pivot, Rest),
            Elim = [[Rv - lists:nth(K, R) / P * Pv || {Rv, Pv} <- lists:zip(R, Pivot)] || R <- Others],
            solve(Below ++ [Pivot | Elim], K + 1, Nn)
    end.

back(M, Nn) ->
    lists:foldl(fun(I, Xs) ->
                    R = lists:nth(I, M),
                    S = lists:sum([lists:nth(J, R) * X || {J, X} <- lists:zip(lists:seq(I + 1, Nn), Xs)]),
                    [(lists:nth(Nn + 1, R) - S) / lists:nth(I, R) | Xs]
                end, [], lists:seq(Nn, 1, -1)).

dot(A, B) -> lists:sum([X * Y || {X, Y} <- lists:zip(A, B)]).
sq(X) -> X * X.

%% -- with the simulation's own physics -------------------------------------------------
%%
%% The linear (CW) model leaves out J2: with no navigation error at all a formation
%% planned from the CW fit reached 46 m (exact states: 21 m). fit_physics/5 fits the
%% member's relative state at the window's start with the same force model the
%% satellites move by (swarm_orbit + swarm_perturb, Mode): the reference from its
%% measured state at that time, the member from the relative state being fitted, both
%% propagated to every measurement (the member's own burns as impulses in its frame),
%% Gauss-Newton from the CW fit's state (numerical Jacobian). Drag at the nominal
%% ballistic coefficient (the manager does not know each satellite's own). (A seventh
%% parameter for the difference of the two satellites' drag was tried: once the drag
%% was made independent of the step it changed nothing but the cost, and was removed.)
%%
%% Obs: [{T_s, Pos, ChiefRV}] (the reference's measured inertial state with each),
%% Imp as fit/4, Now_s, N the mean motion (for the CW start)
%% -> {ok, {Pos, Vel}, ResidualRms_m} | insufficient
fit_physics(Mode, N, Obs, Imp, Now) ->
    Obs2 = [{T, P} || {T, P, _} <- Obs],
    case fit(N, Obs2, Imp, Now) of
        {ok, _, _} ->
            {T0, {P0, V0}} = get(swarm_navfilter_x0),
            Sorted = lists:keysort(1, Obs),
            {_, _, Ch0} = hd([O || {T, _, _} = O <- Sorted, T =:= T0]),
            Times = [T || {T, _, _} <- Sorted],
            %% the reference's track is the same for every member of a formation (same
            %% measurement times and states): computed once (kept in the caller's process)
            Chief = memo({chief, Ch0, Times, Mode}, fun() -> chain(Mode, Ch0, T0, Times, []) end),
            Meas = [P || {_, P, _} <- Sorted],
            Resid = fun(X) ->
                        Dep = member_chain(Mode, swarm_relative:from_curv(Ch0, xpos(X), xvel(X)), T0, Times, Imp),
                        lists:append([[A - B || {A, B} <- lists:zip(tuple_to_list(swarm_relative:curv_position(C, D)),
                                                                     tuple_to_list(M))]
                                      || {C, D, M} <- lists:zip3(Chief, Dep, Meas)])
                    end,
            X = gauss_newton(Resid, vec(P0, V0), 4),
            R = Resid(X),
            Rms = math:sqrt(lists:sum([E * E || E <- R]) / length(R)),
            [ChNow] = memo({chief_now, Ch0, Now, Mode}, fun() -> chain(Mode, Ch0, T0, [Now], []) end),
            [DepNow] = member_chain(Mode, swarm_relative:from_curv(Ch0, xpos(X), xvel(X)), T0, [Now], Imp),
            {ok, swarm_relative:to_curv(ChNow, DepNow), Rms};
        Other -> Other
    end.

vec({A, B, C}, {D, E, F}) -> [A, B, C, D, E, F].
xpos([A, B, C | _]) -> {A, B, C}.
xvel([_, _, _, D, E, F]) -> {D, E, F}.

%% one coasting step with the run's perturbations (step-independent: swarm_perturb)
step(_, {R, V}, Dt) when Dt == 0 -> {R, V};
step(Mode, {R, V}, Dt) ->
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    swarm_perturb:perturb(Mode, null, {R, V}, {R1, V1}, Dt).

%% the states at the given times (ascending), from S at T0
chain(Mode, S, T0, Times, _) ->
    {_, _, Out} = lists:foldl(fun(T, {Tp, Sp, Acc}) -> S1 = step(Mode, Sp, T - Tp), {T, S1, [S1 | Acc]} end,
                              {T0, S, []}, Times),
    lists:reverse(Out).

%% the same with the member's own burns as impulses in its own frame (radial, along-track, normal)
member_chain(Mode, S, T0, Times, Imp) ->
    Events = lists:sort([{T, obs} || T <- Times] ++ [{Tb, {imp, Dv}} || {Tb, Dv} <- Imp, Tb > T0]),
    {_, _, Out} = lists:foldl(fun({T, What}, {Tp, Sp, Acc}) ->
                                  S1 = step(Mode, Sp, T - Tp),
                                  case What of
                                      obs -> {T, S1, [S1 | Acc]};
                                      {imp, Dv} -> {T, kick(S1, Dv), Acc}
                                  end
                              end, {T0, S, []}, [E || {T, _} = E <- Events, T =< lists:max(Times)]),
    lists:reverse(Out).

kick({R, V}, {Dr, Dt, Dn}) ->
    {Ur, Ut, Un} = swarm_relative:frame(R, V),
    {R, swarm_orbit:add(V, swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(Dr, Ur), swarm_orbit:scale(Dt, Ut)),
                                           swarm_orbit:scale(Dn, Un)))}.

%% Gauss-Newton with a forward-difference Jacobian
gauss_newton(_, X, 0) -> X;
gauss_newton(F, X, K) ->
    R0 = F(X),
    H = [1.0, 1.0, 1.0, 1.0e-3, 1.0e-3, 1.0e-3],
    Cols = [[(A - B) / Hi || {A, B} <- lists:zip(F(bump(X, I, Hi)), R0)] || {I, Hi} <- lists:enumerate(H)],
    Rows = [{[lists:nth(J, C) || C <- Cols], -Rj} || {J, Rj} <- lists:enumerate(R0)],
    case solve(normal(Rows)) of
        {ok, D} ->
            X1 = [Xi + Di || {Xi, Di} <- lists:zip(X, D)],
            %% converged: under a centimetre and 0.01 mm/s (far below the measurements' errors)
            {Dp, Rest} = lists:split(3, D),
            case lists:max([abs(Di) || Di <- Dp]) < 0.01 andalso lists:max([abs(Di) || Di <- lists:sublist(Rest, 3)]) < 1.0e-5 of
                true -> X1;
                false -> gauss_newton(F, X1, K - 1)
            end;
        singular -> X
    end.

bump(X, I, H) -> [case J of I -> Xj + H; _ -> Xj end || {J, Xj} <- lists:enumerate(X)].

%% a small cache in the process dictionary (the last few keys only)
memo(Key, F) ->
    K = {?MODULE, erlang:phash2(Key)},
    case get(K) of
        undefined ->
            V = F(),
            Keys = case get({?MODULE, keys}) of undefined -> []; L -> L end,
            [erase(Old) || Old <- lists:nthtail(min(length(Keys), 8), Keys)],
            put({?MODULE, keys}, [K | lists:sublist(Keys, 8)]),
            put(K, V),
            V;
        V -> V
    end.
