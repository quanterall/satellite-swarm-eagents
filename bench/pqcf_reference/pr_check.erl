%% pr_check.erl: the engine's orbital physics against an independent reference, PQCF's
%% Taylor-series integrator in arbitrary precision (pq_jet, github.com/quanterall/pqcf;
%% pure Erlang, used here from a PQCF checkout, not a dependency of the engine). A
%% regression gate: every check has a limit, and the run fails (exit 2) when one is
%% exceeded.
%%
%% The engine's model checked is the current one (swarm_perturb: the full J2 force and
%% drag, fourth-order kick-drift-kick splitting around the exact Kepler motion; burns
%% by swarm_physics). One simulated day unless stated, positions compared:
%%   PQCF-001  two-body, an orbit matrix (400, 600, 1,200 km; inclinations 0, 0.9 rad,
%%             polar, retrograde 2.6 rad), the engine in 30 s steps as the satellites take them
%%   PQCF-002  the full J2 force, the same matrix
%%   PQCF-003  a formation member's position relative to its reference (1 km apart), J2
%%   PQCF-004  convergence: the engine in 10, 30, 60 and 300 s steps, J2, 600 km
%%   PQCF-005  J2's energy (kinetic plus the potential with J2) kept by the engine
%%   PQCF-006  J2 and drag across the density table's bands: an orbit from 380 to 620 km
%%             (crossing the bands' edges at 400, 450, 500 and 600 km twice an orbit), and
%%             circular orbits on two edges (450 and 500 km). The reference switches band
%%             where the orbit crosses an edge: 60 s segments, and a segment that ends in
%%             another band is cut at the crossing, found by bisection to a millisecond
%%             (with fixed segments in the band of their start, the reference itself moved
%%             by 36 cm at 60 s and 5 cm between 20 and 10 s)
%%   PQCF-007  J2 and drag, 470 km (one band of the density table, its exponential
%%             integrated by the reference too), 30 s and 300 s steps (the fourth-order
%%             splitting has a negative middle step, which drag, dissipative, could mind)
%%   PQCF-009  J2, J3 and J4 about a tilted pole (the Earth's pole of 2027-01-01, 0.15 degrees
%%             from the J2000 axis): the engine's zonal model, the same orbit matrix
%%   PQCF-008  a burn under J2: 600 s prograde at 0.05 N, Isp 1500 s, 800 kg, then coasting
%%             to a day; the engine's swarm_physics (thrust by RK4, J2 by the splitting)
%%             against the reference integrating gravity, J2 and thrust together (the mass
%%             falling as the propellant burns)
%% (History, not what is checked: the engine's first J2 model, which applied only J2's secular
%% rates and was replaced on 7 December 2026, was 820 km off after a day here;
%% docs/results/verification-pqcf.md.)
-module(pr_check).
-export([main/1]).

-define(MU, 3.986004418e14).
-define(RE, 6378137.0).
-define(J2, 1.08262668e-3).
-define(DAY, 86400.0).
-define(NS, 1000000000).

%% the limits (engineering thresholds with a margin over what is measured, not
%% physical accuracy guarantees)
limits() ->
    #{'PQCF-001' => 1.0e-4,          %% measured: 52 µm at worst
      'PQCF-002' => 0.25,            %% 10.8 cm at worst (400 km, polar)
      'PQCF-003' => 1.0e-3,          %% 0.046 mm
      'PQCF-004' => 0.25,            %% 5.9 cm at 30 s and longer steps (substeps of at most 30 s)
      'PQCF-005' => 1.0e-9,          %% 9e-11 at worst
      'PQCF-009' => 0.25,            %% 11.0 cm at worst
      'PQCF-006' => 0.25,            %% 11.9 cm (380-620 km), 7.3 cm on an edge
      'PQCF-007' => 0.25,            %% 6.9 cm at 30 s
      'PQCF-008' => 0.05}.           %% 8 mm after a day

