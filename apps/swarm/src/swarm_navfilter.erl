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

-export([fit/4, fit_physics/5, fit_physics/6, fit_physics_cov/5, fit_physics_cov/6, lsq/1]).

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
    case lsq(Rows) of
        {ok, X0, _} ->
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

%% Least squares min |A x - b|, Rows [{ARow, B}], by Householder QR of A itself:
%% {ok, X, R} (R the n x n upper triangle, rows) | singular. (The normal equations A'A x
%% = A'b, solved before, square A's condition number; with positions in metres and
%% velocities in m/s in one state the columns differ by some thousand times.)
lsq([{A0, _} | _] = Rows) ->
    N = length(A0),
    %% columns of [A | b]
    Cols0 = transpose([A ++ [B] || {A, B} <- Rows]),
    Cols = householder(Cols0, 1, N),
    R = [[lists:nth(I, C) || C <- lists:sublist(Cols, N)] || I <- lists:seq(1, N)],
    Qb = lists:sublist(lists:last(Cols), N),
    %% singular: a diagonal entry negligible against its own column's size (the columns'
    %% scales differ by orders of magnitude)
    Sizes = [norm(C) || C <- lists:sublist(Cols0, N)],
    case lists:any(fun({I, Ri}) -> abs(lists:nth(I, Ri)) =< 1.0e-12 * lists:nth(I, Sizes) end, lists:enumerate(R)) of
        true -> singular;
        false -> {ok, upper_solve(R, Qb), R}
    end.

transpose([[] | _]) -> [];
transpose(M) -> [[hd(R) || R <- M] | transpose([tl(R) || R <- M])].

%% column K's reflection applied to columns K.. (each a list over all rows)
householder(Cols, K, N) when K > N -> Cols;
householder(Cols, K, N) ->
    {Done, [Ck | Rest]} = lists:split(K - 1, Cols),
    {Top, X} = lists:split(K - 1, Ck),
    Alpha = case hd(X) >= 0 of true -> -norm(X); false -> norm(X) end,
    V = [hd(X) - Alpha | tl(X)],
    Vv = dot(V, V),
    Reflect = fun(C) ->
                  {Ct, Cb} = lists:split(K - 1, C),
                  S = 2 * dot(V, Cb) / Vv,
                  Ct ++ [Ci - S * Vi || {Ci, Vi} <- lists:zip(Cb, V)]
              end,
    case Vv == 0 of
        true -> householder(Cols, K + 1, N);
        false -> householder(Done ++ [Top ++ [Alpha | [0.0 || _ <- tl(X)]] | [Reflect(C) || C <- Rest]], K + 1, N)
    end.

norm(X) -> math:sqrt(dot(X, X)).

%% R x = B, R upper triangular (rows)
upper_solve(R, B) ->
    N = length(R),
    lists:foldl(fun(I, Xs) ->
                    Ri = lists:nth(I, R),
                    S = lists:sum([lists:nth(J, Ri) * X || {J, X} <- lists:zip(lists:seq(I + 1, N), Xs)]),
                    [(lists:nth(I, B) - S) / lists:nth(I, Ri) | Xs]
                end, [], lists:seq(N, 1, -1)).

