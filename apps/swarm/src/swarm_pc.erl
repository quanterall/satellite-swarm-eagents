%% swarm_pc.erl
%% Collision probability of a close approach (Phase 3, CON-*), pure.
%%
%% At the time of closest approach the two bodies' relative motion is nearly a
%% straight line, so the probability that they come within the combined hard-body
%% radius R is the integral of the relative position's distribution over a disc of
%% radius R in the encounter plane (the plane normal to the relative velocity):
%%   the miss vector m and the combined position covariance C (the two bodies'
%%   covariances added) are projected onto that plane: m2 (2), C2 (2x2);
%%   Pc = integral over the disc of N(x; m2, C2).
%% With R much smaller than the uncertainty (10 m against tens to hundreds of metres)
%% the density is nearly constant over the disc:
%%   Pc ~ pi R^2 N(0; m2, C2) = R^2 / (2 sqrt(det C2)) exp(-1/2 m2' C2^-1 m2)
%% (the small-object approximation; with R comparable to the uncertainty it
%% overstates). Covariances are 3x3 lists of rows, metres squared.
-module(swarm_pc).

-export([pc/5, plane/4, required_miss/3, cov_rtn/2, add/2, zero/0]).

zero() -> [[0.0, 0.0, 0.0], [0.0, 0.0, 0.0], [0.0, 0.0, 0.0]].

add(A, B) -> [[X + Y || {X, Y} <- lists:zip(Ra, Rb)] || {Ra, Rb} <- lists:zip(A, B)].

%% A diagonal covariance in a body's radial / along-track / normal frame ({Sr, St, Sn},
%% 1-sigma metres), in the inertial frame: sum of s_i^2 u_i u_i'
cov_rtn({R, V}, {Sr, St, Sn}) ->
    {Ur, Ut, Un} = swarm_relative:frame(R, V),
    lists:foldl(fun({S, U}, Acc) -> add(Acc, outer(S * S, U)) end, zero(), [{Sr, Ur}, {St, Ut}, {Sn, Un}]).

outer(K, {A, B, C}) -> [[K * A * A, K * A * B, K * A * C], [K * B * A, K * B * B, K * B * C], [K * C * A, K * C * B, K * C * C]].

%% the encounter plane at the closest approach: {M2, C2}, the miss and the covariance
%% in it, from the two states at that time and the combined covariance
plane({Ra, Va}, {Rb, Vb}, Cov, _) ->
    Miss = swarm_orbit:sub(Rb, Ra),
    U = swarm_orbit:unit(swarm_orbit:sub(Vb, Va)),
    Perp = swarm_orbit:sub(Miss, swarm_orbit:scale(swarm_orbit:dot(Miss, U), U)),
    E1 = case swarm_orbit:norm(Perp) > 1.0e-9 of
             true -> swarm_orbit:unit(Perp);
             false -> swarm_orbit:unit(swarm_orbit:cross(U, case abs(element(3, U)) < 0.9 of
                                                                true -> {0.0, 0.0, 1.0};
                                                                false -> {1.0, 0.0, 0.0} end))
         end,
    E2 = swarm_orbit:cross(U, E1),
    Q = fun(A, B) -> swarm_orbit:dot(A, mul(Cov, B)) end,
    {{swarm_orbit:dot(Miss, E1), swarm_orbit:dot(Miss, E2)}, {{Q(E1, E1), Q(E1, E2)}, {Q(E2, E1), Q(E2, E2)}}}.

mul(M, {X, Y, Z}) -> list_to_tuple([A * X + B * Y + C * Z || [A, B, C] <- M]).

%% the probability, from the two states at the closest approach, the combined
%% covariance and the hard-body radius
pc(A, B, Cov, Hbr, _) ->
    {{M1, M2}, {{A11, A12}, {_, A22}}} = plane(A, B, Cov, x),
    Det = A11 * A22 - A12 * A12,
    case Det =< 1.0e-12 of
        true -> case swarm_orbit:norm(swarm_orbit:sub(element(1, B), element(1, A))) < Hbr of true -> 1.0; false -> 0.0 end;
        false ->
            Q = (A22 * M1 * M1 - 2 * A12 * M1 * M2 + A11 * M2 * M2) / Det,
            min(1.0, Hbr * Hbr / (2 * math:sqrt(Det)) * math:exp(-Q / 2))
    end.

%% the least miss for which the probability is at most Thr whatever the miss's
%% direction in the plane (the worst direction is along the covariance's major axis):
%% d = s1 sqrt(2 ln(R^2 / (2 s1 s2 Thr)))
required_miss({{A11, A12}, {_, A22}}, Hbr, Thr) ->
    Tr = A11 + A22, Det = A11 * A22 - A12 * A12,
    L1 = Tr / 2 + math:sqrt(max(0.0, Tr * Tr / 4 - Det)),
    L2 = max(1.0e-12, Tr / 2 - math:sqrt(max(0.0, Tr * Tr / 4 - Det))),
    Arg = Hbr * Hbr / (2 * math:sqrt(L1 * L2) * Thr),
    case Arg =< 1.0 of
        true -> 0.0;
        false -> math:sqrt(L1) * math:sqrt(2 * math:log(Arg))
    end.
