%% m1_points.erl: reference points of the project's M1 math (vectors, two-body motion, the zonal terms, the
%% integrators), for PQCF to check its replacements against before the swap. Every value in Erlang's shortest
%% round-trip form (~w). tools/inventory/m1_points.sh writes docs/requests/PQCF-M1-reference-points.md.
-module(m1_points).
-export([main/0]).

-define(S, 1000000000).

f(X) -> io_lib:format("~w", [X]).
v({A, B, C}) -> ["[", f(A), ", ", f(B), ", ", f(C), "]"];
v(X) -> f(X).
st({R, V}) -> ["r ", v(R), ", v ", v(V)].
row(Cells) -> ["| ", lists:join(" | ", Cells), " |\n"].
table(Head, Rows) -> [row(Head), row([<<"---">> || _ <- Head]), [row(R) || R <- Rows], "\n"].

main() ->
    application:set_env(ese, entity, sat_entity), ese_limits:load(),
    Mu = swarm_orbit:mu(), Re = swarm_orbit:earth_radius(),
    A = {6928137.0, -1234.5, 777.25}, B = {-0.5, 7584.2, 1203.125}, C = {3.0e6, 4.0e6, 4.5e6},
    Vec = [["add(A, B)", v(swarm_orbit:add(A, B))], ["sub(A, B)", v(swarm_orbit:sub(A, B))],
           ["scale(2.5e-3, A)", v(swarm_orbit:scale(2.5e-3, A))], ["dot(A, B)", f(swarm_orbit:dot(A, B))],
           ["cross(A, B)", v(swarm_orbit:cross(A, B))], ["cross(B, C)", v(swarm_orbit:cross(B, C))],
           ["norm(A)", f(swarm_orbit:norm(A))], ["unit(B)", v(swarm_orbit:unit(B))], ["norm(unit(C))", f(swarm_orbit:norm(swarm_orbit:unit(C)))]],
    Leo = swarm_orbit:circular(550000.0, 0.9, 0.3, 0.4),
    {Rl, _} = Leo,
    %% an eccentric orbit: perigee 6,928 km at x, apogee speed from vis-viva with e = 0.7
    Rp = 6928137.0, E7 = 0.7, Vp7 = math:sqrt(Mu * (1 + E7) / Rp),
    Ecc = {{Rp, 0.0, 0.0}, {0.0, Vp7 * math:cos(0.3), Vp7 * math:sin(0.3)}},
    Vesc = math:sqrt(2 * Mu / Rp),
    Par = fun(K) -> {{Rp, 0.0, 0.0}, {0.0, Vesc * K, 0.0}} end,
    Hyp = {{Rp, 0.0, 0.0}, {0.0, math:sqrt(Mu * 2.5 / Rp), 1000.0}},
    Prop = fun(Name, S0 = {R0, V0}, Dt) ->
               case swarm_orbit:propagate(R0, V0, Dt) of
                   {ok, R1, V1, It} -> [Name, f(Dt), st(S0), st({R1, V1}), f(It)];
                   {error, E} -> [Name, f(Dt), st(S0), io_lib:format("error ~p", [E]), "-"]
               end
           end,
    PerLeo = swarm_orbit:period(-Mu / (2 * swarm_orbit:energy(element(1, Leo), element(2, Leo)))),
    Kep = [Prop("LEO circular", Leo, 1000.0), Prop("LEO circular, backwards", Leo, -1000.0),
           Prop("LEO circular, 10 orbits + 123.456 s", Leo, 10 * PerLeo + 123.456),
           Prop("e = 0.7, to near apogee", Ecc, 20000.0), Prop("e = 0.7, backwards", Ecc, -7000.0),
           Prop("near-parabolic, 1 - 1e-6 of escape speed", Par(1 - 1.0e-6), 7200.0),
           Prop("parabolic (escape speed)", Par(1.0), 7200.0),
           Prop("near-parabolic, 1 + 1e-6 of escape speed", Par(1 + 1.0e-6), 7200.0),
           Prop("hyperbolic (e about 1.5)", Hyp, 3600.0), Prop("hyperbolic, backwards", Hyp, -3600.0)],
    Circ = [[f(Alt), f(I), f(O), f(U), st(swarm_orbit:circular(Alt, I, O, U))]
            || {Alt, I, O, U} <- [{550000.0, 0.9, 0.3, 0.4}, {400000.0, 0.0, 0.0, 0.0}, {800000.0, 1.7, 5.9, 3.0}]],
    El = [[Name, st(S), io_lib:format("~w", [swarm_orbit:keplerian(R, V)]), io_lib:format("~w", [swarm_orbit:elements(R, V)]),
           f(swarm_orbit:energy(R, V))]
          || {Name, {R, V} = S} <- [{"LEO circular", Leo}, {"e = 0.7", Ecc}, {"equatorial circular", swarm_orbit:circular(400000.0, 0.0, 0.0, 1.0)}]],
    Per = [[f(Am), f(swarm_orbit:period(Am))] || Am <- [6928137.0, 7178137.0, 42164137.0]],
    %% zonal terms
    Pole = swarm_perturb:pole_of(802872000.0),
    Pts = [{6928137.0, 0.0, 0.0}, {3.0e6, 4.0e6, 4.5e6}, {-2.0e6, 1.0e6, -6.5e6}, Rl],
    Zon = [[v(P), "Z", "2", v(swarm_perturb:zonal_accel(P, {0.0, 0.0, 1.0}, [2]))] || P <- Pts]
          ++ [[v(P), "Z", "2, 3, 4", v(swarm_perturb:zonal_accel(P, {0.0, 0.0, 1.0}))] || P <- Pts]
          ++ [[v(P), "pole of 2025-06-11", "2, 3, 4", v(swarm_perturb:zonal_accel(P, Pole))] || P <- Pts],
    Pot = [[v(P), v(K), f(swarm_perturb:zonal_potential(P, K))] || P <- Pts, K <- [{0.0, 0.0, 1.0}, Pole]],
    Ur = [[st(S), f(swarm_perturb:u_rate(none, S)), f(swarm_perturb:u_rate(j2, S))] || S <- [Leo, Ecc]],
    %% integrators
    Kdk = fun(Mode, Id, S0 = {R0, V0}, Dt) ->
              {ok, R1, V1, _} = swarm_orbit:propagate(R0, V0, Dt),
              [atom_to_list(Mode), f(Dt), case Id of null -> "-"; _ -> f(swarm_perturb:ballistic(Id)) end,
               st(S0), st(swarm_perturb:perturb(Mode, Id, S0, {R1, V1}, Dt))]
          end,
    Int = [Kdk(j2, null, Leo, 30.0), Kdk(j2, null, Leo, 300.0), Kdk(j2, null, Ecc, 3000.0),
           Kdk(zonal, null, Leo, 300.0), Kdk(j2_drag, <<"sat-ref-1">>, swarm_orbit:circular(400000.0, 0.9, 0.3, 0.4), 600.0)],
    Burn = fun(Dir, Dur) ->
               {R0, V0} = Leo,
               #{state := #{pos_m := R1, vel_mps := V1, mass_kg := M1, propellant_kg := P1}, burn_s := Bs} =
                   swarm_physics:advance(#{sat_id => <<"ref">>, state_version => 0, from_ns => 0, to_ns => round(Dur * ?S),
                                           state => #{pos_m => R0, vel_mps => V0, mass_kg => 800.0, propellant_kg => 40.0},
                                           burn => #{start_ns => 0, end_ns => round(Dur * ?S), thrust_n => 0.05, isp_s => 1500.0,
                                                     direction => Dir, efficiency => 0.5}}),
               [atom_to_list(Dir), f(Dur), st({R1, V1}), f(M1), f(P1), f(Bs)]
           end,
    Rk = [Burn(D, T) || {D, T} <- [{prograde, 600.0}, {retrograde, 600.0}, {radial_out, 300.0}, {normal, 300.0}, {prograde, 3600.0}]],
    Out = [
      "## Constants\n\n", table(["name", "value"], [["mu (m^3/s^2)", f(Mu)], ["Earth radius (m)", f(Re)], ["J2 (engine's)", f(swarm_perturb:j2())]]),
      "## 1. Vector operations (swarm_orbit)\n\nA = ", v(A), ", B = ", v(B), ", C = ", v(C), "\n\n",
      table(["call", "result"], Vec),
      "## 2. Two-body motion (swarm_orbit)\n\n### circular(AltM, Inc, Raan, U)\n\n", table(["AltM", "Inc", "Raan", "U", "{R, V}"], Circ),
      "### keplerian(R, V), elements(R, V), energy(R, V)\n\n", table(["case", "state", "keplerian", "elements", "energy (J/kg)"], El),
      "### period(A)\n\n", table(["A (m)", "period (s)"], Per),
      "### propagate(R, V, Dt) (universal variables, Newton on the universal anomaly, tolerance 1e-12 relative, at most 50 iterations)\n\n",
      table(["case", "Dt (s)", "start", "end", "iterations"], Kep),
      "## 3. The zonal terms (swarm_perturb; J2 1.08262668e-3, J3 -2.53265649e-6, J4 -1.61962159e-6, unnormalised; the engine's mu and radius)\n\n",
      "### zonal_accel(R, Axis, Degrees) (m/s^2, the point mass excluded)\n\n", table(["R (m)", "axis", "degrees", "acceleration"], Zon),
      "The pole of 2025-06-11: ", v(Pole), "\n\n",
      "### zonal_potential(R, Axis) (degrees 2-4)\n\n", table(["R", "axis", "U (m^2/s^2)"], Pot),
      "### u_rate(Mode, {R, V}) (rad/s: the mean motion; with J2 its secular rate of the argument of latitude)\n\n", table(["state", "none", "j2"], Ur),
      "## 4. Integrators\n\n### perturb(Mode, Id, {R0, V0}, Kepler's {R1, V1}, Dt) (swarm_perturb)\n\n"
      "Wisdom-Holman splitting: substeps of at most 30 s (K = ceil(|Dt| / 30)), each Yoshida's fourth-order composition "
      "of kick-drift-kick (w1 = 1/(2 - 2^(1/3)), w0 = -2^(1/3)/(2 - 2^(1/3)); weights w1, w0, w1); the drift is the exact "
      "Kepler motion (propagate), the kick the perturbing forces' change of velocity over half the weighted step. Mode "
      "j2: J2 about Z; zonal: J2-J4 about the pole (here the default, Z, as no epoch is set); j2_drag: J2 and drag, "
      "1/2 rho v^2 B along -v, B given (the engine derives it from the satellite's id; given here so it can be used as is), "
      "rho from swarm_perturb:density/1 (M4).\n\n",
      table(["mode", "Dt (s)", "B (m^2/kg)", "start", "end"], Int),
      "### A burn (swarm_physics:advance; RK4)\n\n"
      "From the LEO state above, 800 kg, 40 kg of propellant, 0.05 N, Isp 1,500 s, g0 9.80665, steps of at most "
      "1 s (swarm_physics' BURN_STEP_S), thrust along the direction from the current state; the result at the burn's end.\n\n",
      table(["direction", "duration (s)", "end state", "mass (kg)", "propellant (kg)", "burn_s"], Rk)],
    io:put_chars(Out),
    ok.