main([Out]) ->
    Checks = [pqcf001(), pqcf002(), pqcf003(), pqcf004(), pqcf005(), pqcf006(), pqcf007(), pqcf008(), pqcf009()],
    L = limits(),
    Judged = [C#{limit => maps:get(Id, L), result => case V =< maps:get(Id, L) of true -> pass; false -> fail end}
              || #{id := Id, worst := V} = C <- Checks],
    Result = case lists:all(fun(#{result := R}) -> R =:= pass end, Judged) of true -> pass; false -> fail end,
    Report = #{digits => 20, day_s => ?DAY, result => Result, checks => Judged},
    ok = file:write_file(Out, json:encode(Report)),
    [io:format("~p  ~p  worst ~p (limit ~p)  ~ts~n", [Id, R, W, Lim, D])
     || #{id := Id, result := R, worst := W, limit := Lim, what := D} <- Judged],
    io:format("pqcf reference: ~s~n", [Result]),
    case Result of pass -> ok; fail -> halt(2) end.

%% -- the reference ---------------------------------------------------------------------

r2() -> {add, [{mul, [{sym, x}, {sym, x}]}, {mul, [{sym, y}, {sym, y}]}, {mul, [{sym, z}, {sym, z}]}]}.
v2() -> {add, [{mul, [{sym, vx}, {sym, vx}]}, {mul, [{sym, vy}, {sym, vy}]}, {mul, [{sym, vz}, {sym, vz}]}]}.

%% the accelerations, by component: [Ax, Ay, Az], each a list of terms to add
gravity() ->
    R3 = {pow, r2(), {rat, -3, 2}},
    [[{mul, [-?MU, {sym, C}, R3]}] || C <- [x, y, z]].

%% J2: -mu r / r^3 * 3/2 J2 (Re/r)^2 * (x (1 - 5 z^2/r^2), y (..), z (3 - 5 z^2/r^2))
j2() ->
    R3 = {pow, r2(), {rat, -3, 2}},
    K = 1.5 * ?J2 * ?RE * ?RE,
    Inv2 = {pow, r2(), -1},
    Z2r2 = {mul, [{sym, z}, {sym, z}, Inv2]},
    Fxy = {mul, [K, Inv2, {add, [1, {mul, [-5, Z2r2]}]}]},
    Fz = {mul, [K, Inv2, {add, [3, {mul, [-5, Z2r2]}]}]},
    [[{mul, [-?MU, {sym, x}, R3, Fxy]}], [{mul, [-?MU, {sym, y}, R3, Fxy]}], [{mul, [-?MU, {sym, z}, R3, Fz]}]].

%% J2, J3, J4 about the unit axis K, as the engine's zonal_accel/2: for each degree n,
%%   a = -mu J_n Re^n r^-(n+2) (-(n+1) P_n(u) r^ + P_n'(u) (K - u r^)),  u = r.K / r
zonal({Kx, Ky, Kz}) ->
    Rinv = {pow, r2(), {rat, -1, 2}},
    U = {mul, [{add, [{mul, [Kx, {sym, x}]}, {mul, [Ky, {sym, y}]}, {mul, [Kz, {sym, z}]}]}, Rinv]},
    U2 = {mul, [U, U]}, U3 = {mul, [U, U, U]}, U4 = {mul, [U, U, U, U]},
    Terms = [{2, 1.08262668e-3, {add, [{mul, [1.5, U2]}, -0.5]}, {mul, [3, U]}},
             {3, -2.53265649e-6, {add, [{mul, [2.5, U3]}, {mul, [-1.5, U]}]}, {add, [{mul, [7.5, U2]}, -1.5]}},
             {4, -1.61962159e-6, {add, [{mul, [4.375, U4]}, {mul, [-3.75, U2]}, 0.375]}, {add, [{mul, [17.5, U3]}, {mul, [-7.5, U]}]}}],
    [[{mul, [-?MU * Jn * math:pow(?RE, N), {pow, r2(), {rat, -(N + 2), 2}},
             {add, [{mul, [-(N + 1), P, {sym, C}, Rinv]}, {mul, [Dp, {add, [Kc, {mul, [-1, U, {sym, C}, Rinv]}]}]}]}]}
      || {N, Jn, P, Dp} <- Terms]
     || {C, Kc} <- [{x, Kx}, {y, Ky}, {z, Kz}]].

%% drag, as the engine models it: -1/2 rho |v| v B, rho = Rho0 exp(-(h - H0)/Hs), h in km
drag(B, {H0, Rho0, Hs}) ->
    Hkm = {mul, [1.0e-3, {add, [{pow, r2(), {rat, 1, 2}}, -?RE]}]},
    Rho = {mul, [Rho0, {exp, {mul, [-1.0 / Hs, {add, [Hkm, -float(H0)]}]}}]},
    V = {pow, v2(), {rat, 1, 2}},
    [[{mul, [-0.5 * B, Rho, V, {sym, C}]}] || C <- [vx, vy, vz]].

%% thrust T along the velocity, the mass m0 - mdot t (t: the integration's own time)
thrust(T, M0, Mdot) ->
    Inv = {pow, {add, [M0, {mul, [-Mdot, {sym, t}]}]}, -1},
    Vinv = {pow, v2(), {rat, -1, 2}},
    [[{mul, [T, Inv, Vinv, {sym, C}]}] || C <- [vx, vy, vz]].

rhs(Forces) ->
    Acc = lists:foldl(fun(F, Acc0) -> [A ++ B || {A, B} <- lists:zip(Acc0, F)] end, [[], [], []], Forces),
    [{sym, vx}, {sym, vy}, {sym, vz} | [{add, Terms} || Terms <- Acc]].

%% the state after integrating Forces from T0 to T1 (seconds)
reference(Forces, {{X, Y, Z}, {U, V, W}}, T0, T1) ->
    {ok, Ys} = pq_jet:integrate(rhs(Forces), t, [x, y, z, vx, vy, vz], T0, [X, Y, Z, U, V, W], T1, #{digits => 20}),
    [A, B, C, D, E, F] = [pq_mp:to_float(Q) || Q <- Ys],
    {{A, B, C}, {D, E, F}}.

%% -- the engine's ----------------------------------------------------------------------

engine(Mode, Id, {R, V}, T, Step) ->
    lists:foldl(fun(_, {R0, V0}) ->
                    {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, Step),
                    swarm_perturb:perturb(Mode, Id, {R0, V0}, {R1, V1}, Step)
                end, {R, V}, lists:seq(1, round(T / Step))).

dist({A, _}, {B, _}) -> swarm_orbit:norm(swarm_orbit:sub(A, B)).

matrix() ->
    [{Alt, Inc, swarm_orbit:circular(Alt * 1000.0, Inc, 0.3, 0.0)}
     || Alt <- [400, 600, 1200], Inc <- [0.0, 0.9, math:pi() / 2, 2.6]].

check(Id, What, Rows, Key) ->
    #{id => Id, what => What, worst => lists:max([maps:get(Key, R) || R <- Rows]), rows => Rows}.

%% -- the checks --------------------------------------------------------------------------

pqcf001() ->
    Rows = [#{alt_km => A, inc_rad => I, error_m => dist(engine(none, null, S, ?DAY, 30.0), reference([gravity()], S, 0, ?DAY))}
            || {A, I, S} <- matrix()],
    check('PQCF-001', <<"two-body, 12 orbits, 30 s steps, a day">>, Rows, error_m).

pqcf002() ->
    Rows = [#{alt_km => A, inc_rad => I, error_m => dist(engine(j2, null, S, ?DAY, 30.0), reference([gravity(), j2()], S, 0, ?DAY))}
            || {A, I, S} <- matrix()],
    check('PQCF-002', <<"full J2, 12 orbits, 30 s steps, a day">>, Rows, error_m).

pqcf003() ->
    {Rc, Vc} = Chief = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    N = swarm_perturb:u_rate(j2, Chief),
    M = #{yc => -1000.0, rho => 200.0, alpha => 0.7, beta => 0.7 + math:pi() / 2},
    {Rho, RhoD} = swarm_formation:target(N, M, 0.0),
    Dep = swarm_relative:from_curv({Rc, Vc}, Rho, RhoD),
    F = [gravity(), j2()],
    Pr = swarm_relative:curv_position(reference(F, Chief, 0, ?DAY), reference(F, Dep, 0, ?DAY)),
    Pe = swarm_relative:curv_position(engine(j2, null, Chief, ?DAY, 30.0), engine(j2, null, Dep, ?DAY, 30.0)),
    check('PQCF-003', <<"a formation member's relative position, J2, 1 km, a day">>,
          [#{error_m => swarm_orbit:norm(swarm_orbit:sub(Pe, Pr))}], error_m).

pqcf004() ->
    S = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    Ref = reference([gravity(), j2()], S, 0, ?DAY),
    Rows = [#{step_s => St, error_m => dist(engine(j2, null, S, ?DAY, St), Ref)} || St <- [10.0, 30.0, 60.0, 300.0]],
    check('PQCF-004', <<"convergence: J2, 600 km, 10 / 30 / 60 / 300 s steps, a day">>, Rows, error_m).

%% J2's energy: v^2/2 - mu/r + mu J2 Re^2 / (2 r^3) (3 z^2/r^2 - 1), kept by the engine
pqcf005() ->
    E = fun({{_, _, Z} = R, V}) ->
            Rn = swarm_orbit:norm(R),
            swarm_orbit:dot(V, V) / 2 - ?MU / Rn + ?MU * ?J2 * ?RE * ?RE / (2 * Rn * Rn * Rn) * (3 * Z * Z / (Rn * Rn) - 1)
        end,
    Rows = [#{alt_km => A, inc_rad => I, relative_drift => abs((E(engine(j2, null, S, ?DAY, 30.0)) - E(S)) / E(S))}
            || {A, I, S} <- matrix()],
    check('PQCF-005', <<"J2's energy kept, relative drift over a day, 12 orbits">>, Rows, relative_drift).

pqcf006() ->
    Re = swarm_orbit:earth_radius(), Mu = swarm_orbit:mu(),
    %% perigee 380 km, apogee 620 km, at the perigee on the equator's node, 0.9 rad
    Rp = Re + 380.0e3, A = Re + 500.0e3,
    Vp = math:sqrt(Mu * (2 / Rp - 1 / A)),
    I = 0.9,
    Ecc = {{Rp, 0.0, 0.0}, {0.0, Vp * math:cos(I), Vp * math:sin(I)}},
    Orbits = [{<<"380-620 km">>, Ecc},
              {<<"450 km, on an edge">>, swarm_orbit:circular(450000.0, 0.9, 0.3, 0.0)},
              {<<"500 km, on an edge">>, swarm_orbit:circular(500000.0, 0.9, 0.3, 0.0)}],
    B = swarm_perturb:ballistic(null),
    Rows = [#{orbit => Name, error_m => dist(engine(j2_drag, null, S, ?DAY, 30.0), banded(B, S, ?DAY, 60.0))}
            || {Name, S} <- Orbits],
    check('PQCF-006', <<"J2 and drag across the density bands (380-620 km; 450, 500 km), a day">>, Rows, error_m).

%% the reference with drag in the band the orbit is in, switching where it crosses an edge
banded(B, S0, T, Seg) -> banded(B, S0, 0.0, T, Seg).

banded(_, S, T0, T, _) when T0 >= T - 1.0e-9 -> S;
banded(B, S, T0, T, Seg) ->
    Band = density_band(alt_km(S)),
    T1 = min(T, T0 + Seg),
    Fly = fun(Tx) -> reference([gravity(), j2(), drag(B, Band)], S, T0, Tx) end,
    S1 = Fly(T1),
    case density_band(alt_km(S1)) of
        Band -> banded(B, S1, T1, T, Seg);
        _ ->
            Tc = crossing(Fly, Band, T0, T1, 16),
            banded(B, Fly(Tc), Tc, T, Seg)
    end.

%% the time in (Lo, Hi] the orbit leaves Band, to (Hi - Lo) / 2^K (60 s / 65,536: 1 ms)
crossing(_, _, _, Hi, 0) -> Hi;
crossing(Fly, Band, Lo, Hi, K) ->
    Mid = (Lo + Hi) / 2,
    case density_band(alt_km(Fly(Mid))) of
        Band -> crossing(Fly, Band, Mid, Hi, K - 1);
        _ -> crossing(Fly, Band, Lo, Mid, K - 1)
    end.

alt_km({R, _}) -> (swarm_orbit:norm(R) - swarm_orbit:earth_radius()) / 1000.

%% the band of the density table (swarm_perturb:density/1) an altitude is in, km
density_band(H) ->
    Bands = [{1000, 3.019e-15, 268.00}, {900, 5.245e-15, 181.05}, {800, 1.170e-14, 124.64},
             {700, 3.614e-14, 88.667}, {600, 1.454e-13, 71.835}, {500, 6.967e-13, 63.822},
             {450, 1.585e-12, 60.828}, {400, 3.725e-12, 58.515}, {350, 9.518e-12, 53.298},
             {300, 2.418e-11, 53.628}],
    case [X || {H0, _, _} = X <- Bands, H >= H0] of
        [X | _] -> X;
        [] -> lists:last(Bands)
    end.

pqcf009() ->
    Secs = calendar:datetime_to_gregorian_seconds({{2027, 1, 1}, {0, 0, 0}})
           - calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}),
    K = swarm_perturb:pole_of(float(Secs)),
    swarm_perturb:set_epoch(float(Secs)),
    Rows = [#{alt_km => A, inc_rad => I, error_m => dist(engine(zonal, null, S, ?DAY, 30.0), reference([gravity(), zonal(K)], S, 0, ?DAY))}
            || {A, I, S} <- matrix()],
    persistent_term:erase({swarm_perturb, pole}),
    check('PQCF-009', <<"J2, J3, J4 about the pole of 2027-01-01, 12 orbits, 30 s steps, a day">>, Rows, error_m).

pqcf007() ->
    S = swarm_orbit:circular(470000.0, 0.9, 0.3, 0.0),
    B = swarm_perturb:ballistic(null),
    %% the density table's band from 450 km (the orbit stays in it over the day)
    Ref = reference([gravity(), j2(), drag(B, {450, 1.585e-12, 60.828})], S, 0, ?DAY),
    Rows = [#{step_s => St, error_m => dist(engine(j2_drag, null, S, ?DAY, St), Ref)} || St <- [30.0, 300.0]],
    check('PQCF-007', <<"J2 and drag, 470 km, 30 / 300 s steps, a day">>, Rows, error_m).

pqcf008() ->
    application:set_env(swarm, perturbations, j2),
    S = {R, V} = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    {T, Isp, M0, Dur} = {0.05, 1500.0, 800.0, 600.0},
    Mdot = T / (Isp * 9.80665),
    Burn = #{start_ns => 0, end_ns => round(Dur * ?NS), thrust_n => T, isp_s => Isp, direction => prograde},
    %% the engine: swarm_physics in 30 s steps as a satellite takes them
    Eng = fun(Until) ->
              St = lists:foldl(
                  fun(K, St0) ->
                      #{status := ok, state := St1} =
                          swarm_physics:advance(#{sat_id => null, state_version => 1, from_ns => (K - 1) * 30 * ?NS,
                                                  to_ns => K * 30 * ?NS, state => St0, burn => Burn}),
                      maps:merge(St0, St1)
                  end, #{pos_m => R, vel_mps => V, mass_kg => M0, propellant_kg => 40.0},
                  lists:seq(1, round(Until / 30))),
              {maps:get(pos_m, St), maps:get(vel_mps, St)}
          end,
    AfterBurn = reference([gravity(), j2(), thrust(T, M0, Mdot)], S, 0, Dur),
    RefDay = reference([gravity(), j2()], AfterBurn, Dur, ?DAY),
    Rows = [#{at_s => Dur, error_m => dist(Eng(Dur), AfterBurn)}, #{at_s => ?DAY, error_m => dist(Eng(?DAY), RefDay)}],
    application:unset_env(swarm, perturbations),
    check('PQCF-008', <<"a 600 s burn under J2, then coasting: after the burn and after a day">>, Rows, error_m).
