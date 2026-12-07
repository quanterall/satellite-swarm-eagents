%% swarm_formation.erl
%% A physical formation: satellites keeping defined relative orbits around a
%% reference satellite (the chief). Independent of the management cluster: a
%% formation is an orbital-control grouping (formation_id), a cluster a
%% distributed-systems one (cluster_id). Pure and deterministic; the formation's
%% manager (bench/formation, later the engine) commands the burns, and every burn
%% passes the satellite's checks and the Safety Validator.
%%
%% A member's target is a natural relative orbit (swarm_relative:pco/5): its
%% along-track place yc, its ellipse rho (rho/2 radially, rho along-track and
%% cross-track) and phase alpha. Natural: once on it, it needs no thrust; the
%% satellites' weak thrusters (0.05 N on 800 kg) could not hold an arbitrary fixed
%% radial or cross-track offset against the orbital dynamics.
%%
%% The relative motion (Clohessy-Wiltshire), from the member's state now:
%%   x(t) = x_c + B cos(nt) + D sin(nt)      B = -(3x + 2 ydot/n), D = xdot/n
%%   z(t) = Cz cos(nt) + Sz sin(nt)          Cz = z, Sz = zdot/n
%%   y drifts at -3/2 n x_c about its centre y_c
%% An along-track impulse dv at a time tau from now changes x_c by 2 dv/n and
%% (B, D) by -(2 dv/n)(cos n tau, sin n tau); a normal impulse changes (Cz, Sz) by
%% (dv/n)(-sin n tau, cos n tau). So (plan/4):
%%   drift and place  give the member the drift that brings y_c back in tau_s,
%%                    xc_des = -E/(1.5 n tau_s) within +-xc_max: two along-track burns
%%                    of the same sign half an orbit apart (they leave the ellipse alone)
%%   the ellipse      two along-track burns of opposite sign half an orbit apart, the
%%                    first where the ellipse error asks for it (they leave the drift alone)
%%   cross-track      one normal burn, timed the same way
%% The along-track pairs share their times; within the deadbands nothing is done.
-module(swarm_formation).

-export([target/3, error/4, plan/4, plan/5, defaults/0]).
-export([rereference/2, interpolate/3, min_separation/3, min_separation_pair/2, predicted_separation/4, predicted_separation/5]).

defaults() ->
    #{tau_s => 2 * 5700.0,          %% correct an along-track error over about two orbits
      xc_max_m => 50.0,             %% at most this much drift (radial offset of the mean orbit)
      deadband_xc_m => 0.2,           %% 1 m let a member drift ~9 m an orbit
      deadband_yc_m => 5.0,
      deadband_ellipse_m => 2.0,
      deadband_cross_m => 2.0,
      %% no burn beyond this (0.05 N on 800 kg: ~24 minutes): a larger change is
      %% spread over several orbits, the plan being made again each orbit
      max_dv_per_burn_mps => 0.09}.

