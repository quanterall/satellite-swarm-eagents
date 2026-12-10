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

-export([start_link/0, configure/1, reset/0, freeze/0, list/0, of_sat/1, summary/0, consent/3, at/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-define(S, 1_000_000_000).
-define(CONSENT, swarm_formations_consent).
-define(TICK_MS, 500).
%% a repeatable run's tick, every this many simulated seconds (at/1): the wall-time
%% tick's at 600x. Every step (30 s) held 100 formations of ten to ~130x, not 600x.
-define(AT_S, 300).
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
%% a repeatable run's tick, at SimNs: run by the clock after each step (ese_clock
%% on_step), time waiting until it is done; the wall-time tick then does nothing
at(SimNs) -> gen_server:call(?MODULE, {at, SimNs}, infinity).
freeze() -> gen_server:call(?MODULE, freeze).
list() -> gen_server:call(?MODULE, list, 30_000).
of_sat(Sat) -> gen_server:call(?MODULE, {of_sat, Sat}).
summary() -> gen_server:call(?MODULE, summary).
%% an owner's consent to its formation's maneuver (from the satellite's API, once the
%% human owner approved the command its owner agent sent)
%% Recorded in a table, not by a call to the manager: the manager itself approves the
%% command that brings the consent (the scripted operator runs in its tick), so a call
%% would wait for it until it timed out (it did: five seconds each, the formation's
%% burns stopped meanwhile). The manager reads the consents at its next tick.
consent(Sat, Formation, Maneuver) ->
    Kind = case Maneuver of <<"relocation">> -> relocation; <<"reshape">> -> reshape; _ -> none end,
    case ets:lookup(?CONSENT, {asked, Formation, Kind}) of
        [{_, Sats}] ->
            case lists:member(Sat, Sats) of
                true -> ets:insert(?CONSENT, {{given, Formation, Kind, Sat}, true}), ok;
                false -> {error, <<"no consent of this satellite is awaited">>}
            end;
        [] -> {error, <<"no consent is asked for this maneuver">>}
    end.

init([]) ->
    ets:new(?CONSENT, [named_table, public, set]),
    erlang:send_after(?TICK_MS, self(), tick),
    {ok, empty()}.

empty() -> #{on => false, formations => #{}, pending => [], t0 => 0, last_sample => undefined, cfg => #{},
             stats => #{plan_ms => 0, sample_ms => 0, plans => 0, samples => 0}}.

handle_call({at, Now}, _From, #{on := true, cfg := #{repeatable := true}} = S) ->
    case Now >= maps:get(next_at, S, 0) of
        true ->
            S1 = S#{next_at => Now + ?AT_S * ?S},
            {reply, ok, try tick_at(Now, S1) catch C:E:St -> logger:warning("[swarm_formations] ~p:~p ~p", [C, E, St]), S1 end};
        false -> {reply, ok, S}
    end;
handle_call({at, _}, _From, S) -> {reply, ok, S};
handle_call({configure, Cfg}, _From, _S) ->
    #{sim_ns := T0} = ese_clock:now(),
    Fs = [place(K, Cfg, T0) || K <- lists:seq(1, maps:get(formations, Cfg))],
    [ese_events:emit(formation_created, info, [Id, C | [I || #{sat := I} <- Ms]],
                       #{shape => maps:get(shape, Cfg), members => length(Ms)})
     || #{id := Id, chief := C, members := Ms} <- Fs],
    {reply, ok, (empty())#{on => true, t0 => T0, cfg => Cfg,
                           formations => maps:from_list([{Id, F} || #{id := Id} = F <- Fs])}};
handle_call(reset, _From, _S) ->
    erase(nav_err), erase(nav_nees), [erase(K) || {{slot, _} = K, _} <- get()],
    ets:delete_all_objects(?CONSENT), {reply, ok, empty()};
%% at the stop, while the satellites still exist: what list/0 answers from then on
handle_call(freeze, _From, #{formations := Fs} = S) ->
    {reply, ok, S#{on := false, frozen => [public(F) || {_, F} <- lists:sort(maps:to_list(Fs))]}};
handle_call(list, _From, #{frozen := L} = S) -> {reply, L, S};
handle_call(list, _From, #{formations := Fs} = S) ->
    {reply, [public(F) || {_, F} <- lists:sort(maps:to_list(Fs))], S};
handle_call({of_sat, Sat}, _From, #{formations := Fs} = S) ->
    {reply, case [{F, R} || {_, #{chief := C, members := Ms} = F} <- maps:to_list(Fs),
                            R <- [case C of Sat -> chief; _ -> case lists:member(Sat, maps:get(lost, F, [])) of
                                                                     true -> lost; false -> member end end],
                            C =:= Sat orelse R =:= lost orelse lists:any(fun(#{sat := I}) -> I =:= Sat end, Ms)] of
                [{#{id := Id, chief := C, members := Ms, last := L}, Role}] ->
                    #{formation_id => Id, role => Role, reference => C,
                      target => case [M || #{sat := I} = M <- Ms, I =:= Sat] of [M] -> maps:without([sat], M); _ -> null end,
                      error_m => maps:get(Sat, maps:get(errors, L, #{}), null)};
                _ -> null
            end, S};
handle_call(summary, _From, #{formations := Fs, stats := St0} = S) ->
    St = case get(nav_err) of
             {N, Sp, Sv, Mp, Mv} when N > 0 ->
                 St0#{nav_pos_rms_m => math:sqrt(Sp / N), nav_vel_rms_mmps => 1000 * math:sqrt(Sv / N),
                      nav_pos_max_m => Mp, nav_vel_max_mmps => 1000 * Mv, nav_estimates => N,
                      nav_fit_used => get_n(nav_fit_used), nav_fit_rejected => get_n(nav_fit_rejected),
                      nav_fit_short => get_n(nav_fit_short), nav_res_max_m => case get(nav_res_max) of undefined -> 0.0; X -> X end,
                      %% how honest the fits' covariance is: the mean normalised error squared (3
                      %% if honest), the share beyond its 95% bound (5% if honest), and the
                      %% position sigma the fits reported
                      nav_nees_pos_mean => case get(nav_nees) of {K, Sn, _, _} when K > 0 -> Sn / K; _ -> null end,
                      nav_nees_pos_out95 => case get(nav_nees) of {K, _, O, _} when K > 0 -> O / K; _ -> null end,
                      nav_sigma_pos_m => case get(nav_nees) of {K, _, _, Ss} when K > 0 -> math:sqrt(Ss / K); _ -> null end};
             _ -> St0
         end,
    Ls = [L || {_, #{last := L}} <- maps:to_list(Fs), map_size(L) > 0],
    {reply, #{formations => maps:size(Fs),
              max_error_m => lists:max([0.0 | [maps:get(max_m, L) || L <- Ls]]),
              min_separation_m => case Ls of [] -> null; _ -> lists:min([maps:get(min_sep_m, L) || L <- Ls]) end,
              burns_accepted => lists:sum([maps:get(burns_ok, F) || {_, F} <- maps:to_list(Fs)]),
              burns_refused => lists:sum([maps:get(burns_refused, F) || {_, F} <- maps:to_list(Fs)]),
              stats => St}, S}.

handle_cast(_, S) -> {noreply, S}.

handle_info(tick, #{cfg := #{repeatable := true}} = S) ->
    erlang:send_after(?TICK_MS, self(), tick),
    {noreply, S};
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
    Ms = [bias(Mode, {Rc, Vc}, Nm, T#{sat => iolist_to_binary(io_lib:format("~s-m~2..0B", [Id, I]))}, T0 / ?S)
          || {I, T} <- lists:enumerate(targets(Shape, M))],
    %% with eagent owners: the formation's own instance, and each satellite's owner
    %% (before the satellite starts: its readings go to its owner from the first step)
    _ = ese_eagent:enabled() andalso
        begin
            ok = swarm_eagent:attach_formation(Id),
            [ok = ese_eagent:attach((spec(Sat, Rc, Vc, T0))#{formation => Id}) || Sat <- [Chief | [I || #{sat := I} <- Ms]]]
        end,
    {ok, _} = ese:start_entity(spec(Chief, Rc, Vc, T0)),
    [{ok, _} = ese:start_entity(spec(S, R, V, T0)) || #{sat := S} = T <- Ms, {R, V} <- [initial({Rc, Vc}, Nm, T)]],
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
bias(none, _, _, T, _) -> T;
bias(Mode, Chief, Nm, T, Ts) ->
    Step = 60.0, Steps = round(2 * 2 * math:pi() / Nm / Step),
    %% (flown from the formation's start, Ts: the timed modes' Earth turns under it)
    Fly = fun(S0) -> lists:foldl(fun(K, {R, V}) ->
                                     {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Step),
                                     swarm_perturb:perturb(Mode, maps:get(sat, T), {R, V}, {R1, V1}, Step, Ts + (K - 1) * Step)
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
    case catch ese_clock:now() of
        #{sim_ns := Now} -> tick_at(Now, S0);
        _ -> S0
    end.

tick_at(Now, S0) ->
    sample(Now, plan(Now, maneuvers(Now, observe(Now, burns(Now, leaders(Now, chief_fault(Now, disturb(Now, operator(Now, S0))))))))).

disturb(Now, #{cfg := #{disturbance := true}, t0 := T0, formations := Fs} = S) ->
    {_, F} = hd(lists:sort(maps:to_list(Fs))),
    case {Now - T0 >= round(2 * maps:get(period_s, F) * ?S), maps:get(disturbed, S, false), maps:get(members, F)} of
        {true, false, [_, _, #{sat := Victim} | _]} ->
            R = burn(Victim, prograde, 320.0),
            ese_events:emit(formation_disturbance, warning, [maps:get(id, F), Victim],
                              #{kind => thruster_misfire, duration_s => 320, result => R}),
            S#{disturbed => true};
        _ -> S
    end;
disturb(_, S) -> S.

%% the scripted loss of a reference (run parameter chief_failure_at_s): the first
%% formation's chief's propulsion fails. The manager is not told; it finds out from the
%% satellite's telemetry (leaders/2).
chief_fault(Now, #{cfg := #{chief_failure_at_s := At}, t0 := T0, formations := Fs} = S)
  when is_number(At), At > 0 ->
    case {Now - T0 >= round(At * ?S), maps:get(chief_failed, S, false)} of
        {true, false} ->
            {_, #{id := Fid, chief := Ch}} = hd(lists:sort(maps:to_list(Fs))),
            ok = sat_owner:inject_fault(ese:whereis(Ch), propulsion),
            ese_events:emit(formation_disturbance, warning, [Fid, Ch], #{kind => propulsion_failure}),
            S#{chief_failed => true};
        _ -> S
    end;
chief_fault(_, S) -> S.

%% A reference that can no longer manoeuvre (its telemetry shows a propulsion fault, or it
%% left active service) is replaced: the member nearest the formation's centre becomes the reference
%% and every target is re-expressed relative to it (swarm_formation:rereference/2: the
%% difference of two of these relative orbits is again one, so no burn is needed). The
%% old reference, uncontrolled now, stays in the separation checks as `lost`. As the
%% offline harness did (phase4-formation.md, SFF-005), here in the engine.
leaders(Now, #{formations := Fs, pending := P0} = S) ->
    {Fs1, P1} = maps:fold(fun(Fid, #{chief := Ch, members := Ms} = F, {Acc, P}) ->
        case can_lead(Ch) of
            true -> {Acc, P};
            false when length(Ms) < 2 -> {Acc, P};
            false ->
                {F1, New} = rereference(Now, F),
                ese_events:emit(formation_reference_changed, warning, [Fid, New, Ch],
                                  #{reason => reason(Ch), new_reference => New, lost => Ch}),
                %% the old reference's burns, and the new one's as a member, are dropped
                {Acc#{Fid := F1}, [B || {_, Sat, _, _, _} = B <- P, Sat =/= Ch, Sat =/= New]}
        end end, {Fs, P0}, Fs),
    S#{formations := Fs1, pending := P1}.

can_lead(Id) ->
    case ese:whereis(Id) of
        undefined -> false;
        Pid -> case catch sat_owner:status(Pid) of
                   #{lifecycle := L} when L =:= failed; L =:= disposed; L =:= retiring -> false;
                   #{alerts := As} -> not lists:member(propulsion_fault, As);
                   _ -> false
               end
    end.

reason(Id) ->
    case catch sat_owner:status(ese:whereis(Id)) of
        #{lifecycle := L} when L =:= failed; L =:= disposed; L =:= retiring -> L;
        #{alerts := As} -> case lists:member(propulsion_fault, As) of true -> propulsion_fault; false -> unknown end;
        _ -> unreachable
    end.

rereference(Now, #{id := Fid, chief := Old, members := Ms} = F) ->
    %% the member nearest the centre: its relative orbit the smallest
    {_, New} = lists:min([{math:sqrt(Y * Y + R * R), Sat} || #{sat := Sat, yc := Y, rho := R} <- Ms]),
    [#{yc := Yn} = Nm] = [M || #{sat := Sat} = M <- Ms, Sat =:= New],
    Bn = maps:get(xc_bias_m, Nm, 0.0),
    %% the drift offsets too are relative to the reference
    Ms1 = [M#{xc_bias_m => maps:get(xc_bias_m, M, 0.0) - Bn} || M <- swarm_formation:rereference(Ms, New)],
    %% the formation's slot follows its new reference: the old slot moved along the track
    %% to the new reference's centre
    Slot = swarm_relative:from_curv(slot(Now, F), {0.0, Yn, 0.0}, {0.0, 0.0, 0.0}),
    put({slot, Fid}, {Now, Slot}),
    {F#{chief := New, members := Ms1, lost => [Old | maps:get(lost, F, [])],
        %% the navigation fits were relative to the old reference: they start again
        obs => #{}, imp => #{},
        propellant0 := maps:remove(New, maps:get(propellant0, F))}, New}.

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
    T0 = maps:get(t0, S),
    Fs1 = lists:foldl(fun({At, Sat, Dir, D, Fid}, Acc) ->
                          {St, _} = burn(Sat, Dir, D, max(Now, At)),
                          K = case St of accepted -> burns_ok; _ -> burns_refused end,
                          %% a member's own burn, for its navigation filter: an impulse a minute
                          %% (a burn lasts up to 24 minutes, a quarter of an orbit: one impulse at
                          %% its middle let the fit err by tens of metres); the formation-wide
                          %% ones of a relocation leave the relative motion alone
                          Imp = case {St, Fid} of
                                    {accepted, {slot, _}} -> [];
                                    {accepted, _} -> impulses((max(Now, At) - T0) / ?S, Dir, D);
                                    _ -> []
                                end,
                          maps:update_with(fid(Fid), fun(F) -> F#{K := maps:get(K, F) + 1,
                                                                  imp => maps:update_with(Sat, fun(L) -> Imp ++ L end, Imp,
                                                                                          maps:get(imp, F, #{}))} end, Acc)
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
        %% planned at whole orbits from the formation's start, the states taken at that very
        %% instant: under the full J2 force the members' relative states oscillate within
        %% each orbit, and planned at the first tick after an orbit (a point that crept
        %% forward by up to a tick every orbit) the controller read that creep as a drift
        %% and steered the members away (to some 350 m). At one point of the orbit the
        %% oscillation is the same every time.
        %% ... and planned ahead: a quarter orbit before that instant, from the states
        %% extrapolated to it, so that every burn comes after the present. (Planned at
        %% the instant just past, the burns due before the present started late: at
        %% 1,800x a tick is a sixth of an orbit, and a relocated formation slid back
        %% off its new place.)
        Tp = T0 + round(ceil((Now - T0) / (Per * ?S)) * Per * ?S),
        case Tp > Lp andalso Tp - Now =< round(Per * ?S / 4) of
            false -> {FAcc, NAcc, C};
            true ->
                Pnow = Now,
                Now0 = Tp,
                #{chief := Ch, members := Ms, n := Nm} = F,
                ChS = state(Ch, Now0),
                Tf = (Now0 - T0) / ?S,
                %% the manager plans from what navigation tells it (swarm_nav); the samples
                %% below measure the true states
                Nav = swarm_nav:mode(),
                ChM = swarm_nav:measure(Nav, Ch, Now0, ChS),
                Rels = maps:from_list([{Sat, nav_error(Rel, swarm_relative:to_curv(ChS, state(Sat, Now0)))}
                                       || #{sat := Sat} <- Ms,
                                          Rel <- [estimate(Nav, Nm, F, Sat, Tf,
                                                           swarm_relative:to_curv(ChM, swarm_nav:measure(Nav, Sat, Now0, state(Sat, Now0))))]]),
                %% integral action on each member's along-track place: whatever steady drift is
                %% left (J2 changing with the member's tilt after normal burns, differential
                %% drag) moves its drift offset by a fraction of the place error each orbit
                %% (not while a reshape moves the targets: it would learn the lag as a drift)
                Ms1 = case reshaping(Now0, F) of
                          true -> reshaped(Now0, F);
                          false -> [adapt(Nm, maps:get(Sat, Rels), M) || #{sat := Sat} = M <- reshaped(Now0, F)]
                      end,
                Burns0 = [{max(Pnow, Now0 + round(max(1.0, Tau) * ?S)), Sat, Dir, Dv * ?MASS_KG / ?THRUST_N, Fid}
                          || #{sat := Sat} = M <- Ms1, not lists:member(Sat, Busy), not burning(Sat),
                             {Tau, Dir, Dv} <- swarm_formation:plan(Nm, maps:get(Sat, Rels),
                                                                    feed_forward(Now0, F, M), Tf, #{})],
                %% the formation's own separation check before the burns are commanded
                Scheduled = [B || {_, Sat, _, _, Fx} = B <- P, Fx =:= Fid, lists:member(Sat, [I || #{sat := I} <- Ms])],
                %% a lost reference, uncontrolled, is watched as well
                Lost = [{L, swarm_relative:to_curv(ChS, state(L, Now0))} || L <- maps:get(lost, F, [])],
                Burns = separation_guard(Now0, Nm, Per, Fid, maps:to_list(Rels) ++ Lost, Scheduled, Burns0),
                {SlotBurns, SlotBias} = slot_burns(Now0, F, ChS, BusySlot),
                {FAcc#{Fid := F#{last_plan := Tp, members := Ms1, slot_bias => SlotBias}}, NAcc ++ Burns ++ SlotBurns, C + 1}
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
        %% each member's position relative to its reference and its target, in the
        %% curvilinear frame (x radial, y along-track, z cross-track), at this sample's time:
        %% what the errors are measured between (for a client drawing the formation)
        Rel = maps:from_list([{Sat, #{position_rtn_m => vec3(swarm_relative:curv_position(ChS, St0)),
                                      target_rtn_m => vec3(element(1, swarm_formation:target(Nm, M, Tf)))}}
                              || {#{sat := Sat} = M, {_, St0}} <- lists:zip(Ms, States)]),
        %% the least separation since the last sample, not only now: each pair's closest
        %% approach over the interval, from their states now (coasting back)
        All = [trajectory(X, Now) || X <- [ChS | [X || {_, X} <- States]] ++ [state(L, Now) || L <- maps:get(lost, F, [])]],
        Sep = lists:min([interval_min(A, B) || {I, A} <- lists:enumerate(All), {J, B} <- lists:enumerate(All), I < J]),
        Off = maps:fold(fun(Sat, E, O) ->
                            case {E > ?OFF_M, maps:is_key(Sat, O)} of
                                {true, false} -> ese_events:emit(formation_member_off, warning, [Fid, Sat], #{error_m => E}),
                                                 O#{Sat => Now};
                                {false, true} -> ese_events:emit(formation_member_back, info, [Fid, Sat],
                                                                   #{error_m => E, off_s => (Now - maps:get(Sat, O)) / ?S}),
                                                 maps:remove(Sat, O);
                                _ -> O
                            end end, Off0, Errs),
        %% each member's owner gets its formation error as a reading: eagent's monitor
        %% alerts when it is above its normal range (30 m)
        _ = ese_eagent:enabled() andalso [ese_eagent:readings(Sat, #{<<"formation_error_m">> => E}) || {Sat, E} <- maps:to_list(Errs)],
        Vs = maps:values(Errs),
        L = #{t_ns => Now, errors => Errs, rel => Rel, max_m => lists:max(Vs), rms_m => round3(rms(Vs)), min_sep_m => round3(Sep),
              slot_offset_m => round3(slot_offset(Now, F, ChS))},
        F#{last := L, off := Off, history := lists:sublist([maps:without([errors, rel], L) | H], ?KEEP)}
    end, Fs),
    Ms = (erlang:monotonic_time(microsecond) - W0) / 1000,
    S#{formations := Fs1, last_sample := Now,
       stats := St#{sample_ms := maps:get(sample_ms, St) + Ms, samples := maps:get(samples, St) + 1}}.

%% -- separation ---------------------------------------------------------------------------

%% the least distance of two satellites over the last ?SAMPLE_S seconds, from their
%% states now (coasting back): every 60 s, and refined exactly only when it comes
%% within 300 m (the rest cannot matter for a 100 m limit)
interval_min(A, B) ->
    {_, _, Sa, _} = A, {_, _, Sb, _} = B,
    case lists:min([swarm_orbit:norm(swarm_orbit:sub(Ra, Rb)) || {{Ra, _}, {Rb, _}} <- lists:zip(Sa, Sb)]) of
        D when D < 300.0 -> min(D, maps:get(miss_m, swarm_conjunction:closest_traj(A, B)));
        D -> D
    end.

%% a satellite's states every 60 s over the last ?SAMPLE_S seconds, from its state now
%% (each computed once per sample and shared by its pairs: with the perturbations on,
%% propagated afresh for every pair and minute, a sample of 100 formations took 4 s)
trajectory(X, Now) ->
    T = Now / ?S,
    {_, H, L, _} = swarm_conjunction:trajectory(swarm_conjunction:advance(X, T, -float(?SAMPLE_S)), 0.0, float(?SAMPLE_S), 60.0,
                                                T - ?SAMPLE_S),
    {-float(?SAMPLE_S), H, L, T}.

%% A formation's own separation check before its members' burns are commanded (the
%% satellites' Safety Validator does not know the formation). From the members'
%% relative states now, their burns already scheduled and the new ones, the next 1.5
%% orbits are predicted (Clohessy-Wiltshire, each burn as a push a minute,
%% swarm_formation:predicted_separation/4). While two would come within ?MIN_SEP_M and
%% one of them has new burns that make it closer than without them, that member's new
%% burns are held for this orbit (event formation_burn_refused); it is planned again
%% the next. When the coming close is not the new burns' doing, they are kept (they
%% correct it) and the prediction is reported (formation_separation_predicted).
-define(MIN_SEP_M, 100.0).

separation_guard(Now, Nm, Per, Fid, Rels, Scheduled, New) ->
    Imp = fun(Bs) -> [{Sat, lists:append([impulses((At - Now) / ?S, Dir, D) || {At, S1, Dir, D, _} <- Bs, S1 =:= Sat])}
                      || {Sat, _} <- Rels] end,
    Burners = lists:usort([Sat || {_, Sat, _, _, _} <- New]),
    Pred = fun(Bs) -> swarm_formation:predicted_separation(Nm, Rels, Imp(Scheduled ++ Bs), 1.5 * Per, Burners) end,
    case New of
        [] -> [];
        _ -> guard(Now, Pred, Fid, New, sets:new())
    end.

guard(Now, Pred, Fid, New, Held) ->
    case Pred(New) of
        {Min, _} when Min >= ?MIN_SEP_M -> New;
        {Min, {A, B}} ->
            Mine = [X || X <- [A, B], X =/= reference, lists:keymember(X, 2, New), not sets:is_element(X, Held)],
            Worse = [X || X <- Mine, element(1, Pred([Bn || {_, S1, _, _, _} = Bn <- New, S1 =/= X])) > Min],
            case Worse of
                [X | _] ->
                    ese_events:emit(formation_burn_refused, warning, [Fid, X],
                                      #{reason => separation, predicted_min_m => round3(Min), with => other(X, A, B),
                                        limit_m => ?MIN_SEP_M}),
                    guard(Now, Pred, Fid, [Bn || {_, S1, _, _, _} = Bn <- New, S1 =/= X], sets:add_element(X, Held));
                [] ->
                    ese_events:emit(formation_separation_predicted, warning, [Fid, A, B],
                                      #{predicted_min_m => round3(Min), limit_m => ?MIN_SEP_M}),
                    New
            end
    end.

other(X, X, B) -> B;
other(_, A, _) -> A.

%% -- navigation ---------------------------------------------------------------------------

%% With navigation errors (swarm_nav) the manager records each member's measured
%% position relative to the reference at most once a simulated minute (a new draw of
%% the errors), keeping two orbits of them, and plans from the relative orbit fitted
%% to them (swarm_navfilter); exact navigation: nothing to record.
-define(OBS_EVERY_S, 60).

observe(Now, #{t0 := T0, formations := Fs} = S) ->
    case swarm_nav:mode() of
        exact -> S;
        Nav ->
            Tf = (Now - T0) / ?S,
            S#{formations := maps:map(fun(_, #{chief := Ch, members := Ms, period_s := Per} = F) ->
                Obs0 = maps:get(obs, F, #{}),
                case maps:get(obs_t, F, -1.0e9) of
                    Last when Tf - Last < ?OBS_EVERY_S -> F;
                    _ ->
                        ChM = swarm_nav:measure(Nav, Ch, Now, state(Ch, Now)),
                        Keep = fun(L) -> [X || X <- L, element(1, X) >= Tf - 2 * Per] end,
                        %% each with the reference's measured state (the physics fit starts from it)
                        Obs = maps:from_list(
                                [{Sat, Keep([{Tf, swarm_relative:curv_position(ChM, swarm_nav:measure(Nav, Sat, Now, state(Sat, Now))), ChM}
                                             | maps:get(Sat, Obs0, [])])} || #{sat := Sat} <- Ms]),
                        F#{obs => Obs, obs_t => Tf, imp => maps:map(fun(_, L) -> Keep(L) end, maps:get(imp, F, #{}))}
                end end, Fs)}
    end.

%% how far the state the manager plans from is from the truth, accumulated for the
%% manager's statistics (navigation error: position and velocity)
nav_error({{X, Y, Z}, {U, V, W}} = Est, {{Xt, Yt, Zt}, {Ut, Vt, Wt}}) ->
    Ep = math:sqrt((X - Xt) * (X - Xt) + (Y - Yt) * (Y - Yt) + (Z - Zt) * (Z - Zt)),
    Ev = math:sqrt((U - Ut) * (U - Ut) + (V - Vt) * (V - Vt) + (W - Wt) * (W - Wt)),
    {N, Sp, Sv, Mp, Mv} = case get(nav_err) of undefined -> {0, 0.0, 0.0, 0.0, 0.0}; Acc -> Acc end,
    put(nav_err, {N + 1, Sp + Ep * Ep, Sv + Ev * Ev, max(Mp, Ep), max(Mv, Ev)}),
    %% the fit's own covariance against its actual error (the normalised error squared,
    %% 3 on average for an honest position covariance; above 7.8 in 5% of cases)
    case erase(nav_last_cov) of
        Cov when is_list(Cov) ->
            Pc = [lists:sublist(Row, 3) || Row <- lists:sublist(Cov, 3)],
            case swarm_navfilter:lsq(lists:zip(Pc, [X - Xt, Y - Yt, Z - Zt])) of
                {ok, Sol, _} ->
                    Nees = lists:sum([A * B || {A, B} <- lists:zip(Sol, [X - Xt, Y - Yt, Z - Zt])]),
                    {K, Sn, Out, Ss} = case get(nav_nees) of undefined -> {0, 0.0, 0, 0.0}; A0 -> A0 end,
                    put(nav_nees, {K + 1, Sn + Nees, Out + case Nees > 7.815 of true -> 1; false -> 0 end,
                                   Ss + lists:nth(1, lists:nth(1, Pc)) + lists:nth(2, lists:nth(2, Pc)) + lists:nth(3, lists:nth(3, Pc))});
                singular -> ok
            end;
        _ -> ok
    end,
    Est.

%% the member's relative state for planning: exact, or fitted (falling back on the
%% reading when the fit cannot be made or does not fit: an uncommanded burn)
estimate(exact, _, _, _, _, Rel) -> Rel;
estimate(Nav, Nm, F, Sat, Tf, Rel) ->
    Obs = maps:get(Sat, maps:get(obs, F, #{}), []),
    Imp = maps:get(Sat, maps:get(imp, F, #{}), []),
    #{rel_m := Sig} = swarm_nav:sigma(Nav),
    %% with the simulation's own physics (J2, drag at the nominal coefficient)
    %% (the fit's times from the formation's start: its simulation time is the fit's base)
    case swarm_navfilter:fit_physics_cov(swarm_perturb:enabled(), Nm, Obs, Imp, Tf, maps:get(t0, F) / ?S) of
        {ok, Est, Res, Cov} when Res < 3 * Sig + 1.0 -> count(nav_fit_used), put(nav_last_cov, Cov), Est;
        {ok, _, Res, _} -> count(nav_fit_rejected), put(nav_res_max, max(Res, case get(nav_res_max) of undefined -> 0.0; X -> X end)), Rel;
        _ -> count(nav_fit_short), Rel
    end.

get_n(K) -> case get(K) of undefined -> 0; N -> N end.

count(K) -> put(K, case get(K) of undefined -> 1; N -> N + 1 end).

impulses(Start, Dir, D) ->
    K = max(1, ceil(D / 60)),
    Step = D / K,
    [{Start + (I + 0.5) * Step, impulse(Dir, Step * ?THRUST_N / ?MASS_KG)} || I <- lists:seq(0, K - 1)].

impulse(prograde, Dv) -> {0.0, Dv, 0.0};
impulse(retrograde, Dv) -> {0.0, -Dv, 0.0};
impulse(normal, Dv) -> {0.0, 0.0, Dv};
impulse(antinormal, Dv) -> {0.0, 0.0, -Dv};
impulse(_, _) -> {0.0, 0.0, 0.0}.

%% -- relocation and reshaping -------------------------------------------------------------

%% start them when due, finish them when done
maneuvers(Now, #{cfg := Cfg, t0 := T0, formations := Fs} = S) ->
    S#{formations := maps:map(fun(Fid, F) ->
                                  F1 = gated(relocation, Now, T0, Cfg, Fid, F, fun(X) -> relocation_step(Now, T0, Cfg, Fid, X) end),
                                  gated(reshape, Now, T0, Cfg, Fid, F1, fun(X) -> reshape_step(Now, T0, Cfg, Fid, X) end)
                              end, Fs)}.

%% -- the owners' consent ---------------------------------------------------------------------
%%
%% With eagent owners, a maneuver of the whole formation starts only when every
%% satellite's owner consented: the manager asks each owner agent
%% ("FORMATION-MANEUVER ..."); the agent checks its satellite and sends
%% formation_consent through the satellite's API, which waits in eagent's approvals
%% for its human owner (here the scripted operator) and then reaches consent/3. Not
%% all within two orbits: the maneuver is refused (formation_maneuver_refused).
owners(Cfg) -> maps:get(owners, Cfg, <<"light">>) =:= <<"eagent">>.

operator(Now, #{cfg := Cfg} = S) ->
    case owners(Cfg) of
        false -> S;
        true -> S#{approvals => swarm_conj:operator_step(Now, maps:get(approve_after_s, Cfg, 120) * ?S,
                                                         maps:get(approvals, S, #{}))}
    end.

gated(Kind, Now, T0, Cfg, Fid, F, Step) ->
    At = maps:get(case Kind of relocation -> relocate_at_s; reshape -> reshape_at_s end, Cfg, 0),
    Due = At > 0 andalso Now >= T0 + At * ?S andalso not is_map_key(Kind, F),
    case Due andalso owners(Cfg) of
        false -> Step(F);
        true -> consent_gate(Kind, Now, Fid, F, Step)
    end.

consent_gate(Kind, Now, Fid, #{chief := Ch, members := Ms, period_s := Per} = F, Step) ->
    Sats = [Ch | [I || #{sat := I} <- Ms]],
    case maps:get({consent, Kind}, F, undefined) of
        undefined ->
            ets:insert(?CONSENT, {{asked, Fid, Kind}, Sats}),
            [ask_consent(Sat, Fid, Kind) || Sat <- Sats],
            ese_events:emit(formation_consent_requested, info, [Fid], #{maneuver => Kind, owners => length(Sats)}),
            F#{{consent, Kind} => #{asked_ns => Now, pending => Sats, given => []}};
        #{pending := P0, given := G0} = C0 when P0 =/= [] ->
            %% the consents recorded since (consent/3)
            New = [Sat || Sat <- P0, ets:member(?CONSENT, {given, Fid, Kind, Sat})],
            [ese_events:emit(formation_consent_given, info, [Fid, Sat], #{maneuver => Kind}) || Sat <- New],
            C1 = C0#{pending := P0 -- New, given := New ++ G0},
            F1 = F#{{consent, Kind} := C1},
            case C1 of
                #{pending := []} -> consent_gate(Kind, Now, Fid, F1, Step);
                #{asked_ns := A} when Now - A > round(2 * Per * ?S) ->
                    ese_events:emit(formation_maneuver_refused, warning, [Fid],
                                      #{maneuver => Kind, reason => no_consent, missing => P0 -- New}),
                    ets:delete(?CONSENT, {asked, Fid, Kind}),
                    F1#{Kind => #{done => true, refused => true, reason => no_consent, missing => P0 -- New}};
                _ -> F1
            end;
        #{pending := [], asked_ns := A} ->
            ets:delete(?CONSENT, {asked, Fid, Kind}),
            ese_events:emit(formation_consent_complete, info, [Fid], #{maneuver => Kind, took_s => (Now - A) / ?S}),
            Step(F);
        _ -> F
    end.

ask_consent(Sat, Fid, Kind) ->
    Msg = iolist_to_binary(io_lib:format(
        "FORMATION-MANEUVER sat=~s formation=~s maneuver=~s: the formation's manager plans to move the whole "
        "formation (~s). Check that the satellite can take part (battery, propellant) and, if it can, send "
        "{\"type\": \"formation_consent\", \"formation\": \"~s\", \"maneuver\": \"~s\"}.",
        [Sat, Fid, Kind, Kind, Fid, Kind])),
    Conv = iolist_to_binary(io_lib:format("form-~p", [erlang:unique_integer([positive])])),
    spawn(fun() ->
        T0 = erlang:monotonic_time(millisecond),
        Res = catch eagent_chat:chat(Sat, Msg, #{requester => <<"formation-manager">>, conversation => Conv}),
        ese_events:emit(agent_run, info, [Sat], #{asked_by => formation_manager, maneuver => Kind,
                                                    wall_ms => erlang:monotonic_time(millisecond) - T0,
                                                    answer => case Res of
                                                                  {ok, #{reply := R}} when is_binary(R) -> binary:part(R, 0, min(400, byte_size(R)));
                                                                  _ -> iolist_to_binary(io_lib:format("~0p", [Res]))
                                                              end})
    end).

relocation_step(Now, T0, #{relocate_at_s := At} = Cfg, Fid, #{period_s := Per} = F)
  when At > 0, Now >= T0 + At * ?S ->
    case maps:get(relocation, F, undefined) of
        undefined ->
            D = maps:get(relocate_km, Cfg) * 1000,
            Dur = maps:get(relocate_orbits, Cfg) * Per,
            ese_events:emit(formation_relocation_started, info, [Fid, maps:get(chief, F)],
                              #{distance_m => D, planned_s => round(Dur)}),
            F#{relocation => #{start_ns => Now, end_ns => Now + round(Dur * ?S), distance_m => D, done => false,
                               propellant0 => total_prop(F)}};
        #{done := false, end_ns := E, start_ns := St, distance_m := D, propellant0 := P0} = R when Now >= E ->
            case maps:get(slot_offset_m, maps:get(last, F), null) of
                Off when is_number(Off), abs(Off - D) < ?OFF_M ->
                    ese_events:emit(formation_relocation_done, info, [Fid, maps:get(chief, F)],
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
                    ese_events:emit(formation_reshape_started, info, [Fid, maps:get(chief, F)],
                                      #{from => maps:get(shape, F), to => ToShape, planned_s => round(Dur),
                                        min_separation_planned_m => round3(MinSep)}),
                    F#{reshape => #{from => From, to => To, to_shape => ToShape, start_ns => Now,
                                    end_ns => Now + round(Dur * ?S), done => false, propellant0 => total_prop(F)}};
                false ->
                    %% the stage of the change and the two targets that would come closest
                    {_, K, {A, B}} = lists:min([{Sx, K0, Pair}
                                                 || K0 <- lists:seq(0, 10),
                                                    {Sx, Pair} <- [swarm_formation:min_separation_pair(Nm, swarm_formation:interpolate(From, To, K0 / 10))]]),
                    ese_events:emit(formation_reshape_refused, warning, [Fid, maps:get(chief, F)],
                                      #{to => ToShape, min_separation_planned_m => round3(MinSep), limit_m => 100.0,
                                        closest => [A, B], at_fraction => K / 10}),
                    F#{reshape => #{done => true, refused => true, to_shape => ToShape}}
            end;
        #{done := false, end_ns := E, start_ns := St, to_shape := Sh, propellant0 := P0} = R when Now >= E ->
            case maps:get(max_m, maps:get(last, F), null) of
                Mx when is_number(Mx), Mx < ?OFF_M ->
                    ese_events:emit(formation_reshape_done, info, [Fid, maps:get(chief, F)],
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
%% Advanced from the last time it was asked (kept in the process): with the full J2
%% force the propagation takes substeps of at most a minute, and from the start each
%% time it cost every sample more as the run went on (315 ms a round for 100
%% formations after 20 hours).
slot(Now, #{id := Fid, slot0 := {R, V}, t0 := T0}) ->
    %% (also backwards: a plan asks at its planning instant, a sample at the present; the
    %% slot follows J2 alone, which is reversible)
    {Tl, Sl} = case get({slot, Fid}) of
                   {T, St} when T >= T0 -> {T, St};
                   _ -> {T0, {R, V}}
               end,
    S1 = coast(Sl, Tl / ?S, (Now - Tl) / ?S),
    put({slot, Fid}, {Now, S1}),
    S1.

%% (from simulation time T, seconds)
coast({R, V}, T, Dt) ->
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    %% the slot follows the gravity alone (no drag)
    Mode = case swarm_perturb:enabled() of
               none -> none;
               M when M =:= zonal; M =:= zonal_drag -> zonal;
               M when M =:= geopotential; M =:= geopotential_drag -> geopotential;
               _ -> j2
           end,
    swarm_perturb:perturb(Mode, null, {R, V}, {R1, V1}, Dt, T).

%% the reference's along-track distance from its slot (+ ahead)
slot_offset(Now, #{n := Nm} = F, ChS) ->
    element(2, swarm_relative:centres(Nm, swarm_relative:to_curv(slot(Now, F), ChS))).

%% during and after a relocation: the reference's burns to follow its slot's target
%% (it moves smoothly from 0 to the distance), each made by every member too, at the
%% same moment, so the formation moves as one
slot_burns(Now, #{relocation := #{start_ns := St, end_ns := E, distance_m := D}, chief := Ch, members := Ms,
                  n := Nm, id := Fid, t0 := T0} = F, ChS, Busy) ->
    Bias0 = maps:get(slot_bias, F, 0.0),
    case lists:member(Ch, Busy) of
        true -> {[], Bias0};
        false ->
            Sx = max(0.0, min(1.0, (Now - St) / (E - St))),
            Tr = (E - St) / ?S,
            Y = D * (3 * Sx * Sx - 2 * Sx * Sx * Sx),
            Ydot = case Sx < 1.0 of true -> D * 6 * Sx * (1 - Sx) / Tr; false -> 0.0 end,
            Rel = swarm_relative:to_curv(slot(Now, F), ChS),
            %% integral action on the slot's place, as for the members' places: drag pulls the
            %% reference back steadily, and proportional control alone left it some 20-35 m
            %% short, slipping further; learned only within 100 m of the place (an overshoot of
            %% a fast move would wind it up), within +-20 m of offset
            {_, Yc} = swarm_relative:centres(Nm, Rel),
            Err = Y - Yc,
            Bias = case abs(Err) < 100.0 of
                       true -> max(-20.0, min(20.0, Bias0 - ?KI * Err / (1.5 * Nm * maps:get(tau_s, swarm_formation:defaults()))));
                       false -> Bias0
                   end,
            Target = #{yc => Y, rho => 0.0, alpha => 0.0, beta => 0.0, rho_z => 0.0,
                       xc_bias_m => Bias - Ydot / (1.5 * Nm)},
            Plan = swarm_formation:plan(Nm, Rel, Target, (Now - T0) / ?S, #{xc_max_m => 200.0}),
            {[{Now + round(max(1.0, Tau) * ?S), Sat, Dir, Dv * ?MASS_KG / ?THRUST_N, {slot, Fid}}
              || {Tau, Dir, Dv} <- Plan, Sat <- [Ch | [I || #{sat := I} <- Ms]]], Bias}
    end;
slot_burns(_, F, _, _) -> {[], maps:get(slot_bias, F, 0.0)}.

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
      members => [maps:merge(maps:merge(maps:with([sat, yc, rho, alpha, beta, rho_z, xc_bias_m], M),
                                        maps:get(Sat, maps:get(rel, L, #{}), #{})),
                             #{error_m => maps:get(Sat, maps:get(errors, L, #{}), null),
                               propellant_used_g => round3(1000 * (maps:get(Sat, P0) - prop(Sat)))})
                  || #{sat := Sat} = M <- Ms],
      max_error_m => maps:get(max_m, L, null), rms_error_m => maps:get(rms_m, L, null),
      min_separation_m => maps:get(min_sep_m, L, null), members_off => maps:keys(Off),
      burns => #{accepted => Ok, refused => Rf}, history => lists:reverse(H),
      slot_offset_m => maps:get(slot_offset_m, L, null),
      %% references replaced (their propulsion failed): no longer controlled, still watched
      lost => maps:get(lost, F, []),
      %% the time of the members' errors and positions (the last sample)
      sample_ns => maps:get(t_ns, L, null),
      maneuver => maneuver_public(maps:get(relocation, F, undefined), maps:get(reshape, F, undefined)),
      consent => maps:from_list([{K, maps:with([pending, given, asked_ns], Cs)} || {{consent, K}, Cs} <- maps:to_list(F)])}.

%% A satellite's state at the time Now: the clock moves while thousands are read (at
%% 600x a satellite read 30 s after the reference sat 226 km away from where it was
%% compared), so each is propagated (coasting, perturbed as the run is) from its own
%% time to Now.
state(Id, Now) ->
    #{pos_m := R, vel_mps := V, sim_ns := T} = sat_owner:physics_state(ese:whereis(Id)),
    Dt = (Now - T) / ?S,
    {ok, R1, V1, _} = swarm_orbit:propagate(R, V, Dt),
    %% with the run's perturbations: under J2 a satellite runs ~5.6 m/s ahead of its
    %% two-body motion, so satellites read a step apart seemed tens of metres off
    swarm_perturb:perturb(swarm_perturb:enabled(), Id, {R, V}, {R1, V1}, Dt, T / ?S).
prop(Id) -> case ese:whereis(Id) of undefined -> 0.0; P -> maps:get(propellant_kg, sat_owner:physics_state(P)) end.
burning(Id) -> maps:get(active_burn, sat_owner:physics_state(ese:whereis(Id))) =/= undefined.

first_per_sat([], _, Done, Wait) -> {lists:reverse(Done), Wait};
first_per_sat([{_, Sat, _, _, _} = B | Rest], Seen, Done, Wait) ->
    case maps:is_key(Sat, Seen) orelse burning(Sat) of
        true -> first_per_sat(Rest, Seen, Done, [B | Wait]);
        false -> first_per_sat(Rest, Seen#{Sat => true}, [B | Done], Wait)
    end.

burn(Id, Dir, D) -> burn(Id, Dir, D, undefined).

burn(Id, Dir, D, At) ->
    Pid = ese:whereis(Id),
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("form-~s-~p", [Id, erlang:unique_integer([positive])])),
    {St, Out} = sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn, source_epoch => E,
                                         expected_state_version => V, deadline_sim_ns => Now + 600 * ?S,
                                         payload => #{direction => Dir, duration_s => D,
                                                      start_ns => case At of undefined -> Now; _ -> At end}}),
    {St, maps:get(reason_codes, Out, [])}.

vec3({X, Y, Z}) -> [round3(X), round3(Y), round3(Z)].

rms([]) -> 0.0;
rms(L) -> math:sqrt(lists:sum([X * X || X <- L]) / length(L)).
round3(X) when is_float(X) -> round(X * 1000) / 1000;
round3(X) -> X.
