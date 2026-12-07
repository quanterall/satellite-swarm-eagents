%% swarm_relative.erl
%% Relative motion: where a satellite (the deputy) is and how it moves as seen
%% from a reference satellite (the chief), in the chief's rotating RTN frame.
%% Pure and deterministic; for formations (swarm_formation).
%%
%% The RTN frame of the chief {Rc, Vc}:
%%   R  radial (from the Earth's centre through the chief)
%%   T  along-track (completes the right-handed frame, roughly along the velocity)
%%   N  orbit normal (Rc x Vc)
%% It turns with the chief at w = |Rc x Vc| / |Rc|^2 about N, so a relative
%% velocity in the frame is the inertial one minus w x rho.
%%
%% For a near-circular chief and separations small against its radius, the
%% relative motion is the Clohessy-Wiltshire (Hill) solution, with mean motion
%% n = sqrt(mu / a^3):
%%   x(t) radial, y(t) along-track, z(t) cross-track (hcw/3).
%% Its two "centres" tell whether a deputy keeps its place:
%%   x_c = 4x + 2 ydot / n      the radial offset of its mean orbit: it drifts
%%                              along-track at -3/2 n x_c (x_c = 0: it stays)
%%   y_c = y - 2 xdot / n       where along-track its motion is centred
%% A natural formation (no thrust to keep it): x_c = 0, each deputy on a
%% projected circular orbit (pco/5) around its along-track place y_c: an
%% ellipse of half-size rho/2 radially and rho along-track, and rho
%% cross-track: seen along R its path is a circle of radius rho.
-module(swarm_relative).

-export([frame/2, to_rtn/2, from_rtn/3, rate/2, mean_motion/1, hcw/3, pco/5, centres/2]).
-export([to_curv/2, from_curv/3, curv_position/2]).

curv_position(Chief, Dep) -> curv_pos(Chief, Dep).

%% {Ur, Ut, Un}, the unit vectors of the chief's RTN frame
frame(Rc, Vc) ->
    Ur = swarm_orbit:unit(Rc),
    Un = swarm_orbit:unit(swarm_orbit:cross(Rc, Vc)),
    {Ur, swarm_orbit:cross(Un, Ur), Un}.

%% the frame's rate of turn about N, rad/s
rate(Rc, Vc) ->
    R = swarm_orbit:norm(Rc),
    swarm_orbit:norm(swarm_orbit:cross(Rc, Vc)) / (R * R).

%% the mean motion of the chief's orbit, rad/s
mean_motion({Rc, Vc}) ->
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(Rc, Vc)),
    math:sqrt(swarm_orbit:mu() / (A * A * A)).

%% The deputy relative to the chief: {Rho, RhoDot}, both {x, y, z} in RTN (m, m/s),
%% the velocity as seen in the rotating frame.
to_rtn({Rc, Vc}, {Rd, Vd}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    W = rate(Rc, Vc),
    Dr = swarm_orbit:sub(Rd, Rc),
    Dv = swarm_orbit:sub(Vd, Vc),
    {X, Y, Z} = {swarm_orbit:dot(Dr, Ur), swarm_orbit:dot(Dr, Ut), swarm_orbit:dot(Dr, Un)},
    {Vx, Vy, Vz} = {swarm_orbit:dot(Dv, Ur), swarm_orbit:dot(Dv, Ut), swarm_orbit:dot(Dv, Un)},
    {{X, Y, Z}, {Vx + W * Y, Vy - W * X, Vz}}.

%% The deputy's inertial state from its relative one (the inverse of to_rtn/2).
from_rtn({Rc, Vc}, {X, Y, Z}, {Xd, Yd, Zd}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    W = rate(Rc, Vc),
    Comb = fun(A, B, C) -> swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(A, Ur), swarm_orbit:scale(B, Ut)),
                                           swarm_orbit:scale(C, Un)) end,
    {swarm_orbit:add(Rc, Comb(X, Y, Z)), swarm_orbit:add(Vc, Comb(Xd - W * Y, Yd + W * X, Zd))}.

