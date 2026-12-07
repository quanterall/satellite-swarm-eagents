%% swarm_formations.erl
%% Formations in a run (scenario `formation`): satellites keeping relative orbits
%% around a reference satellite (swarm_relative, swarm_formation), independent of
%% the constellation's management clusters. Simulation only.
%%
%% configure/1 places `formations` formations of a chief and `members` members, each
%% in a plane of its own at 600 km (the chief's node spread round the equator), on
%% helices (the radial and cross-track motions a quarter orbit apart: shared
%% along-track places are safe):
%%   line   members along the track, 800 m apart, ellipses of 200 m (with an odd
%%          number, one circles the chief at 500 m)
%%   ring   all around the chief, ellipses of 1.2 km, phases evenly spread
%% Then, checked every ?TICK_MS of wall time:
%%   burns    the scheduled ones that are due, each a command to the satellite through
%%            its checks and the Safety Validator; one due while the satellite still
%%            burns waits for it
%%   plan     once an orbit per formation: swarm_formation:plan/5 for every member with
%%            nothing scheduled
%%   sample   every 10 simulated minutes: each member's distance from its target, the
%%            formation's least separation; events when a member goes off (> 30 m) and
%%            when it is back
%%   misfire  with `disturbance`, two orbits after the start: a 320 s prograde burn on
%%            the first formation's third member
%%   relocate with `relocate_at_s`: every formation moves `relocate_km` along its orbit
%%            over `relocate_orbits`. Its place is held relative to its slot (a point
%%            moving round the orbit as the reference did at the start); the slot's
%%            target moves smoothly, the reference follows by drifting (a feed-forward
%%            offset of its mean orbit and the usual correction), and every member makes
%%            the reference's burns at the same moments, so the formation keeps its shape
%%   reshape  with `reshape_at_s`: every formation changes to `reshape_to` over
%%            `reshape_orbits`, the targets moving gradually (along-track places and
%%            ellipse sizes; each member keeps its phase), after a check that no two
%%            targets come within 100 m on the way
%% Relative states are curvilinear (swarm_relative:to_curv/2).
-module(swarm_formations).
-behaviour(gen_server).

-export([start_link/0, configure/1, reset/0, freeze/0, list/0, of_sat/1, summary/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(S, 1_000_000_000).
-define(TICK_MS, 500).
-define(SAMPLE_S, 600).
-define(OFF_M, 30.0).
-define(KEEP, 500).                      %% samples kept per formation
-define(ALT_M, 600000.0).
-define(INC, 0.9).
-define(THRUST_N, 0.05).
-define(MASS_KG, 800.0).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% #{run_id, formations, members, shape, disturbance}; after provisioning
configure(Cfg) -> gen_server:call(?MODULE, {configure, Cfg}, 120_000).
reset() -> gen_server:call(?MODULE, reset).
freeze() -> gen_server:call(?MODULE, freeze).
list() -> gen_server:call(?MODULE, list, 30_000).
of_sat(Sat) -> gen_server:call(?MODULE, {of_sat, Sat}).
summary() -> gen_server:call(?MODULE, summary).

init([]) ->
    erlang:send_after(?TICK_MS, self(), tick),
    {ok, empty()}.

empty() -> #{on => false, formations => #{}, pending => [], t0 => 0, last_sample => undefined, cfg => #{},
             stats => #{plan_ms => 0, sample_ms => 0, plans => 0, samples => 0}}.

handle_call({configure, Cfg}, _From, _S) ->
    #{sim_ns := T0} = swarm_clock:now(),
    Fs = [place(K, Cfg, T0) || K <- lists:seq(1, maps:get(formations, Cfg))],
    [swarm_events:emit(formation_created, info, [Id, C | [I || #{sat := I} <- Ms]],
                       #{shape => maps:get(shape, Cfg), members => length(Ms)})
     || #{id := Id, chief := C, members := Ms} <- Fs],
    {reply, ok, (empty())#{on => true, t0 => T0, cfg => Cfg,
                           formations => maps:from_list([{Id, F} || #{id := Id} = F <- Fs])}};
handle_call(reset, _From, _S) -> {reply, ok, empty()};
%% at the stop, while the satellites still exist: what list/0 answers from then on
handle_call(freeze, _From, #{formations := Fs} = S) ->
    {reply, ok, S#{on := false, frozen => [public(F) || {_, F} <- lists:sort(maps:to_list(Fs))]}};
handle_call(list, _From, #{frozen := L} = S) -> {reply, L, S};
handle_call(list, _From, #{formations := Fs} = S) ->
    {reply, [public(F) || {_, F} <- lists:sort(maps:to_list(Fs))], S};
handle_call({of_sat, Sat}, _From, #{formations := Fs} = S) ->
    {reply, case [{F, R} || {_, #{chief := C, members := Ms} = F} <- maps:to_list(Fs),
                            R <- [case C of Sat -> chief; _ -> member end],
                            C =:= Sat orelse lists:any(fun(#{sat := I}) -> I =:= Sat end, Ms)] of
                [{#{id := Id, chief := C, members := Ms, last := L}, Role}] ->
                    #{formation_id => Id, role => Role, reference => C,
                      target => case [M || #{sat := I} = M <- Ms, I =:= Sat] of [M] -> maps:without([sat], M); _ -> null end,
                      error_m => maps:get(Sat, maps:get(errors, L, #{}), null)};
                _ -> null
            end, S};
handle_call(summary, _From, #{formations := Fs, stats := St} = S) ->
    Ls = [L || {_, #{last := L}} <- maps:to_list(Fs), map_size(L) > 0],
    {reply, #{formations => maps:size(Fs),
              max_error_m => lists:max([0.0 | [maps:get(max_m, L) || L <- Ls]]),
              min_separation_m => case Ls of [] -> null; _ -> lists:min([maps:get(min_sep_m, L) || L <- Ls]) end,
              burns_accepted => lists:sum([maps:get(burns_ok, F) || {_, F} <- maps:to_list(Fs)]),
              burns_refused => lists:sum([maps:get(burns_refused, F) || {_, F} <- maps:to_list(Fs)]),
              stats => St}, S}.

handle_cast(_, S) -> {noreply, S}.

handle_info(tick, S) ->
    erlang:send_after(?TICK_MS, self(), tick),
    {noreply, try tick(S) catch C:E:St -> logger:warning("[swarm_formations] ~p:~p ~p", [C, E, St]), S end};
handle_info(_, S) -> {noreply, S}.

%% -- placing a formation -------------------------------------------------------------

place(K, #{shape := Shape, members := M} = Cfg, T0) ->
    N = maps:get(formations, Cfg),
    Id = iolist_to_binary(io_lib:format("form-~3..0B", [K])),
    {Rc, Vc} = swarm_orbit:circular(?ALT_M, ?INC, 2 * math:pi() * (K - 1) / N, 0.0),
    %% the targets' rate: the reference's own along its orbit (with J2 faster than
    %% its two-body mean motion)
    Nm = swarm_perturb:u_rate(swarm_perturb:enabled(), {Rc, Vc}),
    Chief = <<Id/binary, "-chief">>,
    Mode = swarm_perturb:enabled(),
    Ms = [bias(Mode, {Rc, Vc}, Nm, T#{sat => iolist_to_binary(io_lib:format("~s-m~2..0B", [Id, I]))})
          || {I, T} <- lists:enumerate(targets(Shape, M))],
    {ok, _} = swarm:start_sat(spec(Chief, Rc, Vc, T0)),
    [{ok, _} = swarm:start_sat(spec(S, R, V, T0)) || #{sat := S} = T <- Ms, {R, V} <- [initial({Rc, Vc}, Nm, T)]],
    #{id => Id, chief => Chief, members => Ms, n => Nm, period_s => 2 * math:pi() / Nm, shape => Shape, slot0 => {Rc, Vc},
      t0 => T0,
      last_plan => T0 - 1, burns_ok => 0, burns_refused => 0, off => #{}, last => #{}, history => [],
      propellant0 => maps:from_list([{S, prop(S)} || #{sat := S} <- Ms])}.

-define(KI, 0.6).
-define(BIAS_MAX_M, 10.0).

adapt(Nm, Rel, #{yc := Yc} = M) ->
    {_, YcNow} = swarm_relative:centres(Nm, Rel),
    E = Yc - YcNow,
    Tau = maps:get(tau_s, swarm_formation:defaults()),
    %% only near its place: during a large error (a misfire) the offset would run to its
    %% limit and overshoot afterwards (windup: 700 m swings after a misfire)
    B = case abs(E) < ?OFF_M of
            true -> maps:get(xc_bias_m, M, 0.0) - ?KI * E / (1.5 * Nm * Tau);
            false -> maps:get(xc_bias_m, M, 0.0)
        end,
    M#{xc_bias_m => max(-?BIAS_MAX_M, min(?BIAS_MAX_M, B))}.

%% a member's state at the start: on its target, with its mean orbit offset by its bias
initial(Chief, Nm, T) ->
    {Rho, {Xd, Yd, Zd}} = swarm_formation:target(Nm, T, 0.0),
    %% x_c = 4x + 2 ydot / n
    swarm_relative:from_curv(Chief, Rho, {Xd, Yd + Nm * maps:get(xc_bias_m, T, 0.0) / 2, Zd}).

%% With perturbations, a member's natural along-track drift relative to the reference
%% (with J2 from its slightly different inclination), measured by flying both for two
%% orbits uncontrolled, and the offset of its mean orbit that cancels it:
%% -3/2 n x_c = -drift. Two-body: none.
bias(none, _, _, T) -> T;
bias(Mode, Chief, Nm, T) ->
    Step = 60.0, Steps = round(2 * 2 * math:pi() / Nm / Step),
    Fly = fun(S0) -> lists:foldl(fun(_, {R, V}) ->
                                     {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Step),
                                     swarm_perturb:perturb(Mode, maps:get(sat, T), {R, V}, {R1, V1}, Step)
                                 end, S0, lists:seq(1, Steps)) end,
    Yc = fun(C, D) -> element(2, swarm_relative:centres(Nm, swarm_relative:to_curv(C, D))) end,
    D0 = initial(Chief, Nm, T),
    Drift = (Yc(Fly(Chief), Fly(D0)) - Yc(Chief, D0)) / (Steps * Step),
    T#{xc_bias_m => Drift / (1.5 * Nm)}.

spec(Id, R, V, T0) ->
    #{id => Id, shell => <<"F">>, plane => 0, cluster => 0, sim_ns => T0, pos_m => R, vel_mps => V,
      mass_kg => ?MASS_KG, propellant_kg => 40.0, battery_wh => 3000.0, temp_k => 290.0}.

%% helices: beta = alpha + pi/2
targets(line, M) ->
    Pairs = M div 2,
    Ys = lists:append([[-800.0 * P, 800.0 * P] || P <- lists:seq(1, Pairs)]),
    Line = [#{yc => Y, rho => 200.0, alpha => 2 * math:pi() * I / M} || {I, Y} <- lists:enumerate(Ys)],
    Extra = [#{yc => 0.0, rho => 500.0, alpha => 0.5} || M rem 2 =:= 1],
    [T#{beta => maps:get(alpha, T) + math:pi() / 2} || T <- Line ++ Extra];
targets(ring, M) ->
    [#{yc => 0.0, rho => 1200.0, alpha => A, beta => A + math:pi() / 2}
     || I <- lists:seq(1, M), A <- [2 * math:pi() * I / M]].

%% -- the tick ---------------------------------------------------------------------------

tick(#{on := false} = S) -> S;
tick(S0) ->
    case catch swarm_clock:now() of
        #{sim_ns := Now} -> sample(Now, plan(Now, maneuvers(Now, burns(Now, disturb(Now, S0)))));
        _ -> S0
    end.

disturb(Now, #{cfg := #{disturbance := true}, t0 := T0, formations := Fs} = S) ->
    {_, F} = hd(lists:sort(maps:to_list(Fs))),
    case {Now - T0 >= round(2 * maps:get(period_s, F) * ?S), maps:get(disturbed, S, false), maps:get(members, F)} of
        {true, false, [_, _, #{sat := Victim} | _]} ->
            R = burn(Victim, prograde, 320.0),
            swarm_events:emit(formation_disturbance, warning, [maps:get(id, F), Victim],
                              #{kind => thruster_misfire, duration_s => 320, result => R}),
            S#{disturbed => true};
        _ -> S
    end;
disturb(_, S) -> S.

%% scheduled burns due before the next tick or the one after, sent with their exact
%% start: a tick is ?TICK_MS of wall time, at 600x five simulated minutes, and a burn
%% started when it was found due came up to 19 degrees of orbit late (a cross-track
%% correction then pushed partly the wrong way). One due while the satellite still
%% burns, or has a burn scheduled, waits.
burns(Now, #{pending := P, formations := Fs} = S) ->
    Lead = 2 * max(0, Now - maps:get(prev_now, S, Now)),
    {Due, Later} = lists:partition(fun({At, _, _, _, _}) -> At =< Now + Lead end, P),
    %% at most one burn per satellite at a time: one already burning or scheduled, or a
    %% second due in the same round, waits (the satellite would refuse it as conflicting)
    {Done, Wait} = first_per_sat(lists:keysort(1, Due), #{}, [], []),
    Fs1 = lists:foldl(fun({At, Sat, Dir, D, Fid}, Acc) ->
                          {St, _} = burn(Sat, Dir, D, max(Now, At)),
                          K = case St of accepted -> burns_ok; _ -> burns_refused end,
                          maps:update_with(fid(Fid), fun(F) -> F#{K := maps:get(K, F) + 1} end, Acc)
                      end, Fs, Done),
    S#{pending := Later ++ [{max(At, Now) + 60 * ?S, Sat, Dir, D, Fid} || {At, Sat, Dir, D, Fid} <- Wait],
       formations := Fs1,
       prev_now => Now}.

%% once an orbit per formation
plan(Now, #{formations := Fs, pending := P, t0 := T0, stats := St} = S) ->
    W0 = erlang:monotonic_time(microsecond),
    %% a member is planned for unless it has burns of its own pending (the formation-wide
    %% ones of a relocation, {slot, Fid}, do not count: they go on against drag for good)
    Busy = [Sat || {_, Sat, _, _, Fid} <- P, not is_tuple(Fid)],
    BusySlot = [Sat || {_, Sat, _, _, {slot, _}} <- P],
    {Fs1, New, Count} = maps:fold(fun(Fid, #{last_plan := Lp, period_s := Per} = F, {FAcc, NAcc, C}) ->
        case Now - Lp >= round(Per * ?S) of
            false -> {FAcc, NAcc, C};
            true ->
                #{chief := Ch, members := Ms, n := Nm} = F,
                ChS = state(Ch, Now),
                Tf = (Now - T0) / ?S,
                Rels = maps:from_list([{Sat, swarm_relative:to_curv(ChS, state(Sat, Now))} || #{sat := Sat} <- Ms]),
                %% integral action on each member's along-track place: whatever steady drift is
                %% left (J2 changing with the member's tilt after normal burns, differential
                %% drag) moves its drift offset by a fraction of the place error each orbit
                %% (not while a reshape moves the targets: it would learn the lag as a drift)
                Ms1 = case reshaping(Now, F) of
                          true -> reshaped(Now, F);
                          false -> [adapt(Nm, maps:get(Sat, Rels), M) || #{sat := Sat} = M <- reshaped(Now, F)]
                      end,
                Burns = [{Now + round(max(1.0, Tau) * ?S), Sat, Dir, Dv * ?MASS_KG / ?THRUST_N, Fid}
                         || #{sat := Sat} = M <- Ms1, not lists:member(Sat, Busy),
                            {Tau, Dir, Dv} <- swarm_formation:plan(Nm, maps:get(Sat, Rels), feed_forward(Now, F, M), Tf, #{})],
                {FAcc#{Fid := F#{last_plan := Now, members := Ms1}}, NAcc ++ Burns ++ slot_burns(Now, F, ChS, BusySlot), C + 1}
        end end, {Fs, [], 0}, Fs),
    Ms = (erlang:monotonic_time(microsecond) - W0) / 1000,
    S#{formations := Fs1, pending := P ++ New,
       stats := St#{plan_ms := maps:get(plan_ms, St) + Ms, plans := maps:get(plans, St) + Count}}.

%% every 10 simulated minutes: errors and separation, events when a member goes off or comes back
sample(Now, #{last_sample := Ls} = S) when Ls =/= undefined, Now - Ls < ?SAMPLE_S * ?S -> S;
sample(Now, #{formations := Fs, t0 := T0, stats := St} = S) ->
    W0 = erlang:monotonic_time(microsecond),
    Tf = (Now - T0) / ?S,
    Fs1 = maps:map(fun(Fid, #{chief := Ch, members := Ms0, n := Nm, off := Off0, history := H} = F) ->
        ChS = state(Ch, Now),
        States = [{Sat, state(Sat, Now)} || #{sat := Sat} <- Ms0],
        %% against the targets as they are now (a reshape moves them ~90 m an orbit)
        Ms = reshaped(Now, F),
        Errs = maps:from_list([{Sat, round3(maps:get(position_m, swarm_formation:error(Nm, swarm_relative:to_curv(ChS, St0), M, Tf)))}
                               || {#{sat := Sat} = M, {_, St0}} <- lists:zip(Ms, States)]),
        All = [ChS | [X || {_, X} <- States]],
        Sep = lists:min([swarm_orbit:norm(swarm_orbit:sub(A, B)) || {I, {A, _}} <- lists:enumerate(All),
                                                                   {J, {B, _}} <- lists:enumerate(All), I < J]),
        Off = maps:fold(fun(Sat, E, O) ->
                            case {E > ?OFF_M, maps:is_key(Sat, O)} of
                                {true, false} -> swarm_events:emit(formation_member_off, warning, [Fid, Sat], #{error_m => E}),
                                                 O#{Sat => Now};
                                {false, true} -> swarm_events:emit(formation_member_back, info, [Fid, Sat],
                                                                   #{error_m => E, off_s => (Now - maps:get(Sat, O)) / ?S}),
                                                 maps:remove(Sat, O);
                                _ -> O
                            end end, Off0, Errs),
        Vs = maps:values(Errs),
        L = #{t_ns => Now, errors => Errs, max_m => lists:max(Vs), rms_m => round3(rms(Vs)), min_sep_m => round3(Sep),
              slot_offset_m => round3(slot_offset(Now, F, ChS))},
        F#{last := L, off := Off, history := lists:sublist([maps:without([errors], L) | H], ?KEEP)}
    end, Fs),
    Ms = (erlang:monotonic_time(microsecond) - W0) / 1000,
    S#{formations := Fs1, last_sample := Now,
       stats := St#{sample_ms := maps:get(sample_ms, St) + Ms, samples := maps:get(samples, St) + 1}}.

%% -- relocation and reshaping -------------------------------------------------------------

%% start them when due, finish them when done
maneuvers(Now, #{cfg := Cfg, t0 := T0, formations := Fs} = S) ->
    S#{formations := maps:map(fun(Fid, F) -> reshape_step(Now, T0, Cfg, Fid, relocation_step(Now, T0, Cfg, Fid, F)) end,
                              Fs)}.

relocation_step(Now, T0, #{relocate_at_s := At} = Cfg, Fid, #{period_s := Per} = F)
  when At > 0, Now >= T0 + At * ?S ->
    case maps:get(relocation, F, undefined) of
        undefined ->
            D = maps:get(relocate_km, Cfg) * 1000,
            Dur = maps:get(relocate_orbits, Cfg) * Per,
            swarm_events:emit(formation_relocation_started, info, [Fid, maps:get(chief, F)],
                              #{distance_m => D, planned_s => round(Dur)}),
            F#{relocation => #{start_ns => Now, end_ns => Now + round(Dur * ?S), distance_m => D, done => false,
                               propellant0 => total_prop(F)}};
        #{done := false, end_ns := E, start_ns := St, distance_m := D, propellant0 := P0} = R when Now >= E ->
            case maps:get(slot_offset_m, maps:get(last, F), null) of
                Off when is_number(Off), abs(Off - D) < ?OFF_M ->
                    swarm_events:emit(formation_relocation_done, info, [Fid, maps:get(chief, F)],
                                      #{distance_m => D, slot_offset_m => Off, took_s => (Now - St) / ?S,
                                        max_error_m => maps:get(max_m, maps:get(last, F), null),
                                        propellant_g => round3(1000 * (P0 - total_prop(F)))}),
                    F#{relocation := R#{done := true, done_ns => Now}};
                _ -> F
            end;
        _ -> F
    end;
relocation_step(_, _, _, _, F) -> F.

reshape_step(Now, T0, #{reshape_at_s := At} = Cfg, Fid, #{members := Ms, n := Nm, period_s := Per} = F)
  when At > 0, Now >= T0 + At * ?S ->
    case maps:get(reshape, F, undefined) of
        undefined ->
            ToShape = maps:get(reshape_to, Cfg),
            %% the new shape's places and sizes; each member keeps its phases
            To = [Tm#{alpha => maps:get(alpha, M), beta => maps:get(beta, M), sat => maps:get(sat, M),
                      rho_z => maps:get(rho, Tm)}
                  || {M, Tm} <- lists:zip(Ms, targets(ToShape, length(Ms)))],
            From = [M#{rho_z => maps:get(rho_z, M, maps:get(rho, M))} || M <- Ms],
            MinSep = lists:min([swarm_formation:min_separation(Nm, swarm_formation:interpolate(From, To, K / 10), #{})
                                || K <- lists:seq(0, 10)]),
            case MinSep >= 100.0 of
                true ->
                    Dur = maps:get(reshape_orbits, Cfg) * Per,
                    swarm_events:emit(formation_reshape_started, info, [Fid, maps:get(chief, F)],
                                      #{from => maps:get(shape, F), to => ToShape, planned_s => round(Dur),
                                        min_separation_planned_m => round3(MinSep)}),
                    F#{reshape => #{from => From, to => To, to_shape => ToShape, start_ns => Now,
                                    end_ns => Now + round(Dur * ?S), done => false, propellant0 => total_prop(F)}};
                false ->
                    swarm_events:emit(formation_reshape_refused, warning, [Fid, maps:get(chief, F)],
                                      #{to => ToShape, min_separation_planned_m => round3(MinSep), limit_m => 100.0}),
                    F#{reshape => #{done => true, refused => true, to_shape => ToShape}}
            end;
        #{done := false, end_ns := E, start_ns := St, to_shape := Sh, propellant0 := P0} = R when Now >= E ->
            case maps:get(max_m, maps:get(last, F), null) of
                Mx when is_number(Mx), Mx < ?OFF_M ->
                    swarm_events:emit(formation_reshape_done, info, [Fid, maps:get(chief, F)],
                                      #{to => Sh, took_s => (Now - St) / ?S, max_error_m => Mx,
                                        propellant_g => round3(1000 * (P0 - total_prop(F)))}),
                    F#{reshape := R#{done := true, done_ns => Now}, shape := Sh};
                _ -> F
            end;
        _ -> F
    end;
reshape_step(_, _, _, _, F) -> F.

reshaping(Now, F) ->
    case maps:get(reshape, F, undefined) of
        #{done := false, start_ns := St, end_ns := E} -> Now >= St andalso Now < E;
        _ -> false
    end.

%% the members' targets now: during a reshape on the way from the old to the new
%% (their learned drift offsets kept)
reshaped(Now, #{members := Ms} = F) ->
    case maps:get(reshape, F, undefined) of
        #{from := From, to := To, start_ns := St, end_ns := E} ->
            Sx = min(1.0, (Now - St) / (E - St)),
            Bias = maps:from_list([{Sat, maps:get(xc_bias_m, M, 0.0)} || #{sat := Sat} = M <- Ms]),
            [M#{xc_bias_m => maps:get(Sat, Bias)} || #{sat := Sat} = M <- swarm_formation:interpolate(From, To, Sx)];
        _ -> Ms
    end.

%% while a reshape moves a member's along-track place, the offset of its mean orbit
%% that drifts it at that rate (-3/2 n x_c = ydot): without it the member lags its
%% moving target (by up to 290 m in the harness)
feed_forward(Now, #{n := Nm} = F, #{sat := Sat} = M) ->
    case maps:get(reshape, F, undefined) of
        #{from := From, to := To, start_ns := St, end_ns := E, done := false} when Now < E, Now >= St ->
            [Y0] = [maps:get(yc, X) || #{sat := I} = X <- From, I =:= Sat],
            [Y1] = [maps:get(yc, X) || #{sat := I} = X <- To, I =:= Sat],
            Ydot = (Y1 - Y0) / ((E - St) / ?S),
            M#{xc_bias_m => maps:get(xc_bias_m, M, 0.0) - Ydot / (1.5 * Nm)};
        _ -> M
    end.

%% the slot: where the reference would be had it only coasted from the start (with J2,
%% not drag: holding the slot also holds the formation against drag)
slot(Now, #{slot0 := {R, V}, t0 := T0}) ->
    Dt = (Now - T0) / ?S,
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    Mode = case swarm_perturb:enabled() of none -> none; _ -> j2 end,
    swarm_perturb:perturb(Mode, null, {R, V}, {R1, V1}, Dt).

%% the reference's along-track distance from its slot (+ ahead)
slot_offset(Now, #{n := Nm} = F, ChS) ->
    element(2, swarm_relative:centres(Nm, swarm_relative:to_curv(slot(Now, F), ChS))).

%% during and after a relocation: the reference's burns to follow its slot's target
%% (it moves smoothly from 0 to the distance), each made by every member too, at the
%% same moment, so the formation moves as one
slot_burns(Now, #{relocation := #{start_ns := St, end_ns := E, distance_m := D}, chief := Ch, members := Ms,
                  n := Nm, id := Fid, t0 := T0} = F, ChS, Busy) ->
    case lists:member(Ch, Busy) of
        true -> [];
        false ->
            Sx = max(0.0, min(1.0, (Now - St) / (E - St))),
            Tr = (E - St) / ?S,
            Y = D * (3 * Sx * Sx - 2 * Sx * Sx * Sx),
            Ydot = case Sx < 1.0 of true -> D * 6 * Sx * (1 - Sx) / Tr; false -> 0.0 end,
            Target = #{yc => Y, rho => 0.0, alpha => 0.0, beta => 0.0, rho_z => 0.0, xc_bias_m => -Ydot / (1.5 * Nm)},
            Rel = swarm_relative:to_curv(slot(Now, F), ChS),
            Plan = swarm_formation:plan(Nm, Rel, Target, (Now - T0) / ?S, #{xc_max_m => 200.0}),
            [{Now + round(max(1.0, Tau) * ?S), Sat, Dir, Dv * ?MASS_KG / ?THRUST_N, {slot, Fid}}
             || {Tau, Dir, Dv} <- Plan, Sat <- [Ch | [I || #{sat := I} <- Ms]]]
    end;
slot_burns(_, _, _, _) -> [].

fid({slot, Fid}) -> Fid;
fid(Fid) -> Fid.

total_prop(#{chief := Ch, members := Ms}) -> lists:sum([prop(I) || I <- [Ch | [X || #{sat := X} <- Ms]]]).

maneuver_public(#{done := false, start_ns := St, end_ns := E, distance_m := D}, _) ->
    #{kind => relocation, started_ns => St, planned_end_ns => E, distance_m => D};
maneuver_public(_, #{done := false, start_ns := St, end_ns := E, to_shape := Sh}) ->
    #{kind => reshape, started_ns => St, planned_end_ns => E, to_shape => Sh};
maneuver_public(_, _) -> null.

%% -- helpers ---------------------------------------------------------------------------

public(#{id := Id, chief := C, members := Ms, shape := Sh, last := L, history := H, period_s := P,
         burns_ok := Ok, burns_refused := Rf, propellant0 := P0, off := Off} = F) ->
    #{formation_id => Id, reference => C, shape => Sh, period_s => round3(P),
      members => [maps:merge(maps:with([sat, yc, rho, alpha, beta, rho_z, xc_bias_m], M),
                             #{error_m => maps:get(Sat, maps:get(errors, L, #{}), null),
                               propellant_used_g => round3(1000 * (maps:get(Sat, P0) - prop(Sat)))})
                  || #{sat := Sat} = M <- Ms],
      max_error_m => maps:get(max_m, L, null), rms_error_m => maps:get(rms_m, L, null),
      min_separation_m => maps:get(min_sep_m, L, null), members_off => maps:keys(Off),
      burns => #{accepted => Ok, refused => Rf}, history => lists:reverse(H),
      slot_offset_m => maps:get(slot_offset_m, L, null),
      maneuver => maneuver_public(maps:get(relocation, F, undefined), maps:get(reshape, F, undefined))}.

%% A satellite's state at the time Now: the clock moves while thousands are read (at
%% 600x a satellite read 30 s after the reference sat 226 km away from where it was
%% compared), so each is propagated (coasting, perturbed as the run is) from its own
%% time to Now.
state(Id, Now) ->
    #{pos_m := R, vel_mps := V, sim_ns := T} = sat_owner:physics_state(swarm:whereis(Id)),
    Dt = (Now - T) / ?S,
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    %% with the run's perturbations: under J2 a satellite runs ~5.6 m/s ahead of its
    %% two-body motion, so satellites read a step apart seemed tens of metres off
    swarm_perturb:perturb(swarm_perturb:enabled(), Id, {R, V}, {R1, V1}, Dt).
prop(Id) -> case swarm:whereis(Id) of undefined -> 0.0; P -> maps:get(propellant_kg, sat_owner:physics_state(P)) end.
burning(Id) -> maps:get(active_burn, sat_owner:physics_state(swarm:whereis(Id))) =/= undefined.

first_per_sat([], _, Done, Wait) -> {lists:reverse(Done), Wait};
first_per_sat([{_, Sat, _, _, _} = B | Rest], Seen, Done, Wait) ->
    case maps:is_key(Sat, Seen) orelse burning(Sat) of
        true -> first_per_sat(Rest, Seen, Done, [B | Wait]);
        false -> first_per_sat(Rest, Seen#{Sat => true}, [B | Done], Wait)
    end.

burn(Id, Dir, D) -> burn(Id, Dir, D, undefined).

burn(Id, Dir, D, At) ->
    Pid = swarm:whereis(Id),
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("form-~s-~p", [Id, erlang:unique_integer([positive])])),
    {St, Out} = sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn, source_epoch => E,
                                         expected_state_version => V, deadline_sim_ns => Now + 600 * ?S,
                                         payload => #{direction => Dir, duration_s => D,
                                                      start_ns => case At of undefined -> Now; _ -> At end}}),
    {St, maps:get(reason_codes, Out, [])}.

rms([]) -> 0.0;
rms(L) -> math:sqrt(lists:sum([X * X || X <- L]) / length(L)).
round3(X) when is_float(X) -> round(X * 1000) / 1000;
round3(X) -> X.
