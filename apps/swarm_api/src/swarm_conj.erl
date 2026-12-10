%% swarm_conj.erl
%% Conjunction screening and collision avoidance in a run (scenario `collision`;
%% spec §11, CON-001..003). Simulation only.
%%
%% At the run's start, `objects` debris objects (two-body, no thrust) are placed
%% so that each passes `miss0_m` from a chosen satellite `warning_h` ahead,
%% crossing its path on an elliptical orbit of another period (debris/5); the
%% satellites are spread over the shells. Then, every
%% ?SCREEN_S of simulation time (checked every ?TICK_MS of wall time):
%%
%%   screening  every satellite against every object over the warning horizon
%%              (swarm_conjunction:screen/5: radial-band filter, then sampled
%%              and refined closest approaches); one conjunction event per
%%              (object, satellite) pair, updated at every pass
%%   avoidance  for an event below target_m with nothing in progress: one plan
%%              for the satellite's whole cluster (swarm_avoid), and the cluster
%%              manager's burn commands (its id and epoch), each through the
%%              satellite's checks and the Safety Validator. A refusal that
%%              waiting cannot change is escalated at once; others are planned
%%              again at a later pass. 30 minutes before the closest approach
%%              what is unresolved is escalated
%%   checking   at every pass the miss is predicted from the satellites' actual
%%              states: resolved once it meets the target
%%
%% With owners = eagent the cluster manager does not command the burns: it asks
%% each satellite's eagent instance to make its part of the plan (a request of
%% its own, in a conversation of its own); the satellite's agent checks the
%% satellite and sends the burn through the satellite's API, and eagent holds
%% the write for the owner's approval. A scripted operator decides each held
%% write approve_after_s of simulation time after it appears. Events:
%% agent_run (the agent's answer and tools), approval_requested,
%% approval_decided. The manager still judges by the satellites' actual
%% orbits, not by the agents' answers.
%%
%% Each event keeps its history: screened, planned, commanded, rejected,
%% escalated, resolved; once the closest approach is behind, `passed` is added
%% to the history and the event keeps its outcome as response_status. risk_class from the miss distance alone (no
%% covariance): high < target_m, medium < 2 x target_m, low otherwise.
-module(swarm_conj).
-behaviour(gen_server).

-export([operator_step/3]).
-export([start_link/0, configure/1, reset/0, at/1, train/0, freeze/0, events/1, passes/0, objects/0, summary/0, agent_runs/1,
         owner_counts/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

%% the least lead of a planned burn's start over the pass, simulated seconds (raised to
%% what the plans take: plan_ahead/4)
-define(LEAD_S, 120).
-define(S, 1_000_000_000).
-define(SCREEN_S, 600).
-define(TICK_MS, 500).
-define(CUTOFF_S, 1800).
-define(THRESHOLD_M, 5000.0).
-define(KEEP_PASSES, 2000).
-define(AGENTS, swarm_conj_agents).
-define(AGENT_S, 120).                       %% an owner agent's run, allowed for in the plan          %% {Sat, running} while its agent works; {{runs, Sat}, [Run]}

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

%% #{run_id, objects, warning_h, miss0_m, target_m}; call after provisioning
configure(Cfg) -> gen_server:call(?MODULE, {configure, Cfg}, 60_000).
reset() -> gen_server:call(?MODULE, reset).
%% a repeatable run's tick, at SimNs (as swarm_formations:at/1)
at(SimNs) -> gen_server:call(?MODULE, {at, SimNs}, infinity).
%% the run stopped: no more passes, the events stay readable
%% (a pass in progress can take a second or more with the perturbations on)
freeze() -> gen_server:call(?MODULE, freeze, 30_000).
%% Read from the snapshot the manager publishes after every tick (snapshot/1), not by
%% a call: with the perturbations on a pass with a maneuver to plan can take seconds,
%% and the interface's reads timed out waiting for it.
events(SinceNs) ->
    lists:sort(fun(#{tca_ns := A}, #{tca_ns := B}) -> A =< B end,
               [public(X) || X <- maps:values(snap(events, #{})), maps:get(last_sim_ns, X) >= SinceNs]).
passes() -> lists:reverse(snap(passes, [])).
objects() -> [maps:with([id, epoch_ns, pos_m, vel_mps, target], X) || X <- snap(objects, [])].
summary() ->
    E = snap(events, #{}),
    #{objects => length(snap(objects, [])), events => maps:size(E),
      by_status => count_by(fun(#{response_status := St}) -> St end, maps:values(E)),
      train => train()}.

%% the train's least distances so far (object_layout train), null without one; for each
%% pair also when (at_sim_ns), each satellite's phase then (its conjunction's status, or
%% its return's) and whether it was burning
train() ->
    case snap(train, #{}) of
        M when map_size(M) =:= 0 -> null;
        M -> maps:merge(snap(train_rel, #{}),
                        #{min_m => round(lists:min([D || {D, _, _} <- maps:values(M)])),
                          pairs => [#{a => A, b => B, min_m => round(D), at_sim_ns => T, phase => Ph}
                                    || {{A, B}, {D, T, Ph}} <- lists:sort(maps:to_list(M))]})
    end.

snap(K, Default) ->
    case ets:whereis(?AGENTS) of
        undefined -> Default;
        _ -> case ets:lookup(?AGENTS, {snapshot, K}) of [{_, V}] -> V; [] -> Default end
    end.

snapshot(#{events := E, passes := P, objects := O} = S) ->
    ets:insert(?AGENTS, [{{snapshot, events}, E}, {{snapshot, passes}, P}, {{snapshot, objects}, O},
                         {{snapshot, train}, maps:get(train_min, S, #{})},
                         {{snapshot, train_rel}, maps:get(train_rel, S, #{})}]),
    S.

%% a satellite's last owner-agent runs (owners = eagent), newest first
agent_runs(Sat) ->
    case ets:whereis(?AGENTS) of
        undefined -> [];
        _ -> case ets:lookup(?AGENTS, {runs, Sat}) of [{_, Rs}] -> Rs; [] -> [] end
    end.

%% a satellite's owner-agent counts in this run: agent_runs, approved, rejected
owner_counts(Sat) ->
    case ets:whereis(?AGENTS) of
        undefined -> #{};
        _ -> maps:from_list([{K, N} || K <- [agent_runs, approved, rejected],
                                       {_, N} <- ets:lookup(?AGENTS, {n, Sat, K})])
    end.

bump(Sat, K) -> ets:update_counter(?AGENTS, {n, Sat, K}, 1, {{n, Sat, K}, 0}).

init([]) ->
    ets:new(?AGENTS, [named_table, public, set]),
    erlang:send_after(?TICK_MS, self(), tick),
    {ok, empty()}.

empty() -> #{on => false, objects => [], events => #{}, passes => [], last_ns => undefined, t0 => 0, cfg => #{},
             approvals => #{}}.

handle_call({configure, Cfg}, _From, _S) ->
    #{sim_ns := T0} = ese_clock:now(),
    Sigma = float(maps:get(object_sigma_m, Cfg, 0.0)),
    Win = maps:get(warning_h, Cfg) * 3600,
    {Placed, Train} = case maps:get(object_layout, Cfg, spread) of
        train -> train(maps:get(objects, Cfg), Win, maps:get(miss0_m, Cfg), T0);
        spread -> {place(maps:get(objects, Cfg), Win, maps:get(miss0_m, Cfg)), []}
    end,
    Growth = float(maps:get(object_sigma_growth_mps, Cfg, 0.0)),
    Objs = [growing(catalogued(O, Sigma), Growth) || O <- Placed],
    _ = Train =/= [] andalso
        [ese_events:emit(neighbour_placed, info, [Id, hd(Train)], #{along_track_m => D, train => true})
         || {Id, D} <- train_offsets(Train)],
    persistent_term:put({?MODULE, pc}, #{sigma => Sigma, decision => maps:get(decision, Cfg, miss),
                                         threshold => float(maps:get(pc_threshold, Cfg, 1.0e-4)),
                                         hard_body_m => float(maps:get(hard_body_m, Cfg, 10.0))}),
    Nbrs = neighbours(maps:get(neighbours, Cfg, none), maps:get(neighbour_km, Cfg, 3.5), Objs, T0),
    [ese_events:emit(neighbour_placed, info, [Id, Sat], #{along_track_m => D}) || {Id, Sat, D} <- Nbrs],
    [ese_events:emit(object_injected, info, [Id], #{target => Sat, tca_s => W, miss0_m => M})
     || #{id := Id, target := Sat, tca_s := W, miss0_m := M} <- Objs],
    persistent_term:put({?MODULE, owners}, maps:get(owners, Cfg, <<"light">>)),
    persistent_term:put({?MODULE, approve_after_s}, maps:get(approve_after_s, Cfg, 120)),
    persistent_term:put({?MODULE, lead_s}, ?LEAD_S),
    persistent_term:put({?MODULE, neighbour_join}, maps:get(neighbour_join, Cfg, agree)),
    ets:delete_all_objects(?AGENTS),
    {reply, ok, snapshot((empty())#{on => true, objects => Objs, t0 => T0, cfg => Cfg, train => Train})};
handle_call(reset, _From, _S) -> ets:delete_all_objects(?AGENTS), {reply, ok, snapshot(empty())};
handle_call(freeze, _From, S) -> {reply, ok, S#{on := false}};
handle_call({at, Now}, _From, #{on := true, cfg := #{repeatable := true}} = S) ->
    {reply, ok, try snapshot(tick_at(Now, S)) catch C:E:St ->
        logger:warning("[swarm_conj] ~p:~p ~p", [C, E, St]), S
    end};
handle_call({at, _}, _From, S) -> {reply, ok, S}.

handle_cast(_, S) -> {noreply, S}.

handle_info(tick, #{cfg := #{repeatable := true}} = S) ->
    erlang:send_after(?TICK_MS, self(), tick),
    {noreply, S};
handle_info(tick, S) ->
    erlang:send_after(?TICK_MS, self(), tick),
    {noreply, try snapshot(tick(S)) catch C:E:St ->
        logger:warning("[swarm_conj] ~p:~p ~p", [C, E, St]), S
    end};
handle_info(_, S) -> {noreply, S}.

%% -- placing the objects ---------------------------------------------------------

%% A train (object_layout train): the first target and satellites on its own orbit
%% 3.5 and 7 km ahead and behind, each managed alone (shell N, no management cluster),
%% each threatened by an object of its own, the passes two minutes apart. Their escapes
%% drift them along the orbit towards one another: each plan sees the others' orbits as
%% they are, not their own escapes planned at the same time. {Objects, TrainIds}.
train(N, W, Miss, T0) ->
    [Base] = place(1, W, Miss),
    Sat = maps:get(target, Base),
    #{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = sat_owner:physics_state(ese:whereis(Sat)),
    Others = [begin
                  {ok, Rn, Vn, _} = swarm_orbit:propagate(R, V, Km * 1000 / swarm_orbit:norm(V)),
                  Id = iolist_to_binary(io_lib:format("trn-~s-~s~.1fkm", [Sat, case Km > 0 of true -> "+"; false -> "" end, Km])),
                  {ok, _} = ese:start_entity(#{id => Id, shell => <<"N">>, plane => 0, cluster => 0, sim_ns => T0,
                                              pos_m => Rn, vel_mps => Vn, mass_kg => M, propellant_kg => P,
                                              battery_wh => 3000.0, temp_k => 290.0}),
                  persistent_term:put({?MODULE, train_offset, Id}, Km * 1000),
                  Id
              end || Km <- [3.5, -3.5, 7.0, -7.0]],
    Ids = [Sat | Others],
    Objs = [begin
                #{pos_m := Rs, vel_mps := Vs, sim_ns := Ts} = sat_owner:physics_state(ese:whereis(Id)),
                Tca = float(W + 120 * (K - 1)),
                {Ro, Vo} = debris({Rs, Vs}, Tca, Miss, 0.9, 1.015, Ts / ?S),
                #{id => iolist_to_binary(io_lib:format("obj-~3..0B", [K])), target => Id, epoch_ns => T0,
                  pos_m => Ro, vel_mps => Vo, tca_s => Tca, miss0_m => Miss}
            end || {K, Id} <- lists:enumerate(lists:sublist(Ids, max(1, min(N, 5))))],
    {Objs, Ids}.

train_offsets([_ | Others]) -> [{Id, persistent_term:get({?MODULE, train_offset, Id}, 0)} || Id <- Others].

%% the train's satellites' least distances from one another, sampled at every tick: the
%% outcome of escapes planned side by side
train_watch(Now, #{train := [_, _ | _] = Ids, events := Evs} = S) ->
    Sts = [{Id, state_at(ese:whereis(Id), Now)} || Id <- Ids],
    Pos = [{Id, maps:get(pos_m, St)} || {Id, St} <- Sts],
    Phase = fun(Id) ->
                Burning = maps:get(active_burn, proplists:get_value(Id, Sts), undefined) =/= undefined,
                P = maps:from_list([{maps:get(object_b, Ev), case Ev of
                                                                 #{return := #{state := R}} -> {return, R};
                                                                 #{response_status := St} -> St
                                                             end}
                                    || Ev <- maps:values(Evs), maps:get(object_a, Ev, undefined) =:= Id]),
                #{phase => P, burning => Burning}
            end,
    Old = maps:get(train_min, S, #{}),
    New = maps:from_list(
            [{{A, B}, case maps:get({A, B}, Old, none) of
                          {D0, _, _} = Keep when D0 =< D -> Keep;
                          _ -> {D, Now, #{A => Phase(A), B => Phase(B)}}
                      end}
             || {A, Ra} <- Pos, {B, Rb} <- Pos, A < B, D <- [swarm_orbit:norm(swarm_orbit:sub(Ra, Rb))]]),
    %% every train satellite and train object relative to the middle (threatened) satellite at
    %% this sample, in its curvilinear frame (x radial, y along-track, z cross-track, metres),
    %% as /formations gives its members: a client draws the train with no propagation of its own
    [{Mid, MidSt} | _] = Sts,
    MidRV = {maps:get(pos_m, MidSt), maps:get(vel_mps, MidSt)},
    Rel = fun(R) -> {X, Y, Z} = swarm_relative:curv_position(MidRV, {R, {0.0, 0.0, 0.0}}), [round3(X), round3(Y), round3(Z)] end,
    S#{train_min => New,
       train_rel => #{reference => Mid, sample_ns => Now,
                      relative => #{satellites => maps:from_list([{Id, Rel(R)} || {Id, R} <- Pos]),
                                    objects => maps:from_list([{Oid, Rel(element(1, at(O, Now)))}
                                                               || #{id := Oid, target := Tg} = O <- maps:get(objects, S, []),
                                                                  lists:member(Tg, Ids)])}}};
train_watch(_, S) -> S.

place(N, W, Miss) ->
    #{sim_ns := Now} = ese_clock:now(),
    Ids = lists:sort([Id || {Id, _} <- ets:tab2list(ese_owners)]),
    Shells = lists:usort([shell(Id) || Id <- Ids]),
    %% the 5th satellite of the first full cluster of each shell, in turn
    Targets = lists:sublist(lists:append([[T] || Sh <- Shells, T <- [target(Sh, Ids)], T =/= none]), N),
    [begin
         #{pos_m := R, vel_mps := V, sim_ns := Ts} = sat_owner:physics_state(ese:whereis(Sat)),
         {Ro, Vo} = debris({R, V}, float(W), Miss, 0.9, 1.015, Ts / ?S),
         #{id => iolist_to_binary(io_lib:format("obj-~3..0B", [K])), target => Sat, epoch_ns => Now,
           pos_m => Ro, vel_mps => Vo, tca_s => W, miss0_m => Miss}
     end || {K, Sat} <- lists:enumerate(Targets)].

%% Satellites on the threatened satellite's own orbit, Km along the track behind
%% and/or ahead of it (+ ahead): an escape drifts the satellite along its orbit, so
%% one of them can be in the way (coordination between clusters). They belong to no
%% management cluster (shell N).
neighbours(none, _, _, _) -> [];
neighbours(Where, Km, Objs, T0) ->
    Sides = case Where of behind -> [-1]; ahead -> [1]; both -> [-1, 1] end,
    [begin
         #{pos_m := R, vel_mps := V, mass_kg := M, propellant_kg := P} = sat_owner:physics_state(ese:whereis(Sat)),
         {ok, Rn, Vn, _} = swarm_orbit:propagate(R, V, Side * Km * 1000 / swarm_orbit:norm(V)),
         Id = iolist_to_binary([<<"nbr-">>, Sat, case Side of -1 -> <<"-behind">>; 1 -> <<"-ahead">> end]),
         {ok, _} = ese:start_entity(#{id => Id, shell => <<"N">>, plane => 0, cluster => 0, sim_ns => T0,
                                     pos_m => Rn, vel_mps => Vn, mass_kg => M, propellant_kg => P,
                                     battery_wh => 3000.0, temp_k => 290.0}),
         {Id, Sat, Side * Km * 1000}
     end || #{target := Sat} <- Objs, Side <- Sides].

%% What the engine knows of an object is its catalogued orbit, with an error: the
%% true orbit shifted along the track (1-sigma Sigma: along-track errors dominate),
%% radially (0.2 Sigma) and across (0.4 Sigma), drawn once per object (fixed by its id).
%% Screening, probability and maneuvers use the catalogued orbit; the true one judges
%% the outcome (true_miss_m). Sigma 0: exact, as before.
catalogued(O, Sigma) when Sigma == 0.0 -> O#{sigma_rtn => {0.0, 0.0, 0.0}};
catalogued(#{id := Id, pos_m := R, vel_mps := V, tca_s := W} = O, Sigma) ->
    S0 = rand:seed_s(exsss, {erlang:phash2(Id), erlang:phash2({Id, 1}), erlang:phash2({Id, 2})}),
    {Er, S1} = rand:normal_s(S0), {Et, S2} = rand:normal_s(S1), {En, _} = rand:normal_s(S2),
    Srtn = {0.2 * Sigma, Sigma, 0.4 * Sigma},
    %% the error is the uncertainty at the encounter (W after the epoch): applied there,
    %% then carried back to the epoch (applied at the epoch, a radial error changes the
    %% period and grows over hours into kilometres along the track)
    {ok, Rw, Vw, _} = swarm_orbit:propagate(R, V, float(W) + Et * Sigma / swarm_orbit:norm(V)),
    {Ur, _, Un} = swarm_relative:frame(Rw, Vw),
    Rwc = swarm_orbit:add(Rw, swarm_orbit:add(swarm_orbit:scale(Er * element(1, Srtn), Ur), swarm_orbit:scale(En * element(3, Srtn), Un))),
    {ok, Rc, V1, _} = swarm_orbit:propagate(Rwc, Vw, -float(W)),
    O#{pos_m := Rc, vel_mps := V1, truth_pos_m => R, truth_vel_mps => V, sigma_rtn => Srtn,
       catalog_error_m => #{radial => Er * element(1, Srtn), along_track => Et * Sigma, normal => En * element(3, Srtn)}}.

%% The catalogue's uncertainty growing with the time to the encounter (parameter
%% object_sigma_growth_mps, g): predicted from t seconds ahead the along-track 1-sigma is
%% sqrt(sigma^2 + (g t)^2), and the catalogued orbit carries an extra along-track error
%% Eg g t (Eg one normal draw per object) that shrinks as the encounter comes, as fresh
%% tracking would make it. With g = 0 the error and its sigma are fixed, as before.
growing(O, G) when G == 0.0 -> O#{growth_mps => 0.0};
growing(#{id := Id} = O, G) ->
    {Eg, _} = rand:normal_s(rand:seed_s(exsss, {erlang:phash2({Id, growth}), 7, 13})),
    O#{growth_mps => G, growth_draw => Eg}.

%% the object's sigma (radial, along-track, normal) predicted Left seconds before its encounter
sigma_rtn(#{sigma_rtn := {Sr, St, Sn}, growth_mps := G}, Left) when G > 0 ->
    {Sr, math:sqrt(St * St + sq(G * max(0.0, Left))), Sn};
sigma_rtn(#{sigma_rtn := S}, _) -> S.

sq(X) -> X * X.

at_truth(#{truth_pos_m := R, truth_vel_mps := V} = O, Now) ->
    at(maps:remove(growth_mps, O#{pos_m := R, vel_mps := V}), Now);
at_truth(O, Now) -> at(O, Now).

%% the collision probability of an event now: from the catalogued object and the
%% satellite at their closest approach, the object's covariance (in its own frame) and
%% the satellite's navigation error added; and the miss that would bring it to the
%% threshold, and the true miss
assess(Sat, Obj, Now, Left) ->
    #{sigma := Sigma, threshold := Thr, hard_body_m := Hbr} = pc_cfg(),
    #{pos_m := R, vel_mps := V} = state_at(ese:whereis(Sat), Now),
    O = at(Obj, Now),
    Win = max(120.0, Left + 600),
    #{tca_s := Tc, miss_m := Miss} = swarm_conjunction:closest({R, V}, O, 0.0, Win, 60.0, Now / ?S),
    %% with exact orbits the true pass is the predicted one (no second prediction: with
    %% the perturbations on, each costs some ten times the two-body one)
    True = case Sigma == 0.0 of
               true -> Miss;
               false -> maps:get(miss_m, swarm_conjunction:closest({R, V}, at_truth(Obj, Now), 0.0, Win, 60.0, Now / ?S))
           end,
    case Sigma == 0.0 of
        true -> #{miss_m => Miss, true_miss_m => True, pc => null, required_miss_m => null};
        false ->
            {ok, Rs, Vs, _} = swarm_orbit:propagate(R, V, Tc),
            {ok, Ro, Vo, _} = swarm_orbit:propagate(element(1, O), element(2, O), Tc),
            Nav = case swarm_nav:sigma(swarm_nav:mode()) of none -> 0.0; #{abs_m := A} -> A end,
            Cov = swarm_pc:add(swarm_pc:cov_rtn({Ro, Vo}, sigma_rtn(Obj, Left)),
                               [[Nav * Nav, 0.0, 0.0], [0.0, Nav * Nav, 0.0], [0.0, 0.0, Nav * Nav]]),
            {_, C2} = swarm_pc:plane({Rs, Vs}, {Ro, Vo}, Cov, x),
            #{miss_m => Miss, true_miss_m => True, pc => swarm_pc:pc({Rs, Vs}, {Ro, Vo}, Cov, Hbr, x),
              required_miss_m => swarm_pc:required_miss(C2, Hbr, Thr),
              object_sigma_along_m => element(2, sigma_rtn(Obj, Left))}
    end.

pc_cfg() -> persistent_term:get({?MODULE, pc}, #{sigma => 0.0, decision => miss, threshold => 1.0e-4, hard_body_m => 10.0}).

shell(Id) -> hd(binary:split(binary:part(Id, 4, byte_size(Id) - 4), <<"-">>)).

target(Sh, Ids) ->
    Mine = [Id || Id <- Ids, shell(Id) =:= Sh],
    ByCl = maps:groups_from_list(fun(Id) -> maps:get(cluster_mgr, sat_owner:status(ese:whereis(Id))) end, Mine),
    case lists:sort([lists:sort(Ms) || {_, Ms} <- maps:to_list(ByCl), length(Ms) >= 5]) of
        [] -> none;
        [Ms | _] -> lists:nth(5, Ms)
    end.

%% At Tca the object is Miss metres radially above the satellite, its velocity the
%% satellite's turned by Angle about the radial and Speed times as fast: an
%% elliptical orbit of another period, so the two meet closely once, not at the
%% same crossing point on every orbit (as an object of the same period would). Placed
%% with the motion the bodies really have (swarm_conjunction:advance/2, the run's
%% perturbations): placed by two-body motion, under J2 an object planned to pass at 3 km
%% passed at 17 to 361 km.
%% (T: the state's simulation time, seconds)
debris({R, V}, Tca, Miss, Angle, Speed, T) ->
    {Rt, Vt0} = swarm_conjunction:advance({R, V}, T, float(Tca)),
    Vt = swarm_orbit:scale(Speed, Vt0),
    U = swarm_orbit:unit(Rt),
    Vo = swarm_orbit:add(swarm_orbit:add(swarm_orbit:scale(math:cos(Angle), Vt),
                                         swarm_orbit:scale(math:sin(Angle), swarm_orbit:cross(U, Vt))),
                         swarm_orbit:scale(swarm_orbit:dot(U, Vt) * (1 - math:cos(Angle)), U)),
    swarm_conjunction:advance({swarm_orbit:add(Rt, swarm_orbit:scale(Miss, U)), Vo}, T + float(Tca), -float(Tca)).

%% -- a pass ---------------------------------------------------------------------------

tick(#{on := false} = S) -> S;
tick(S0) ->
    case catch ese_clock:now() of
        #{sim_ns := Now} -> tick_at(Now, S0);
        _ -> S0
    end.

tick_at(Now, #{last_ns := Last} = S0) ->
    S = train_watch(Now, operator(Now, S0)),
    case Last =:= undefined orelse Now - Last >= ?SCREEN_S * ?S of
        true -> pass(Now, S#{last_ns := Now});
        %% the returns to the slot at every tick, not only with the passes: their burns are
        %% timed (made only every 10 minutes, each came up to 10 minutes late, and the
        %% satellites ended ~114 m from their slots)
        false -> S#{events := returns(Now, maps:get(events, S))}
    end.

eagent_owners() -> persistent_term:get({?MODULE, owners}, <<"light">>) =:= <<"eagent">>.

%% the scripted operator: decides each write an owner agent sent, approve_after_s
%% (simulation time) after it appeared
operator(Now, #{cfg := Cfg, approvals := Seen} = S) ->
    case eagent_owners() of
        false -> S;
        true -> S#{approvals := operator_step(Now, maps:get(approve_after_s, Cfg, 120) * ?S, Seen)}
    end.

%% One round of the scripted operator (also for the formation manager): every write an
%% owner agent sent is approved Delay (ns) after it first appeared. Seen: approval id ->
%% when first seen | done.
operator_step(Now, Delay, Seen) ->
    Pending = [A || A <- catch_list(fun() -> eagent_approvals:list(#{status => pending}) end),
                    maps:get(kind, A) =:= <<"write">>],
    Seen1 = lists:foldl(fun(#{id := Id, instance := I} = A, Acc) ->
        case maps:find(Id, Acc) of
            error ->
                ese_events:emit(approval_requested, info, [I, Id], #{action => action(A)}),
                Acc#{Id => Now};
            {ok, First} when Now - First >= Delay ->
                Res = catch eagent_approvals:decide(Id, approve, <<"operator (scripted)">>,
                                                    <<"satellite-swarm-eagents engine">>),
                bump(I, approved),
                ese_events:emit(approval_decided, info, [I, Id],
                                  #{decision => approve, waited_s => (Now - First) / ?S, result => short(Res)}),
                Acc#{Id => done};
            _ -> Acc
        end end, Seen, Pending),
    Seen1.

action(#{action := #{<<"body">> := B}}) -> B;
action(#{action := A}) -> A;
action(_) -> null.

short(X) ->
    B = iolist_to_binary(io_lib:format("~0p", [X])),
    binary:part(B, 0, min(300, byte_size(B))).

catch_list(F) -> try F() of L when is_list(L) -> L; _ -> [] catch _:_ -> [] end.

pass(Now, #{objects := Objs, events := Evs0, passes := Ps, cfg := Cfg} = S) ->
    T0 = erlang:monotonic_time(millisecond),
    Target = maps:get(target_m, Cfg),
    Horizon = maps:get(warning_h, Cfg) * 3600.0 + 3600.0,
    %% every satellite at the pass's own time: the clock moves while a pass reads
    %% thousands of states (at 600x a minute or more), so each is propagated to Now
    Sats = [{Id, R, V} || {Id, _} <- ets:tab2list(ese_owners), Pid <- [ese:whereis(Id)], is_pid(Pid),
                          #{pos_m := R, vel_mps := V} <- [catch state_at(Pid, Now)]],
    Results = lists:zip(Objs, swarm_conjunction:screen_many(Sats, [at(O, Now) || O <- Objs], Horizon, ?THRESHOLD_M, 60.0, Now / ?S)),
    Evs1 = lists:foldl(fun({#{id := Oid}, {Hits, _}}, E) ->
                           lists:foldl(fun(H, E2) -> screened(Oid, H, Now, Target, E2) end, E, Hits)
                       end, Evs0, Results),
    %% the closest approach is behind: the event keeps its outcome (resolved, escalated, ...)
    %% as response_status, and is marked passed with the miss as it was
    Evs2 = maps:map(fun(_, #{tca_ns := T, history := H, object_a := Sat, object_b := Oid} = Ev) when T < Now ->
                            case maps:get(passed, Ev, false) of
                                true -> Ev;
                                false ->
                                    ese_events:emit(conjunction_passed, info, [Sat, Oid],
                                                      #{miss_distance_m => maps:get(miss_distance_m, Ev),
                                                        outcome => maps:get(response_status, Ev)}),
                                    Ev1 = Ev#{passed => true, history := H ++ [#{status => passed, sim_ns => Now}]},
                                    %% resolved by a maneuver: back to the slot
                                    case Ev of
                                        #{response_status := resolved, references := _} -> Ev1#{return => #{state => pending}};
                                        #{response_status := compromised, references := _} -> Ev1#{return => #{state => pending}};
                                        _ -> Ev1
                                    end
                            end;
                       (_, Ev) -> Ev end, Evs1),
    Evs3 = returns(Now, avoid(Now, Evs2, Objs, Target, Sats)),
    Pass = #{sim_ns => Now, objects => length(Objs), satellites => length(Sats),
             candidates => lists:sum([maps:get(screened, F) || {_, {_, F}} <- Results]),
             narrow_pairs => lists:sum([length(H) || {_, {H, _}} <- Results]),
             events => maps:size(Evs3), wall_ms => erlang:monotonic_time(millisecond) - T0},
    S#{events := Evs3, passes := lists:sublist([Pass | Ps], ?KEEP_PASSES)}.

%% with the run's perturbations (swarm_conjunction:advance/2), as the satellites move
%% and as the object was placed; its drag at the nominal coefficient
at(#{pos_m := R, vel_mps := V, epoch_ns := E, growth_mps := G, growth_draw := Eg, tca_s := W}, Now) when G > 0 ->
    %% the catalogue as it is at Now: the extra along-track error of a prediction from
    %% the encounter's distance in time, the object moved by it along its orbit
    Left = max(0.0, (E + W * ?S - Now) / ?S),
    {R1, V1} = swarm_conjunction:advance({R, V}, E / ?S, (Now - E) / ?S),
    swarm_conjunction:advance({R1, V1}, Now / ?S, Eg * G * Left / swarm_orbit:norm(V1));
at(#{pos_m := R, vel_mps := V, epoch_ns := E}, Now) ->
    swarm_conjunction:advance({R, V}, E / ?S, (Now - E) / ?S).

%% One event per encounter: the same pair passing close again on a later orbit
%% (orbits of nearly the same period meet again) is a new event, numbered.
screened(Oid, #{sat := Sat, tca_s := Tc, miss_m := M, rel_speed_mps := Rv}, Now, Target, E) ->
    Tca = Now + round(Tc * ?S),
    Open = [K || {O, S2, _} = K <- maps:keys(E), O =:= Oid, S2 =:= Sat, not maps:get(passed, maps:get(K, E), false)],
    {Key, Found} = case Open of
        [K | _] -> {K, maps:find(K, E)};
        [] -> {{Oid, Sat, 1 + length([x || {O, S2, _} <- maps:keys(E), O =:= Oid, S2 =:= Sat])}, error}
    end,
    case Found of
        {ok, Ev} ->
            E#{Key := Ev#{tca_ns := Tca, miss_distance_m := M, relative_velocity_mps := Rv, last_sim_ns => Now,
                          risk_class := risk(M, Target)}};
        error ->
            Ev = #{event_id => iolist_to_binary(io_lib:format("~s/~s/~p", [Oid, Sat, element(3, Key)])), object_a => Sat, object_b => Oid,
                   screening_window => [Now, Now + round(3600 * ?S)], tca_ns => Tca, miss_distance_m => M,
                   miss_at_detection_m => M, relative_velocity_mps => Rv, risk_class => risk(M, Target),
                   model_version => <<"two-body; exact positions, no covariance">>, last_sim_ns => Now,
                   response_status => screened, history => [#{status => screened, sim_ns => Now}], attempts => 0},
            ese_events:emit(conjunction_detected, sev(M, Target), [Sat, Oid], #{miss_m => M, tca_ns => Tca}),
            E#{Key => Ev}
    end.

risk(M, T) when M < T -> high;
risk(M, T) when M < 2 * T -> medium;
risk(_, _) -> low.
sev(M, T) when M < T -> warning;
sev(_, _) -> info.

%% -- avoidance --------------------------------------------------------------------------

%% Each event in turn; a maneuver planned for one sees the others as they are by then
%% (keep_tiers/5: a satellite's other passes, kept clear by its escape), through the
%% process dictionary for the length of this call.
avoid(Now, Evs, Objs, Target, Sats) ->
    put({?MODULE, avoiding}, {Objs, Evs}),
    Out = maps:fold(fun(K, Ev, Acc) ->
                        Acc1 = Acc#{K => step(Now, Ev, Objs, Target, Sats)},
                        put({?MODULE, avoiding}, {Objs, Acc1}),
                        Acc1
                    end, Evs, Evs),
    erase({?MODULE, avoiding}),
    Out.

safe_only(Keep) -> [K || #{status := St} = K <- Keep, lists:member(St, [planned, asked, commanded, resolved, compromised])].

%% The passes a maneuver of these satellites must keep clear, in tiers: every open pass
%% of theirs but this event's, then those already made safe (planned, commanded,
%% resolved), then none. Each as swarm_avoid's keep: #{sat, object, rv, target_m}.
keep_tiers(Ids, #{event_id := This}, Now, HorizonS, Target) ->
    case get({?MODULE, avoiding}) of
        {Objs, Evs} ->
            Open = [{St, #{sat => Sat, object => Oid, target_m => Target, status => St,
                           rv => at(hd([O || #{id := I} = O <- Objs, I =:= Oid]), Now)}}
                    || #{event_id := E, object_a := Sat, object_b := Oid, tca_ns := Tca, response_status := St} = Ev
                           <- maps:values(Evs),
                       E =/= This, not maps:get(passed, Ev, false), St =/= escalated, lists:member(Sat, Ids),
                       Tca > Now, Tca < Now + round(HorizonS * ?S)],
            All = [K || {_, K} <- Open],
            Safe = [K || {St, K} <- Open, lists:member(St, [planned, asked, commanded, resolved, compromised])],
            lists:usort(fun(A, B) -> length(A) >= length(B) end, [All, Safe, []]);
        undefined -> [[]]
    end.

step(_, #{passed := true} = Ev, _, _, _) -> Ev;
step(_, #{response_status := escalated} = Ev, _, _, _) -> Ev;
step(Now, #{followers_later := {Dir, [_ | _] = Later}, cluster := Cluster} = Ev, Objs, Target, Sats) ->
    Tried = [{F, case busy_sat(Id) of true -> busy; false -> burn(Id, Cluster, Dir, D) end} || {Id, D} = F <- Later],
    Moved = length([x || {_, {accepted, _}} <- Tried]),
    Still = [F || {F, R} <- Tried, R =:= busy orelse (element(1, R) =/= accepted andalso not permanent(element(2, R)))],
    %% the rest of the event's step, once: those still busy are tried again at the next
    %% tick (going round again here, with nothing changed within the tick, never ended:
    %% a follower with a burn scheduled ahead is busy until it has burned)
    step_event(Now, Ev#{followers_later := {Dir, Still}, followers_moved := maps:get(followers_moved, Ev, 0) + Moved},
               Objs, Target, Sats);
step(Now, Ev, Objs, Target, Sats) -> step_event(Now, Ev, Objs, Target, Sats).

step_event(Now, #{tca_ns := Tca, object_a := Sat, object_b := Oid} = Ev, Objs, Target, _Sats) ->
    Left = (Tca - Now) / ?S,
    Pid = ese:whereis(Sat),
    Busy = (is_pid(Pid) andalso maps:get(active_burn, sat_owner:physics_state(Pid)) =/= undefined)
           orelse (eagent_owners() andalso
                   (ets:member(?AGENTS, Sat)
                    orelse catch_list(fun() -> eagent_approvals:list(#{status => pending, instance => Sat}) end) =/= [])),
    Obj = hd([O || #{id := I} = O <- Objs, I =:= Oid]),
    #{miss_m := Predicted, pc := Pc, true_miss_m := TrueMiss, required_miss_m := Req} = A = assess(Sat, Obj, Now, Left),
    Ev1 = Ev#{miss_distance_m := Predicted, pc => Pc, true_miss_m => TrueMiss, required_miss_m => Req,
              pc_at_detection => maps:get(pc_at_detection, Ev, Pc),
              %% the object's along-track uncertainty this assessment used, and the largest Pc seen
              object_sigma_along_m => case maps:get(object_sigma_along_m, A, null) of null -> null; Sg -> round(Sg) end,
              pc_max => case {Pc, maps:get(pc_max, Ev, null)} of
                            {P1, null} -> P1;
                            {P1, P0} when is_number(P1) -> max(P1, P0);
                            {_, P0} -> P0
                        end},
    %% a maneuvered event is planned again only when 5% short of the target (by
    %% probability: 50% over the threshold), so the small changes from pass to pass do
    %% not set off burns of a few mm/s
    #{decision := Decision, threshold := Thr} = pc_cfg(),
    Short = case {Decision, map_get(response_status, Ev)} of
        {probability, screened} when is_number(Pc) -> Pc > Thr;
        {probability, _} when is_number(Pc) -> Pc > 1.5 * Thr;
        {_, screened} -> Predicted < Target;
        %% a compromise (swarm_avoid: no escape kept the satellite's other passes clear)
        %% is planned again only when 5% short of the compromise itself
        _ when is_map_key(compromise_m, Ev) -> Predicted < min(Target, maps:get(compromise_m, Ev)) * 0.95;
        _ -> Predicted < Target * 0.95
    end,
    if
        not Short, map_get(response_status, Ev) =/= screened ->
            Outcome = case Predicted < Target of
                true when is_map_key(compromise_m, Ev) -> compromised;    %% short of the target, as planned
                _ -> resolved
            end,
            Ev2 = case map_get(response_status, Ev) of
                Outcome -> Ev1;
                _ -> emit_status(Ev1, Outcome, Now)
            end,
            follow(Ev2, Now, Left);
        not Short -> Ev1;                                           %% never needed a maneuver
        Busy -> Ev1;
        Left < ?CUTOFF_S -> emit_status(Ev1, escalated, Now);
        true -> maneuver(Now, Ev1, Obj, case {Decision, Req} of
                                             %% by probability: the miss that brings it under the threshold
                                             {probability, R0} when is_number(R0) -> max(Target, R0);
                                             _ -> Target
                                         end, Left)
    end.

maneuver(Now0, #{object_a := Sat} = Ev, Obj, Target, Left0) ->
    %% planned from the clock's time when this maneuver starts, not the pass's: a pass
    %% plans its events in turn, and with the perturbations on a plan for a cluster of
    %% ten takes up to an hour of simulated time at 600x
    Now = case catch ese_clock:now() of #{sim_ns := T} when T > Now0 -> T; _ -> Now0 end,
    Left = Left0 - (Now - Now0) / ?S,
    Cluster = maps:get(cluster_mgr, sat_owner:status(ese:whereis(Sat))),
    %% the first time the whole cluster moves; later only the satellite that fell short
    %% (a satellite of no management cluster, as a train's, moves alone)
    Members = case maps:get(attempts, Ev) of
        _ when Cluster =:= undefined -> [Sat];
        0 -> lists:sort([Id || {Id, _} <- ets:tab2list(ese_owners),
                               maps:get(cluster_mgr, sat_owner:status(ese:whereis(Id))) =:= Cluster]);
        _ -> [Sat]
    end,
    L = ese_limits:get(),
    States = [{Id, maps:merge(maps:with([pos_m, vel_mps, mass_kg, propellant_kg], state_at(ese:whereis(Id), Now)),
                              #{thrust_n => maps:get(thrust_n, L), isp_s => maps:get(isp_s, L)})} || Id <- Members],
    %% with owner agents the burn starts after the agent's run and the approval:
    %% planned for that start, not corrected after it
    Approval = case eagent_owners() of
        true -> persistent_term:get({?MODULE, approve_after_s}, 120) + ?AGENT_S;
        false -> 0
    end,
    %% where each satellite would be without any maneuver, to bring it back after the pass
    Refs = case maps:find(references, Ev) of
        {ok, R} -> R;
        error -> maps:from_list([{Id, {maps:get(pos_m, St), maps:get(vel_mps, St), Now}} || {Id, St} <- States])
    end,
    %% the satellites the maneuver could bring close (coordination between clusters):
    %% screened against each satellite of the cluster over the window, wide enough
    %% for the drift a maneuver makes
    %% the escape's drift lasts until its return has stopped it: after the pass, the stop
    %% burn, as long as the escape's (at most the longest burn). The neighbours are checked
    %% that far (checked only to half an hour after the pass, an escape carried a satellite
    %% past its neighbour's slot, and its return brought it back to within 5 m of it)
    Horizon = Left + 1800 + maps:get(max_burn_s, ese_safety:policy()),
    Others = neighbours_of(Members, States, Now, Horizon, L),
    %% planned with a 10% margin over the target
    Req = #{sats => States, object => at(Obj, Now), tca_s => Left, target_m => Target * 1.1,
            horizon_s => Horizon, step_s => 60.0, t0_s => Now / ?S,
            keep_tiers => keep_tiers(Members, Ev, Now, Left + 1800, Target),
            join_keep => case keep_tiers([Id || {Id, St} <- Others, is_map(St)], Ev, Now, Left + 1800, Target) of
                             [_All, Safe, []] -> Safe;
                             [OnlyOne, []] -> safe_only(OnlyOne);
                             _ -> []
                         end},
    {Planned, Refused} = joined_plan(Req, Others, Now, Approval, Ev),
    case Planned of
        {{ok, #{direction := Dir, burns := Burns0, dv_mps := Dv} = Plan}, Delay} ->
            %% close approaches the maneuver creates and no one could avoid (the satellites in
            %% the way refused to join): reported with the plan
            NewConj = maps:get(new_conjunctions, Plan, []),
            _ = NewConj =/= [] andalso
                ese_events:emit(conjunction_coordinated, warning, [maps:get(event_id, Ev)],
                                  #{accepted_new_conjunctions => [maps:with([sat, other, miss_m], C) || C <- NewConj]}),
            Yield = maps:get(yield, Plan, []),
            Burns = Burns0 ++ Yield,
            Refs1 = maps:merge(maps:from_list([{Id, {maps:get(pos_m, St), maps:get(vel_mps, St), Now}}
                                               || {Id, St} <- Others, lists:member(Id, [I || #{sat := I} <- Yield])]),
                               Refs),
            [ese_events:emit(conjunction_coordinated, info, [maps:get(event_id, Ev), I], #{joins => true, direction => Dir})
             || #{sat := I} <- Yield],
            [ese_events:emit(conjunction_coordinated, info, [maps:get(event_id, Ev)],
                               #{rejected_direction => D, conflicts => [maps:get(other, C) || C <- Cs]})
             || #{direction := D, conflicts := Cs} <- maps:get(rejected, Plan, [])],
            Ev0 = case maps:find(compromise_m, Plan) of
                {ok, CM} ->
                    ese_events:emit(conjunction_coordinated, warning, [maps:get(event_id, Ev)],
                                    #{compromise_m => round(CM), dropped_worst_m => round(maps:get(dropped_worst_m, Plan, 0.0)),
                                      kept_passes => maps:get(kept_passes, Plan, 0)}),
                    Ev#{compromise_m => CM};
                error -> maps:remove(compromise_m, Ev)
            end,
            Ev1 = emit_status(Ev0#{attempts := maps:get(attempts, Ev) + 1, cluster => Cluster, references => Refs1,
                                  plan => #{direction => Dir, dv_mps => Dv, satellites => length(Members),
                                            delay_s => Delay, neighbours_screened => length(Others),
                                            joined => [I || #{sat := I} <- Yield],
                                            rejected => [D || #{direction := D} <- maps:get(rejected, Plan, [])],
                                            refused_by => Refused,
                                            new_conjunctions => length(NewConj),
                                            kept_passes => maps:get(kept_passes, Plan, 0),
                                            compromise_m => case maps:find(compromise_m, Plan) of
                                                                {ok, CM2} -> round(CM2);
                                                                error -> null
                                                            end,
                                            new_conjunction_min_m => case NewConj of
                                                                         [] -> null;
                                                                         _ -> round(lists:min([M || #{miss_m := M} <- NewConj]))
                                                                     end}},
                              planned, Now),
            %% the threatened satellite first; the rest of the cluster follows once its burn
            %% is accepted (one that cannot burn no longer moves the cluster for nothing)
            Mine = [D || #{sat := Id, duration_s := D} <- Burns, Id =:= Sat],
            Followers = [{Id, D} || #{sat := Id, duration_s := D} <- Burns, Id =/= Sat],
            case eagent_owners() of
                true ->
                    [ask(Sat, Cluster, Dir, D, Left) || D <- Mine],
                    emit_status(Ev1#{followers => {Dir, Followers}}, asked, Now);
                false -> command_first(Ev1, Sat, Cluster, Dir, Mine, Followers, Now)
            end;
        {{error, {no_safe_maneuver, _}}, _} ->
            emit_status(Ev, escalated, Now)
    end.

%% The plan; the satellites in the way of the chosen escape are asked to join it. Their
%% manager agrees (neighbour_join agree, as before) or refuses (refuse): then the plan is
%% made again with them unable to move, and it may have to accept a close approach to
%% them (the farthest an escape allows). {PlanResult, Refused}.
joined_plan(Req, Others, Now, Approval, Ev) ->
    joined_plan(Req, Others, Now, Approval, Ev, persistent_term:get({?MODULE, neighbour_join}, agree), [], 3).

joined_plan(Req, Others, Now, Approval, Ev, Policy, Refused0, K) ->
    Res = plan_ahead(Req#{others => Others}, Now, Approval, 1),
    case {Policy, Res} of
        {refuse, {{ok, #{yield := [_ | _] = Y}}, _}} when K > 0 ->
            Refused = [I || #{sat := I} <- Y],
            [ese_events:emit(conjunction_coordinated, warning, [maps:get(event_id, Ev), I],
                               #{refused => true, reason => neighbour_manager_refused}) || I <- Refused],
            Fixed = [case lists:member(Id, Refused) of
                         true -> {Id, maps:get(pos_m, St), maps:get(vel_mps, St)};
                         false -> O
                     end || {Id, St} = O <- Others, is_map(St)]
                    ++ [O || {_, _, _} = O <- Others],
            joined_plan(Req, Fixed, Now, Approval, Ev, Policy, Refused0 ++ Refused, K - 1);
        _ -> {Res, Refused0}
    end.

%% The plan, its burns starting Lead seconds after Now (and after the owner agents'
%% approval, if any). The satellites are read at Now, but the plan is ready seconds of
%% wall time later: with the perturbations on, at 600x up to an hour of simulated time.
%% Burns started when commanded started that much later than planned and fell short
%% (planned 2.2 km, flown 1.3 to 1.7 km). So they start at a time fixed in the plan,
%% ahead by the lead the last plans needed; a plan ready too late for its own start is
%% made once more, with a longer lead. (An owner agent sends its burn once approved, up
%% to the lead earlier than planned: an earlier burn only widens the miss.)
plan_ahead(Req, Now, Approval, Tries) ->
    Lead = persistent_term:get({?MODULE, lead_s}, ?LEAD_S),
    Res = swarm_avoid:plan(Req#{delay_s => float(Approval + Lead)}),
    Took = case catch ese_clock:now() of #{sim_ns := T} -> max(0, T - Now) / ?S; _ -> 0.0 end,
    persistent_term:put({?MODULE, lead_s}, max(?LEAD_S, 1.5 * Took + 60)),
    case Took > Lead * 0.9 of
        true when Tries > 0 -> plan_ahead(Req, Now, Approval, Tries - 1);
        _ -> {Res, Approval + Lead}
    end.

command_first(Ev1, Sat, Cluster, Dir, Mine, Followers, Now) ->
            Start = Now + round(maps:get(delay_s, maps:get(plan, Ev1)) * ?S),
            Out = [burn(Sat, Cluster, Dir, D, Start) || D <- Mine],
            case Out of
                [{accepted, _} | _] ->
                    Fs = [{{Id, D}, burn(Id, Cluster, Dir, D, Start)} || {Id, D} <- Followers],
                    %% a follower refused for now (a station-keeping burn running, a low
                    %% battery) is commanded again at the next passes
                    Later = [F || {F, {St, Rs}} <- Fs, St =/= accepted, not permanent(Rs)],
                    emit_status(Ev1#{followers_moved => length([x || {_, {accepted, _}} <- Fs]),
                                     followers_later => {Dir, Later},
                                     followers_refused => [#{sat => I, reasons => Rs} || {{I, _}, {St, Rs}} <- Fs,
                                                                                         St =/= accepted]},
                                commanded, Now);
                [{_, Reasons} | _] ->
                    Ev2 = emit_status(Ev1#{last_refusal => Reasons}, rejected, Now),
                    case permanent(Reasons) of
                        true -> emit_status(Ev2, escalated, Now);
                        false -> Ev2
                    end
            end.

%% -- back to the slot after the pass -------------------------------------------------
%%
%% Each satellite that burned for the event (its accepted burns since the
%% detection, from the events) drifts along its orbit at a rate set by its net
%% burn. Three burns, each as long as the net burn: opposite (the drift stops),
%% opposite again (it drifts back), and, once it has drifted back as long as it
%% drifted away, the original direction (it stops in its slot). Then every
%% satellite of the cluster is compared with where it would have been without any
%% maneuver: slot_offset_m.
%%
%% One return per satellite, not per event (a satellite of a train is in several
%% events; each event's return undid all its burns since that event's detection,
%% the same burns twice):
%%   - a return starts only when none of its satellites has another planned pass
%%     still ahead (it would undo that pass's escape);
%%   - the events whose returns are due together for a satellite are merged: the
%%     earliest one returns it, from its earliest detection and slot, and the
%%     others drop it (`return_merged_into`);
%%   - a return burn longer than the Safety Validator's longest is made in pieces,
%%     one after the other (refused as burn_too_long, 33 return burns of 4,083 s
%%     were not made, while the return went on as if they had been);
%%   - a phase moves on only once its burn is accepted: refused for now, it is
%%     tried again at the next tick; refused for good, that satellite's return ends,
%%     reported (`return_failed`).
returns(Now, Evs) ->
    Pending = lists:sort([K || {K, #{return := #{state := pending}}} <- maps:to_list(Evs)]),
    Evs1 = lists:foldl(fun(K, Acc) -> start_return(Now, K, Acc) end, Evs, Pending),
    maps:map(fun(_, #{return := #{state := running}} = Ev) -> return_step(Now, Ev); (_, Ev) -> Ev end, Evs1).

%% the satellites an event moved or plans to move: the threatened one and its references
event_sats(Ev) -> lists:usort([maps:get(object_a, Ev) | maps:keys(maps:get(references, Ev, #{}))]).

detection(#{history := [#{sim_ns := Det} | _]}) -> Det.

start_return(Now, K, Evs) ->
    case maps:get(K, Evs) of
        #{return := #{state := pending}, references := Refs} = Ev when map_size(Refs) > 0 ->
            Ids = maps:keys(Refs),
            Ahead = [K2 || {K2, E2} <- maps:to_list(Evs), K2 =/= K, not maps:get(passed, E2, false),
                           lists:member(maps:get(response_status, E2), [planned, asked, commanded, rejected, resolved, compromised]),
                           lists:any(fun(I) -> lists:member(I, Ids) end, event_sats(E2))],
            case Ahead of
                [_ | _] -> Evs;                                     %% wait: a pass of theirs is still ahead
                [] ->
                    %% the other events due to return the same satellites, merged into this one
                    Others = [{K2, E2} || {K2, #{return := #{state := pending}, references := R2} = E2} <- maps:to_list(Evs),
                                          K2 =/= K, lists:any(fun(I) -> is_map_key(I, R2) end, Ids)],
                    Mine = [{K, Ev} | Others],
                    %% each satellite against its earliest recorded state (its slot without any
                    %% maneuver), undoing the burns started since (by an event's detection: a
                    %% satellite that joined that event's escape later was recorded then, after
                    %% escapes of its own, and its slot came out kilometres off)
                    Refs1 = maps:from_list([{I, hd(lists:keysort(3, [maps:get(I, R) || {_, #{references := R}} <- Mine,
                                                                                         is_map_key(I, R)]))}
                                            || I <- Ids]),
                    Since = maps:map(fun(_, {_, _, T0}) -> T0 end, Refs1),
                    Evs1 = lists:foldl(fun({K2, #{references := R2} = E2}, Acc) ->
                                           R3 = maps:without(Ids, R2),
                                           E3 = E2#{references := R3, return_merged_into => maps:get(event_id, Ev)},
                                           Acc#{K2 := case map_size(R3) of
                                                          0 -> E3#{return := #{state => done}, return_status => returned};
                                                          _ -> E3
                                                      end}
                                       end, Evs, Others),
                    Evs1#{K := begin_return(Now, Ev#{references := Refs1}, Since)}
            end;
        _ -> Evs
    end.

begin_return(Now, #{references := Refs} = Ev, Since) ->
    Burns = [E || #{entity_ids := [Id], sim_time_ns := T, payload := #{type := burn, status := accepted} = P} = E
                    <- ese_events:since(0, [command_decided], 1_000_000), is_map_key(Id, Refs),
                    max(T, maps:get(start_ns, P, T)) >= maps:get(Id, Since)],
    Nets = maps:from_list(
             [{Id, #{sign => Sg, d => abs(Net), tbar => Tbar, phase => 0, next_at => Now}}
              || {Id, Bs} <- maps:to_list(maps:groups_from_list(fun(#{entity_ids := [I]}) -> I end, Burns)),
                 Net <- [lists:sum([sign(maps:get(direction, P)) * maps:get(duration_s, P) || #{payload := P} <- Bs])],
                 abs(Net) >= 1.0,
                 Sg <- [case Net > 0 of true -> 1; false -> -1 end],
                 %% from each burn's start: a burn planned ahead starts after its command was
                 %% accepted (taken from the acceptance, the drift back lasted too long and
                 %% every satellite ended ~114 m past its slot). Weighted with each burn's sign:
                 %% the drift is Net * (t - Tbar) only so (burns in both directions)
                 Tbar <- [lists:sum([sign(maps:get(direction, P)) * max(T, maps:get(start_ns, P, T)) * maps:get(duration_s, P)
                                     || #{sim_time_ns := T, payload := P} <- Bs]) / Net]]),
    note(Ev#{return := #{state => running, t_stop => Now, sats => Nets}, return_status => returning}, returning, Now).

return_step(Now, #{return := #{state := running, sats := Sats} = R, cluster := Cluster, references := Refs} = Ev) ->
    Sats1 = maps:map(fun(Id, X) -> return_sat(Now, Id, Cluster, X) end, Sats),
    case lists:all(fun(#{phase := P}) -> P >= 4 end, maps:values(Sats1)) of
        false -> Ev#{return := R#{sats := Sats1}};
        true ->
            %% compared with an orbit with no maneuvers at all: a satellite that also kept its
            %% altitude (station keeping) is not comparable, and is shown apart
            Det = lists:min([detection(Ev) | [T || {_, {_, _, T}} <- maps:to_list(Refs)]]),
            %% (a burn still running at the detection counts: it changes the orbit after it)
            Other = lists:usort([I || #{entity_ids := [I], sim_time_ns := T, payload := #{duration_s := D}}
                                         <- ese_events:since(0, [procedure_burn], 1_000_000),
                                      T + round(D * ?S) >= Det]),
            Offs = [{Id, offset(Id, Ref, Now)} || {Id, Ref} <- maps:to_list(Refs)],
            Ms = [M || {Id, M} <- Offs, is_number(M), not lists:member(Id, Other)],
            Failed = maps:from_list([{Id, Why} || {Id, #{failed := Why}} <- maps:to_list(Sats1)]),
            note(Ev#{return := R#{state => done, sats := Sats1},
                            slot_offset_m => #{max => case Ms of [] -> null; _ -> lists:max(Ms) end,
                                               mean => case Ms of [] -> null; _ -> lists:sum(Ms) / length(Ms) end,
                                               satellites => maps:from_list(Offs),
                                               other_maneuvers => [I || I <- Other, is_map_key(I, Refs)]},
                            return_failed => Failed,
                            return_status => returned},
                        returned, Now)
    end;
return_step(_, Ev) -> Ev.

%% one satellite's next return burn (or the next piece of it), when due (or up to a minute
%% before: it is commanded to start at its time) and nothing of it is in progress
return_sat(Now, _Id, _Cluster, #{phase := 3, next_at := At} = X) when Now >= At -> X#{phase := 4};
return_sat(Now, Id, Cluster, #{phase := P, next_at := At, sign := Sg, d := D} = X) when P < 3, Now >= At - 60 * ?S ->
    case busy_sat(Id) of
        true -> X;
        false ->
            Dir = case P of 2 -> dir(Sg); _ -> dir(-Sg) end,
            Left = maps:get(left, X, D),
            Piece = min(Left, float(maps:get(max_burn_s, ese_safety:policy())) - 1.0),
            Start = max(Now, At),
            case order(Id, Cluster, Dir, Piece, Start) of
                {refused, Reasons} ->
                    case permanent(Reasons) of
                        true -> X#{phase := 4, failed => Reasons};
                        false -> X                                  %% tried again at the next tick
                    end;
                accepted ->
                    First = maps:get(first, X, Start),
                    case Left - Piece of
                        More when More > 0.5 ->
                            %% the next piece once this one has ended
                            X#{left => More, first => First, next_at := Start + round(Piece * ?S)};
                        _ ->
                            next_phase(P, Now, Id, maps:without([left, first], X), First, D)
                    end
            end
    end;
return_sat(_, _, _, X) -> X.

%% the phase after the burn that started at First (its pieces one after the other)
next_phase(0, _Now, Id, X, First, D) ->
    %% the drift back starts a whole number of orbits after the burns that started the
    %% drift: then the four burns' oscillations (each leaves an ellipse ~4 dv/n along the
    %% track) cancel. Started as soon as the stop had ended, the satellites came back to
    %% some 50 m from their slots.
    T1 = First + round((D + 120) * ?S),
    Per = round(period(Id) * ?S),
    Tb = round(maps:get(tbar, X)),
    X#{phase := 1, t_stop0 => First, next_at := Tb + Per * ceil((T1 - Tb) / Per)};
next_phase(1, Now, _Id, X, First, _D) ->
    %% drift back as long as it drifted away (from the burns' mean time to the stop)
    Away = maps:get(t_stop0, X, Now) - maps:get(tbar, X),
    X#{phase := 2, next_at := First + round(max(0, Away))};
next_phase(2, _Now, _Id, X, First, D) ->
    X#{phase := 3, next_at := First + round((D + 120) * ?S)}.

period(Id) ->
    #{pos_m := R, vel_mps := V} = sat_owner:physics_state(ese:whereis(Id)),
    A = -swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)),
    2 * math:pi() * math:sqrt(A * A * A / swarm_orbit:mu()).

%% accepted | {refused, Reasons}. With owner agents the agent is asked and decides later
%% (its approval): taken as accepted here.
order(Id, Cluster, Dir, D, At) ->
    case eagent_owners() of
        true -> _ = ask(Id, Cluster, Dir, D, 0, <<"the debris object has passed; to bring the satellite back to its slot">>),
                accepted;
        false -> case burn(Id, Cluster, Dir, D, At) of
                     {accepted, _} -> accepted;
                     {_, Reasons} -> {refused, Reasons}
                 end
    end.

busy_sat(Id) ->
    Pid = ese:whereis(Id),
    (is_pid(Pid) andalso maps:get(active_burn, sat_owner:physics_state(Pid)) =/= undefined)
        orelse (eagent_owners() andalso
                (ets:member(?AGENTS, Id)
                 orelse catch_list(fun() -> eagent_approvals:list(#{status => pending, instance => Id}) end) =/= [])).

%% how far the satellite is from where it would have been without any maneuver
offset(Id, {R0, V0, T0}, Now) ->
    case ese:whereis(Id) of
        undefined -> null;
        Pid ->
            #{pos_m := R} = state_at(Pid, Now),
            %% where it would be without the maneuver: perturbed as the satellite is
            Dt = (Now - T0) / ?S,
            {ok, Rr0, Vr0, _} = swarm_orbit:propagate(R0, V0, Dt),
            {Rr, _} = swarm_perturb:perturb(swarm_perturb:enabled(), Id, {R0, V0}, {Rr0, Vr0}, Dt, T0 / ?S),
            swarm_orbit:norm(swarm_orbit:sub(R, Rr))
    end.

sign(prograde) -> 1;
sign(retrograde) -> -1;
sign(<<"prograde">>) -> 1;
sign(_) -> -1.
dir(1) -> prograde;
dir(_) -> retrograde.

%% owner agents: the rest of the cluster asked once the threatened satellite's burn has worked
follow(#{followers := {Dir, [_ | _] = Fs}, cluster := Cluster} = Ev, Now, Left) ->
    [ask(Id, Cluster, Dir, D, Left) || {Id, D} <- Fs],
    note(Ev#{followers := {Dir, []}, followers_moved => length(Fs)}, followers_asked, Now);
follow(Ev, _, _) -> Ev.

%% the cluster manager asks the satellite's eagent to make its part of the plan
ask(Id, Cluster, Dir, D, Left) ->
    ask(Id, Cluster, Dir, D, Left, iolist_to_binary(io_lib:format(
        "a debris object will pass close to the cluster in ~.1f hours", [Left / 3600]))).

ask(Id, Cluster, Dir, D, _Left, Why) ->
    ets:insert(?AGENTS, {Id, running}),
    Msg = iolist_to_binary(io_lib:format(
        "CONJUNCTION sat=~s cluster=~s: ~s. "
        "The cluster manager's plan for this satellite: burn direction=~s duration_s=~.2f, as soon as possible. "
        "Check that the satellite can make it (battery, propellant) and send the burn command.",
        [Id, Cluster, Why, Dir, D])),
    Conv = iolist_to_binary(io_lib:format("conj-~p", [erlang:unique_integer([positive])])),
    spawn(fun() ->
        T0 = erlang:monotonic_time(millisecond),
        Res = catch eagent_chat:chat(Id, Msg, #{requester => <<"cluster-manager">>, conversation => Conv}),
        Run = #{wall_ms => erlang:monotonic_time(millisecond) - T0, answer => answer(Res), tools => tools(Res),
                sim_ns => case catch ese_clock:now() of #{sim_ns := T} -> T; _ -> null end},
        Old = case ets:lookup(?AGENTS, {runs, Id}) of [{_, Rs}] -> Rs; [] -> [] end,
        ets:insert(?AGENTS, {{runs, Id}, lists:sublist([Run | Old], 5)}),
        bump(Id, agent_runs),
        ets:delete(?AGENTS, Id),
        ese_events:emit(agent_run, info, [Id], Run)
    end).

answer({ok, #{reply := R}}) when is_binary(R) -> binary:part(R, 0, min(600, byte_size(R)));
answer(X) -> short(X).

tools({ok, #{phase_trace := Ph}}) ->
    [T || #{phase := E, data := #{steps := Steps}} <- Ph, E =:= execute orelse E =:= <<"execute">>, #{tool := T} <- Steps];
tools(_) -> [].

%% a burn starting at once, or at Start (sim ns; the satellite starts it when its clock
%% gets there, at once if it is there already)
burn(Id, Cluster, Dir, D) -> burn(Id, Cluster, Dir, D, 0).

burn(Id, Cluster, Dir, D, Start) ->
    Pid = ese:whereis(Id),
    #{state_version := V, manager_epoch := E, sim_ns := Now} = St = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("avoid-~s-~p", [Id, erlang:unique_integer([positive])])),
    %% a neighbour that joins a maneuver is commanded by its own manager (it agrees: no
    %% negotiation or refusal is modelled)
    Src = case maps:get(cluster_mgr, St, undefined) of undefined -> Cluster; Own -> Own end,
    case sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn, source_id => Src,
                                  source_epoch => E, expected_state_version => V, deadline_sim_ns => max(Now, Start) + 600 * ?S,
                                  payload => #{direction => Dir, duration_s => D, start_ns => max(Now, Start)}}) of
        {Status, Out} -> {Status, maps:get(reason_codes, Out, [])}
    end.

%% the other satellites that pass within 20 km of the cluster in the window, with
%% their states (for the planner: the maneuver must not bring the cluster close to
%% them, and those in the way may join it)
neighbours_of(Members, States, Now, Horizon, L) ->
    All = [{Id, R, V} || {Id, _} <- ets:tab2list(ese_owners), not lists:member(Id, Members),
                         Pid <- [ese:whereis(Id)], is_pid(Pid), #{pos_m := R, vel_mps := V} <- [catch state_at(Pid, Now)]],
    %% all the cluster's satellites in one screening: each other satellite's trajectory
    %% computed once (one screening per member took seconds with the perturbations on)
    Near = lists:usort([I || {Hits, _} <- swarm_conjunction:screen_many(
                                             All, [{maps:get(pos_m, St), maps:get(vel_mps, St)} || {_, St} <- States],
                                             Horizon, 20000.0, 60.0, Now / ?S),
                             #{sat := I} <- Hits]),
    [{Id, maps:merge(maps:with([pos_m, vel_mps, mass_kg, propellant_kg], state_at(ese:whereis(Id), Now)),
                     #{thrust_n => maps:get(thrust_n, L), isp_s => maps:get(isp_s, L)})} || Id <- Near].

permanent(Reasons) ->
    lists:any(fun(R) -> lists:member(R, [propulsion_fault, delta_v_exceeds_limit, burn_too_long, propellant_reserve]) end,
              Reasons).

%% the satellite's state propagated (coasting) from its own time to Now
state_at(Pid, Now) ->
    #{pos_m := R, vel_mps := V, sim_ns := T} = St = sat_owner:physics_state(Pid),
    Dt = (Now - T) / ?S,
    {ok, R1a, V1a, _} = swarm_orbit:propagate(R, V, Dt),
    {R1, V1} = swarm_perturb:perturb(swarm_perturb:enabled(), maps:get(sat_id, St, null), {R, V}, {R1a, V1a}, Dt, T / ?S),
    St#{pos_m := R1, vel_mps := V1, sim_ns := Now}.


emit_status(#{history := H, object_a := Sat, object_b := Oid} = Ev, St, Now) ->
    ese_events:emit(list_to_atom("conjunction_" ++ atom_to_list(St)),
                      case St of escalated -> critical; rejected -> warning; _ -> info end,
                      [Sat, Oid], maps:with([miss_distance_m, tca_ns, plan, last_refusal], Ev)),
    Ev#{response_status := St, history := H ++ [#{status => St, sim_ns => Now}]}.

%% A step after the outcome (the followers asked, the return to the slot): in the
%% history and as an event, while response_status keeps the outcome (resolved).
note(#{history := H, object_a := Sat, object_b := Oid} = Ev, What, Now) ->
    ese_events:emit(list_to_atom("conjunction_" ++ atom_to_list(What)), info, [Sat, Oid],
                      maps:with([slot_offset_m, followers_moved], Ev)),
    Ev#{history := H ++ [#{status => What, sim_ns => Now}]}.

%% what the interface serves: no internals; distances and speeds to the millimetre
public(Ev) ->
    E = maps:without([last_sim_ns, attempts, references, return, followers, followers_later], Ev),
    maps:map(fun(K, V) when is_float(V), (K =:= miss_distance_m orelse K =:= miss_at_detection_m
                                           orelse K =:= relative_velocity_mps orelse K =:= true_miss_m
                                           orelse K =:= required_miss_m) -> round3(V);
                (slot_offset_m, #{} = O) ->
                     maps:map(fun(satellites, M) -> maps:map(fun(_, X) -> round3(X) end, M);
                                 (_, X) -> round3(X) end, O);
                (plan, #{} = P) -> maps:map(fun(_, X) -> round3(X) end, P);
                (_, V) -> V
             end, E).

round3(X) when is_float(X) -> round(X * 1000) / 1000;
round3(X) -> X.

count_by(F, L) -> lists:foldl(fun(X, M) -> maps:update_with(F(X), fun(C) -> C + 1 end, 1, M) end, #{}, L).