%% (R'R)^-1 = R^-1 R^-T: the inverse's columns by solving R x = e_i
rtr_inv(R) ->
    N = length(R),
    Inv = transpose([upper_solve(R, [case J of I -> 1.0; _ -> 0.0 end || J <- lists:seq(1, N)]) || I <- lists:seq(1, N)]),
    [[dot(Ri, Rj) || Rj <- Inv] || Ri <- Inv].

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
fit_physics(Mode, N, Obs, Imp, Now) -> fit_physics(Mode, N, Obs, Imp, Now, untimed()).

%% (Base: the simulation time, seconds since the run's start, of the fit's time origin; for
%% the perturbation modes whose force depends on the time; refused without it)
fit_physics(Mode, N, Obs, Imp, Now, Base) ->
    case fit_physics_cov(Mode, N, Obs, Imp, Now, Base) of
        {ok, Est, Rms, _} -> {ok, Est, Rms};
        Other -> Other
    end.

%% fit_physics/5 with the estimate's covariance: {ok, {Pos, Vel}, ResidualRms_m, Cov}
%% (Cov 6x6, rows, in the curvilinear frame now: the fit's (J'J)^-1 scaled by its residual
%% variance, carried from the window's start to now by the fit's own propagation,
%% linearised numerically). The measurements' errors are taken as independent; they are
%% not (each satellite's error is correlated in time), so it can understate.
fit_physics_cov(Mode, N, Obs, Imp, Now) -> fit_physics_cov(Mode, N, Obs, Imp, Now, untimed()).

fit_physics_cov(Mode, N, Obs, Imp, Now, Base) ->
    Obs2 = [{T, P} || {T, P, _} <- Obs],
    case fit(N, Obs2, Imp, Now) of
        {ok, _, _} ->
            {T0, {P0, V0}} = get(swarm_navfilter_x0),
            Sorted = lists:keysort(1, Obs),
            {_, _, Ch0} = hd([O || {T, _, _} = O <- Sorted, T =:= T0]),
            Times = [T || {T, _, _} <- Sorted],
            %% the reference's track is the same for every member of a formation (same
            %% measurement times and states): computed once (kept in the caller's process)
            Chief = memo({chief, Ch0, Times, Mode, Base}, fun() -> chain({Mode, Base}, Ch0, T0, Times, []) end),
            Meas = [P || {_, P, _} <- Sorted],
            Resid = fun(X) ->
                        Dep = member_chain({Mode, Base}, swarm_relative:from_curv(Ch0, xpos(X), xvel(X)), T0, Times, Imp),
                        lists:append([[A - B || {A, B} <- lists:zip(tuple_to_list(swarm_relative:curv_position(C, D)),
                                                                     tuple_to_list(M))]
                                      || {C, D, M} <- lists:zip3(Chief, Dep, Meas)])
                    end,
            X = gauss_newton(Resid, vec(P0, V0), 4),
            R = Resid(X),
            Rms = math:sqrt(lists:sum([E * E || E <- R]) / length(R)),
            [ChNow] = memo({chief_now, Ch0, Now, Mode, Base}, fun() -> chain({Mode, Base}, Ch0, T0, [Now], []) end),
            NowOf = fun(Xa) ->
                        [DepNow] = member_chain({Mode, Base}, swarm_relative:from_curv(Ch0, xpos(Xa), xvel(Xa)), T0, [Now], Imp),
                        swarm_relative:to_curv(ChNow, DepNow)
                    end,
            Est = NowOf(X),
            {ok, Est, Rms, covariance(Resid, X, R, NowOf, Est)};
        Other -> Other
    end.

vec({A, B, C}, {D, E, F}) -> [A, B, C, D, E, F].

-define(H, [1.0, 1.0, 1.0, 1.0e-3, 1.0e-3, 1.0e-3]).

%% the estimate's covariance now (see fit_physics_cov/5); null when the fit is singular
covariance(Resid, X, R0, NowOf, Est) ->
    Cols = [[(A - B) / Hi || {A, B} <- lists:zip(Resid(bump(X, I, Hi)), R0)] || {I, Hi} <- lists:enumerate(?H)],
    case lsq([{[lists:nth(J, C) || C <- Cols], 0.0} || J <- lists:seq(1, length(R0))]) of
        {ok, _, Rm} ->
            Dof = max(1, length(R0) - 6),
            S2 = lists:sum([E * E || E <- R0]) / Dof,
            P0 = [[S2 * V || V <- Row] || Row <- rtr_inv(Rm)],
            %% the transition from the state at the window's start to now
            E0 = vec(element(1, Est), element(2, Est)),
            Phi = transpose([[(A - B) / Hi || {A, B} <- lists:zip(vec(element(1, Ei), element(2, Ei)), E0)]
                             || {I, Hi} <- lists:enumerate(?H), Ei <- [NowOf(bump(X, I, Hi))]]),
            mat_mul(mat_mul(Phi, P0), transpose(Phi));
        singular -> null
    end.

mat_mul(A, B) ->
    Bt = transpose(B),
    [[dot(Ra, Cb) || Cb <- Bt] || Ra <- A].
xpos([A, B, C | _]) -> {A, B, C}.
xvel([_, _, _, D, E, F]) -> {D, E, F}.

%% one coasting step with the run's perturbations (step-independent: swarm_perturb), from
%% the fit's relative time T (its origin at Base)
step(_, {R, V}, _, Dt) when Dt == 0 -> {R, V};
step({Mode, Base}, {R, V}, T, Dt) ->
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    swarm_perturb:perturb(Mode, null, {R, V}, {R1, V1}, Dt, Base + T).

untimed() ->
    case swarm_perturb:timed(swarm_perturb:enabled()) of
        true -> error({prediction_needs_time, swarm_perturb:enabled()});
        false -> 0.0
    end.

%% the states at the given times (ascending), from S at T0
chain(Mode, S, T0, Times, _) ->
    {_, _, Out} = lists:foldl(fun(T, {Tp, Sp, Acc}) -> S1 = step(Mode, Sp, Tp, T - Tp), {T, S1, [S1 | Acc]} end,
                              {T0, S, []}, Times),
    lists:reverse(Out).

%% the same with the member's own burns as impulses in its own frame (radial, along-track, normal)
member_chain(Mode, S, T0, Times, Imp) ->
    Events = lists:sort([{T, obs} || T <- Times] ++ [{Tb, {imp, Dv}} || {Tb, Dv} <- Imp, Tb > T0]),
    {_, _, Out} = lists:foldl(fun({T, What}, {Tp, Sp, Acc}) ->
                                  S1 = step(Mode, Sp, Tp, T - Tp),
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
    H = ?H,
    Cols = [[(A - B) / Hi || {A, B} <- lists:zip(F(bump(X, I, Hi)), R0)] || {I, Hi} <- lists:enumerate(H)],
    Rows = [{[lists:nth(J, C) || C <- Cols], -Rj} || {J, Rj} <- lists:enumerate(R0)],
    case lsq(Rows) of
        {ok, D, _} ->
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
