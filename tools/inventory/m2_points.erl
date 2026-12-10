%% m2_points.erl: reference points of the project's M2 math (relative motion, formations, closest approach and
%% screening, root finding, burn physics), for PQCF to check its replacements against before the swap. Values in
%% Erlang's shortest round-trip form. Functions internal to their modules are called on copies compiled with
%% +export_all (tools/inventory/m2_points.sh); the source is not changed.
-module(m2_points).
-export([main/0]).

f(X) when is_float(X) -> io_lib:format("~0p", [X]);
f(X) -> io_lib:format("~w", [X]).
v({A, B, C}) -> ["[", f(A), ", ", f(B), ", ", f(C), "]"];
v(X) -> f(X).
rv({R, V}) -> ["r ", v(R), ", v ", v(V)].
row(Cells) -> ["| ", lists:join(" | ", Cells), " |\n"].
table(Head, Rows) -> [row(Head), row([<<"---">> || _ <- Head]), [row(R) || R <- Rows], "\n"].

main() ->
    application:set_env(ese, entity, sat_entity), application:set_env(ese, safety_rules, sat_rules), ese_limits:load(),
    Chief = swarm_orbit:circular(600000.0, 0.9, 0.3, 0.0),
    {Rc, Vc} = Chief,
    N = swarm_relative:mean_motion(Chief),
    Dep = fun(Dx) -> {swarm_orbit:add(Rc, Dx), swarm_orbit:add(Vc, {0.12, -0.31, 0.27})} end,
    Deps = [Dep({150.0, -830.0, 420.0}), Dep({-1200.0, 5400.0, -90.0}), {swarm_orbit:add(Rc, {3.0, 4.0, 5.0}), Vc}],
    {Ur, Ut, Un} = swarm_relative:frame(Rc, Vc),
    Rel = [[rv(D), rv(swarm_relative:to_rtn(Chief, D)), rv(swarm_relative:to_curv(Chief, D)), v(swarm_relative:curv_position(Chief, D))] || D <- Deps],
    Back = [[v(Rho), v(Rhod), rv(swarm_relative:from_rtn(Chief, Rho, Rhod)), rv(swarm_relative:from_curv(Chief, Rho, Rhod))]
            || {Rho, Rhod} <- [{{100.0, -500.0, 300.0}, {0.05, -0.2, 0.1}}, {{-2000.0, 8000.0, 0.0}, {0.0, 0.0, 0.0}}]],
    Hcw = [[v(element(1, S0)), v(element(2, S0)), f(T), rv(swarm_relative:hcw(N, S0, T))]
           || S0 <- [{{100.0, 0.0, 50.0}, {0.0, -0.2, 0.0}}, {{0.0, 1000.0, 0.0}, {0.1, 0.0, -0.05}}], T <- [600.0, 5800.0]],
    Pco = [[f(Yc), f(Rho), f(A), f(T), rv(swarm_relative:pco(N, Yc, Rho, A, T))] || {Yc, Rho, A} <- [{0.0, 200.0, 0.0}, {-500.0, 150.0, 1.2}], T <- [0.0, 1234.5]],
    Cen = [[rv(S), v(swarm_relative:centres(N, S))] || S <- [{{100.0, 0.0, 50.0}, {0.0, -0.2, 0.0}}, swarm_relative:pco(N, -500.0, 150.0, 1.2, 77.0)]],
    %% formations
    M1 = #{sat => <<"m1">>, yc => 0.0, rho => 200.0, alpha => 0.0},
    M2 = #{sat => <<"m2">>, yc => -400.0, rho => 150.0, alpha => 2.0, rho_z => 120.0, beta => 3.5},
    M3 = #{sat => <<"m3">>, yc => 300.0, rho => 100.0, alpha => 4.0},
    Tg = [[io_lib:format("~0p", [M]), f(T), rv(swarm_formation:target(N, M, T))] || M <- [M1, M2], T <- [0.0, 2000.0]],
    Er = [[io_lib:format("~0p", [M]), rv(S), f(T), io_lib:format("~0p", [swarm_formation:error(N, S, M, T)])]
          || {M, S} <- [{M1, {{10.0, 5.0, -3.0}, {0.01, 0.0, 0.0}}}, {M2, swarm_formation:target(N, M2, 500.0)}], T <- [500.0]],
    Ip = [[f(S), io_lib:format("~0p", [swarm_formation:interpolate([M1, M2], [M1#{yc => 50.0, rho => 250.0}, M3#{sat => <<"m2">>}], S)])] || S <- [0.0, 0.5, 1.0]],
    Rr = [[io_lib:format("~0p", [swarm_formation:rereference([M1, M2, M3], <<"m1">>)])]],
    Ms = [[io_lib:format("~0p", [swarm_formation:min_separation(N, [M1, M2, M3], x)]), io_lib:format("~0p", [swarm_formation:min_separation_pair(N, [M1, M2, M3])])]],
    Rels = [{Id, swarm_formation:target(N, M, 0.0)} || #{sat := Id} = M <- [M1, M2, M3]],
    Ps = [[io_lib:format("~0p", [Planned]), f(H), io_lib:format("~0p", [swarm_formation:predicted_separation(N, Rels, Planned, H)])]
          || {Planned, H} <- [{[], 5800.0}, {[{<<"m2">>, [{100.0, {0.0, 0.05, 0.0}}]}], 5800.0}]],
    %% closest approach and screening
    {Ro, Vo} = swarm_orbit:circular(600000.0, 2.1, 0.3, 0.0),
    Obj = {swarm_orbit:add(Ro, {0.0, 0.0, 1500.0}), Vo},
    Cl = [[rv(Chief), rv(Obj), f(To), f(St), io_lib:format("~0p", [swarm_conjunction:closest(Chief, Obj, 0.0, To, St)])]
          || {To, St} <- [{6000.0, 60.0}, {6000.0, 10.0}]],
    Rb = [[rv(S), io_lib:format("~0p", [swarm_conjunction:radial_band(R, V)])] || {R, V} = S <- [Chief, {Rc, swarm_orbit:scale(1.1, Vc)}, {Rc, swarm_orbit:scale(1.5, Vc)}]],
    Da = [[f(T), f(swarm_conjunction:distance_at(Chief, Obj, T))] || T <- [0.0, 1000.0, 2500.5]],
    Sg = [[v(A0), v(A1), v(B0), v(B1), f(swarm_screen:segments_min(A0, A1, B0, B1))]
          || {A0, A1, B0, B1} <- [{{0.0, 0.0, 0.0}, {10.0, 0.0, 0.0}, {5.0, 5.0, 1.0}, {5.0, -5.0, 1.0}},
                                  {{0.0, 0.0, 0.0}, {1.0, 1.0, 1.0}, {0.0, 0.0, 0.0}, {1.0, 1.0, 1.0}},
                                  {{7.0e6, 0.0, 0.0}, {7.0e6, 75000.0, 0.0}, {7.0e6, 75000.0, 300.0}, {7.0e6, 0.0, 300.0}}]],
    %% root finding (swarm_avoid: doubling from 0.001, then 12 bisections) and burn physics
    Fs = [{"2200 (1 - exp(-dv / 0.05))", fun(D) -> 2200.0 * (1 - math:exp(-D / 0.05)) end},
          {"40000 dv", fun(D) -> 40000.0 * D end}],
    Sr = [[Name, f(Tgt), f(Mx), io_lib:format("~0p", [swarm_avoid:search(F, Tgt, Mx)])] || {Name, F} <- Fs, {Tgt, Mx} <- [{2000.0, 0.5}, {2000.0, 0.01}]],
    Sat = #{mass_kg => 800.0, propellant_kg => 40.0, thrust_n => 0.05, isp_s => 1500.0},
    Bp = [[f(Dv), f(swarm_avoid:burn_s(Sat, Dv)), f(swarm_avoid:propellant(Sat, Dv))] || Dv <- [0.001, 0.05, 0.225, 2.0]],
    St0 = #{sim_ns => 0, mass_kg => 800.0, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0, thrust_n => 0.05, isp_s => 1500.0, active_burn => undefined, propulsion => ok},
    Ck = [[f(D), io_lib:format("~0p", [sat_rules:checks(#{}, St0, D, sat_rules:default_policy())])] || D <- [60.0, 600.0, 3600.0, 40000.0]],
    Out = [
      "Constants: mu ", f(swarm_orbit:mu()), ", Earth radius ", f(swarm_orbit:earth_radius()), ". Chief: circular 600 km, i 0.9, node 0.3, u 0: ", rv(Chief),
      "; its mean motion n = ", f(N), ".\n\n",
      "## 1. Relative motion (swarm_relative)\n\nThe chief's RTN frame (frame/2): R ", v(Ur), ", T ", v(Ut), ", N ", v(Un), "; its rate (rate/2) ", f(swarm_relative:rate(Rc, Vc)), " rad/s.\n\n",
      "### to_rtn/2, to_curv/2, curv_position/2 (deputy given inertially)\n\n", table(["deputy", "to_rtn", "to_curv", "curv_position"], Rel),
      "### from_rtn/3, from_curv/3\n\n", table(["rho", "rho dot", "from_rtn", "from_curv"], Back),
      "### hcw(N, {Rho0, RhoDot0}, T) (Clohessy-Wiltshire)\n\n", table(["rho0", "rho dot0", "T", "state"], Hcw),
      "### pco(N, Yc, Rho, Alpha, T)\n\n", table(["Yc", "Rho", "Alpha", "T", "state"], Pco),
      "### centres(N, Rel)\n\n", table(["state", "{x_c, y_c}"], Cen),
      "## 2. Formations (swarm_formation)\n\nMembers: m1 ", io_lib:format("~0p", [M1]), "; m2 ", io_lib:format("~0p", [M2]), "; m3 ", io_lib:format("~0p", [M3]), ".\n\n",
      "### target(N, M, T)\n\n", table(["member", "T", "target"], Tg),
      "### error(N, Rel, M, T)\n\n", table(["member", "rel", "T", "error"], Er),
      "### interpolate([m1, m2], [m1 with yc 50, rho 250; m3 as m2], S)\n\n", table(["S", "targets"], Ip),
      "### rereference([m1, m2, m3], m1)\n\n", table(["result"], Rr),
      "### min_separation(N, [m1, m2, m3], _) and min_separation_pair/2\n\n", table(["min_separation", "min_separation_pair"], Ms),
      "### predicted_separation(N, targets at 0, Planned, Horizon)\n\n", table(["planned", "horizon", "result"], Ps),
      "## 3. Closest approach and screening\n\nThe object: ", rv(Obj), " (two-body, no perturbation mode).\n\n",
      "### swarm_conjunction:closest(A, B, 0, To, Step)\n\n", table(["A", "B", "To", "Step", "result"], Cl),
      "### radial_band(R, V) (perigee and apogee radii)\n\n", table(["state", "band"], Rb),
      "### distance_at(A, B, T)\n\n", table(["T", "distance"], Da),
      "### swarm_screen:segments_min(A0, A1, B0, B1) (the least distance of two linear motions over the step)\n\n", table(["A0", "A1", "B0", "B1", "min"], Sg),
      "## 4. Root finding and burn physics\n\n### swarm_avoid:search(F, Target, MaxDv): the least dv with F(dv) >= Target (doubling from 0.001, then 12 bisections); {ok, Dv} | error\n\n",
      table(["F", "Target", "MaxDv", "result"], Sr),
      "### burn_s(S, Dv) = M Dv / T and propellant(S, Dv) = M (1 - exp(-Dv / (Isp g0))) (800 kg, 0.05 N, Isp 1,500 s, g0 9.80665)\n\n", table(["dv", "burn_s", "propellant"], Bp),
      "### sat_rules:checks(_, State, Duration, Policy): the Safety Validator's rejections and figures (delta-v by Tsiolkovsky, jet power T Isp g0 / (2 efficiency), energy)\n\n",
      "State: ", io_lib:format("~0p", [St0]), "; policy ", io_lib:format("~0p", [sat_rules:default_policy()]), ".\n\n",
      table(["duration (s)", "result"], Ck)],
    io:put_chars(Out),
    ok.