%% The member's target relative state T seconds after the formation's epoch. In the
%% orbit's plane an ellipse around its along-track place (rho, phase alpha); out of
%% it a cross-track oscillation of its own (rho_z, phase beta; by default rho and
%% alpha: a projected circular orbit). With beta = alpha + pi/2 (a helix, as
%% TanDEM-X flies) the radial and cross-track motions are never zero together, so
%% two such satellites sharing an along-track place cannot meet ("E/I-vector
%% separation"): a reconfiguration needs this.
target(N, #{yc := Yc, rho := Rho, alpha := A} = M, T) ->
    Th = N * T + A,
    Rz = maps:get(rho_z, M, Rho),
    Tz = N * T + maps:get(beta, M, A),
    {{Rho / 2 * math:cos(Th), Yc - Rho * math:sin(Th), Rz * math:cos(Tz)},
     {-Rho / 2 * N * math:sin(Th), -Rho * N * math:cos(Th), -Rz * N * math:sin(Tz)}}.

%% how far the member is from its target, T seconds after the formation's epoch
error(N, Rel, M, T) ->
    {{X, Y, Z}, _} = Rel,
    {{Xt, Yt, Zt}, _} = target(N, M, T),
    {Xc, Ycm} = swarm_relative:centres(N, Rel),
    #{position_m => math:sqrt((X - Xt) * (X - Xt) + (Y - Yt) * (Y - Yt) + (Z - Zt) * (Z - Zt)),
      rtn_m => {X - Xt, Y - Yt, Z - Zt},
      drift_xc_m => Xc, place_error_m => Ycm - maps:get(yc, M)}.

%% The burns that bring the member back to its target, T seconds after the
%% formation's epoch: [{Delay_s, Direction, Dv_mps}], Delay_s from now (< 1.5 orbits).
plan(N, {{X, _, Z}, {Xd, Yd, Zd}} = Rel, #{rho := Rho, alpha := A} = M, T, P0) ->
    P = maps:merge(defaults(), P0),
    Period = 2 * math:pi() / N,
    Th = N * T + A,                                   %% the target's phase now
    %% drift and place: the change of x_c wanted
    {Xc, Yc} = swarm_relative:centres(N, Rel),
    E = maps:get(yc, M) - Yc,
    Max = maps:get(xc_max_m, P),
    %% xc_bias_m: the offset that cancels the member's own along-track drift (with J2,
    %% members of a slightly different inclination drift; swarm_formations measures it)
    Bias = maps:get(xc_bias_m, M, 0.0),
    XcDes = Bias + case abs(E) < maps:get(deadband_yc_m, P) of
        true -> 0.0;
        false -> max(-Max, min(Max, -E / (1.5 * N * maps:get(tau_s, P))))
    end,
    DXc = case abs(XcDes - Xc) < maps:get(deadband_xc_m, P) of true -> 0.0; false -> XcDes - Xc end,
    Dd = N / 2 * DXc / 2,                             %% each of the two same-sign burns
    %% the ellipse: the change of (B, D) wanted, made by +De at tau1 and -De half an orbit later
    B = -(3 * X + 2 * Yd / N), D = Xd / N,
    {ReqB, ReqD} = {Rho / 2 * math:cos(Th) - B, -Rho / 2 * math:sin(Th) - D},
    ReqE = math:sqrt(ReqB * ReqB + ReqD * ReqD),
    {Tau1, De} = case ReqE < maps:get(deadband_ellipse_m, P) of
        true -> {0.0, 0.0};
        false -> {mod2pi(math:atan2(-ReqD, -ReqB)) / N, N / 4 * ReqE}
    end,
    Along = [{Tau1, Dd + De}, {Tau1 + Period / 2, Dd - De}],
    %% cross-track: the change of (Cz, Sz) wanted, by one normal burn
    Rz = maps:get(rho_z, M, Rho),
    Thz = N * T + maps:get(beta, M, A),
    {ReqC, ReqS} = {Rz * math:cos(Thz) - Z, -Rz * math:sin(Thz) - Zd / N},
    ReqZ = math:sqrt(ReqC * ReqC + ReqS * ReqS),
    Cross = case ReqZ < maps:get(deadband_cross_m, P) of
        true -> [];
        false -> [{mod2pi(math:atan2(-ReqC, ReqS)) / N, N * ReqZ, normal}]
    end,
    Cap = maps:get(max_dv_per_burn_mps, P),
    [{Tau, case Dv > 0 of true -> prograde; false -> retrograde end, min(Cap, abs(Dv))} || {Tau, Dv} <- Along, abs(Dv) > 1.0e-6]
        ++ [{Tau, normal, min(Cap, Dv)} || {Tau, Dv, normal} <- Cross].

plan(N, Rel, M, P) when is_map(P) -> plan(N, Rel, M, 0.0, P).

mod2pi(X) ->
    P = 2 * math:pi(),
    Y = math:fmod(X, P),
    case Y < 0 of true -> Y + P; false -> Y end.

%% -- reconfiguration and a new reference -----------------------------------------

%% The members' targets relative to another member, NewChief, which becomes the
%% reference: in the linear relative motion the difference of two projected
%% circular orbits is again one (yc' = yc - yc_new, rho' e^i alpha' = rho e^i alpha -
%% rho_new e^i alpha_new), so the formation keeps its shape and needs no burn for it.
%% The old reference is not among the members (it is lost).
rereference(Members, NewChief) ->
    [#{yc := Yn, rho := Rn, alpha := An} = Nm] = [M || #{sat := S} = M <- Members, S =:= NewChief],
    {Rzn, Bn} = {maps:get(rho_z, Nm, Rn), maps:get(beta, Nm, An)},
    Diff = fun(R1, A1, R2, A2) ->
               Cx = R1 * math:cos(A1) - R2 * math:cos(A2),
               Cy = R1 * math:sin(A1) - R2 * math:sin(A2),
               {math:sqrt(Cx * Cx + Cy * Cy), math:atan2(Cy, Cx)}
           end,
    [begin
         {R1, A1} = Diff(R, A, Rn, An),
         {Rz1, B1} = Diff(maps:get(rho_z, M, R), maps:get(beta, M, A), Rzn, Bn),
         M#{yc := Y - Yn, rho := R1, alpha := A1, rho_z => Rz1, beta => B1}
     end || #{sat := S, yc := Y, rho := R, alpha := A} = M <- Members, S =/= NewChief].

%% Targets on the way from From to To (the same satellites), S from 0 to 1: the
%% along-track places and the ellipses' sizes change gradually; the phases are To's.
interpolate(From, To, S0) ->
    S = max(0.0, min(1.0, S0)),
    [begin
         #{yc := Y0, rho := R0} = F = hd([F0 || #{sat := I} = F0 <- From, I =:= Id]),
         Z0 = maps:get(rho_z, F, R0), Z1 = maps:get(rho_z, T, R1),
         T#{yc := Y0 + (Y1 - Y0) * S, rho := R0 + (R1 - R0) * S, rho_z => Z0 + (Z1 - Z0) * S}
     end || #{sat := Id, yc := Y1, rho := R1} = T <- To].

%% The least distance between any two of the targets (the reference included, at
%% the origin) over one orbit: each pair sampled every 1/72 of it and every local
%% minimum refined (golden section within a sample on each side), so a closer
%% approach between samples is not missed.
min_separation(N, Members, _) ->
    Period = 2 * math:pi() / N,
    Pos = fun(M, T) -> element(1, target(N, M, T)) end,
    Tracks = [fun(_) -> {0.0, 0.0, 0.0} end | [fun(T) -> Pos(M, T) end || M <- Members]],
    pairs_min(Tracks, 0.0, Period, Period / 72).

%% the same, with the two that come closest: {Min_m, {A, B}}, a member's id (its `sat`)
%% or `reference`
min_separation_pair(N, Members) ->
    Period = 2 * math:pi() / N,
    Pos = fun(M, T) -> element(1, target(N, M, T)) end,
    Named = [{reference, fun(_) -> {0.0, 0.0, 0.0} end} | [{maps:get(sat, M, I), fun(T) -> Pos(M, T) end}
                                                          || {I, M} <- lists:enumerate(Members)]],
    lists:min([{pair_min(Fa, Fb, 0.0, Period, Period / 72), {A, B}}
               || {I, {A, Fa}} <- lists:enumerate(Named), {J, {B, Fb}} <- lists:enumerate(Named), I < J]).

%% Where the members will be over the next Horizon seconds, from their relative
%% states now ([{Id, Rel}], Clohessy-Wiltshire) and the burns planned for them
%% ([{Id, [{Tau_s, Dv_rtn}]}], impulses), the reference at the origin: the least
%% distance between any two, refined as in min_separation/3, and the pair.
%% -> {Min_m, {IdA, IdB}}
predicted_separation(N, Rels, Planned, Horizon) -> predicted_separation(N, Rels, Planned, Horizon, all).

%% Only the pairs with at least one of Only (a list of ids) in them: a new burn changes
%% nothing between two others.
predicted_separation(N, Rels, Planned, Horizon, Only) ->
    Track = fun(Id, Rel) ->
                Imp = proplists:get_value(Id, Planned, []),
                fun(T) ->
                    P0 = element(1, swarm_relative:hcw(N, Rel, T)),
                    lists:foldl(fun({Tb, Dv}, Acc) when Tb < T ->
                                        swarm_orbit:add(Acc, element(1, swarm_relative:hcw(N, {{0.0, 0.0, 0.0}, Dv}, T - Tb)));
                                   (_, Acc) -> Acc
                                end, P0, Imp)
                end
            end,
    Named = [{reference, fun(_) -> {0.0, 0.0, 0.0} end} | [{Id, Track(Id, Rel)} || {Id, Rel} <- Rels]],
    Step = 2 * math:pi() / N / 72,
    In = fun(X) -> Only =:= all orelse lists:member(X, Only) end,
    lists:min([{infinity, none} | [{pair_min(Fa, Fb, 0.0, Horizon, Step), {A, B}}
                                    || {I, {A, Fa}} <- lists:enumerate(Named), {J, {B, Fb}} <- lists:enumerate(Named), I < J,
                                       In(A) orelse In(B)]]).

pairs_min(Tracks, From, To, Step) ->
    lists:min([pair_min(Fa, Fb, From, To, Step)
               || {I, Fa} <- lists:enumerate(Tracks), {J, Fb} <- lists:enumerate(Tracks), I < J]).

%% the least distance of two tracks over [From, To]: samples every Step, each local
%% minimum refined by golden-section search within a step on each side
pair_min(Fa, Fb, From, To, Step) ->
    D = fun(T) -> swarm_orbit:norm(swarm_orbit:sub(Fa(T), Fb(T))) end,
    K = max(2, ceil((To - From) / Step)),
    Ts = [From + (To - From) * I / K || I <- lists:seq(0, K)],
    Ds = [D(T) || T <- Ts],
    S = lists:zip(Ts, Ds),
    H = (To - From) / K,
    Minima = [T || {{_, D0}, {T, D1}, {_, D2}} <- lists:zip3(S, tl(S) ++ [lists:last(S)], tl(tl(S)) ++ [lists:last(S), lists:last(S)]),
                   D1 =< D0, D1 =< D2],
    lists:min(Ds ++ [golden(D, max(From, T - H), min(To, T + H), 40) || T <- Minima]).

golden(F, A, B, 0) -> F((A + B) / 2);
golden(F, A, B, K) ->
    Phi = 0.6180339887498949,
    C = B - Phi * (B - A), E = A + Phi * (B - A),
    case F(C) < F(E) of
        true -> golden(F, A, E, K - 1);
        false -> golden(F, C, B, K - 1)
    end.