%% Clohessy-Wiltshire: the relative state T seconds after {Rho0, RhoDot0}.
hcw(N, {{X0, Y0, Z0}, {Xd0, Yd0, Zd0}}, T) ->
    S = math:sin(N * T), C = math:cos(N * T),
    X = (4 - 3 * C) * X0 + S / N * Xd0 + 2 / N * (1 - C) * Yd0,
    Y = 6 * (S - N * T) * X0 + Y0 - 2 / N * (1 - C) * Xd0 + (4 * S - 3 * N * T) / N * Yd0,
    Z = C * Z0 + S / N * Zd0,
    Xd = 3 * N * S * X0 + C * Xd0 + 2 * S * Yd0,
    Yd = 6 * N * (C - 1) * X0 - 2 * S * Xd0 + (4 * C - 3) * Yd0,
    Zd = -N * S * Z0 + C * Zd0,
    {{X, Y, Z}, {Xd, Yd, Zd}}.

%% A projected circular orbit: along-track place Yc, radius Rho, phase Alpha;
%% its relative state at time T (seconds, phase 0 at T = 0).
pco(N, Yc, Rho, Alpha, T) ->
    Th = N * T + Alpha,
    C = math:cos(Th), S = math:sin(Th),
    {{Rho / 2 * C, Yc - Rho * S, Rho * C}, {-Rho / 2 * N * S, -Rho * N * C, -Rho * N * S}}.

%% {x_c, y_c}: the radial offset of the deputy's mean orbit (its drift) and the
%% along-track centre of its motion
centres(N, {{X, Y, _}, {Xd, Yd, _}}) ->
    {4 * X + 2 * Yd / N, Y - 2 * Xd / N}.

%% -- curvilinear coordinates ------------------------------------------------------
%%
%% For separations of kilometres along the track the straight RTN axes mislead: a
%% satellite 3.2 km behind on the very same orbit lies y^2/2r ~ 0.7 m "above" the
%% chief's tangent, which reads as a radial offset of its mean orbit (x_c ~ 3 m, a
%% drift of ~27 m an orbit that is not there). Curvilinear coordinates follow the
%% orbit instead:
%%   x  the difference of the two radii
%%   y  the arc along the chief's orbit, to the deputy projected on its plane
%%   z  the arc out of the plane
%% the velocities by differencing the exact two-body motion over +-H seconds. The
%% Clohessy-Wiltshire equations hold in them for larger along-track separations.
-define(H, 0.5).

to_curv(Chief, Dep) ->
    P0 = curv_pos(Chief, Dep),
    Pp = curv_pos(prop(Chief, ?H), prop(Dep, ?H)),
    Pm = curv_pos(prop(Chief, -?H), prop(Dep, -?H)),
    {P0, swarm_orbit:scale(1 / (2 * ?H), swarm_orbit:sub(Pp, Pm))}.

curv_pos({Rc, Vc}, {Rd, _}) ->
    {Ur, Ut, Un} = frame(Rc, Vc),
    Rcn = swarm_orbit:norm(Rc), Rdn = swarm_orbit:norm(Rd),
    Phi = math:atan2(swarm_orbit:dot(Rd, Ut), swarm_orbit:dot(Rd, Ur)),
    Beta = math:asin(max(-1.0, min(1.0, swarm_orbit:dot(Rd, Un) / Rdn))),
    {Rdn - Rcn, Rcn * Phi, Rcn * Beta}.

prop({R, V}, T) -> {ok, R1, V1, _} = swarm_orbit:propagate(R, V, T), {R1, V1}.

%% The deputy's inertial state from curvilinear coordinates: the point of the
%% chief's orbit y metres along it (the chief's motion shifted by y / v), with the
%% radial and cross-track offsets and the relative velocity in that point's frame.
from_curv({Rc, Vc} = Chief, {X, Y, Z}, {Xd, Yd, Zd}) ->
    V = swarm_orbit:norm(Vc),
    Here = prop(Chief, Y / V),
    _ = Rc,
    from_rtn(Here, {X, 0.0, Z}, {Xd, Yd, Zd}).
