%% swarm_runs.erl
%% Runs of the engine, for the visualisation interface: one at a time on this
%% host (the memory guard, and the client's "one heavy run at a time").
%%
%%   start(Body)            scenario and parameters -> {ok, Run} | {error, Code, Reason}
%%   pause/1 resume/1 stop/1
%%   list/0 get/1 scenarios/0
%%   sats/0                 the latest snapshot of every satellite
%%   series/0               the run's time series (one point per sample)
%%
%% A run is provisioned by a worker process (it takes seconds at 10,000), then
%% its clock runs at `rate` times wall time. Every sample_ms a sampler reads every
%% satellite (in parallel) into a snapshot table, and adds a point to the series:
%% population by lifecycle, alerts, burns, propellant used, commands and the
%% Safety Validator's reasons (from the events), node figures. Stopping takes a
%% last snapshot, stops the clock and the swarm (freeing its memory) and keeps the
%% snapshot, series and events readable until the next run starts.
-module(swarm_runs).
-behaviour(gen_server).

-export([start_link/0, start/1, pause/1, resume/1, stop/1, list/0, get/1, scenarios/0, sats/0, series/0,
         current/0]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2, terminate/2]).

-define(SATS, swarm_api_sats).
-define(KEEP_POINTS, 10_000).
-define(STEP_NS, 30_000_000_000).
-define(ACTIVE, [created, running, paused, stopping]).
-define(LIFECYCLES, [provisioned, initializing, active, degraded, safe_hold, retiring, disposed, failed]).

start_link() -> gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

start(Body) -> gen_server:call(?MODULE, {start, Body}, 30_000).
pause(Id) -> gen_server:call(?MODULE, {control, Id, pause}, 30_000).
resume(Id) -> gen_server:call(?MODULE, {control, Id, resume}, 30_000).
stop(Id) -> gen_server:call(?MODULE, {control, Id, stop}, 120_000).
list() -> gen_server:call(?MODULE, list).
get(Id) -> gen_server:call(?MODULE, {get, Id}).
current() -> gen_server:call(?MODULE, current).
series() -> gen_server:call(?MODULE, series).
sats() -> ets:tab2list(?SATS).

-define(EAGENT_MAX, 10_000).

scenarios() ->
    Max = swarm_api_app:setting(max_population, "SWARM_API_MAX_POPULATION"),
    Owners = case swarm_api_app:eagent() of
        true -> #{owners => #{default => <<"light">>, values => [<<"light">>, <<"eagent">>],
                              description => <<"eagent: every satellite and cluster also has a full eagent instance as its "
                                               "owner agent (at most 10,000 satellites)">>},
                  approve_after_s => #{default => 120, min => 0, max => 86400,
                                       description => <<"the scripted operator approves an owner agent's command this many "
                                                        "simulated seconds after it is requested">>}};
        false -> #{}
    end,
    SK = #{station_keeping => #{default => false, values => [true, false],
                                description => <<"each plane holds its provisioned altitude within 0.5 km: the satellites' "
                                                 "station-keeping procedure, through the Safety Validator">>},
           navigation => #{default => <<"exact">>, values => [<<"exact">>, <<"dgnss">>, <<"gnss">>],
                           description => <<"what the managers know of the satellites' states: exact, or with "
                                            "navigation errors (synthetic; dgnss relative 0.1 m and 0.1 mm/s, gnss "
                                            "relative 1 m and 1 mm/s); the report measures the true states">>},
           perturbations => #{default => <<"none">>, values => [<<"none">>, <<"j2">>, <<"j2_drag">>, <<"zonal">>, <<"zonal_drag">>,
                                                                 <<"geopotential">>, <<"geopotential_drag">>],
                              description => <<"beyond two-body motion: j2, the Earth's flattening (the full J2 force, about "
                                               "the J2000 axis); zonal, J2, J3 and J4 about the Earth's pole of the run's "
                                               "epoch (closer to reality: fidelity-orekit.md); geopotential, the Earth's "
                                               "gravity field to degree and order 8 (EIGEN-6S) with the Earth's rotation, "
                                               "from PQCF (closest to reality: about 2 m a day from Orekit's same field); "
                                               "_drag adds atmospheric drag "
                                               "(exponential atmosphere; each satellite's ballistic coefficient within "
                                               "+-10%)">>},
           layout => #{default => <<"default">>, values => [<<"default">>, <<"starlink-2026-12-08">>],
                       description => <<"the constellation's shells: default, eSE's six shells (29 to 99 degrees, 550 to "
                                        "1,000 km), the satellites shared evenly; starlink-2026-12-08, the Starlink "
                                        "constellation's groups as the public catalogue showed them on 8 December 2026 "
                                        "(43, 53, 70 and 97.5 degrees, 350 to 480 km, each with its share of the "
                                        "satellites: docs/results/starlink-baseline.md), scaled to population">>},
           repeatable => #{default => true, values => [true, false],
                           description => <<"the formation and conjunction managers act after each simulation step, "
                                            "at its time, while the clock waits: the same parameters give the same "
                                            "run (with owner agents of the real or stand-in model, only up to them). "
                                            "Otherwise they act every half second of wall time, at whatever "
                                            "simulated time it is, and the clock never waits for them">>}},
    [#{scenario_id => <<"constellation">>,
       description => <<"The constellation in its shells, planes and clusters of 10, one owner per satellite, "
                        "the clock at `rate` times wall time: orbits, power, thermal, alerts.">>,
       params => maps:merge(maps:merge(Owners, SK),
                  #{population => #{default => 1000, min => 10, max => Max},
                   rate => #{default => 60, min => 1, max => 3600, unit => <<"simulation seconds per wall second">>},
                   planes_per_shell => #{default => 72, min => 1, max => 72},
                   alt_jitter_km => #{default => 0.0, min => 0.0, max => 20.0}})},
     #{scenario_id => <<"collision">>,
       description => <<"The constellation, and debris objects placed to pass miss0_m from chosen satellites "
                        "warning_h ahead. The engine screens every 10 simulated minutes; for a pass below target_m "
                        "the satellite's cluster manager plans one maneuver for the cluster and commands the burns, "
                        "each through the Safety Validator; unresolved ones are escalated. Exact positions, no covariance.">>,
       params => maps:merge(maps:merge(Owners, SK),
                 #{population => #{default => 1000, min => 10, max => Max},
                   rate => #{default => 60, min => 1, max => 3600, unit => <<"simulation seconds per wall second">>},
                   planes_per_shell => #{default => 12, min => 1, max => 72},
                   alt_jitter_km => #{default => 0.0, min => 0.0, max => 20.0},
                   objects => #{default => 1, min => 1, max => 6},
                   warning_h => #{default => 24, min => 1, max => 48},
                   miss0_m => #{default => 200.0, min => 10.0, max => 5000.0},
                   target_m => #{default => 2000.0, min => 500.0, max => 10000.0},
                   object_layout => #{default => <<"spread">>, values => [<<"spread">>, <<"train">>],
                                      description => <<"spread: one object per shell, far apart; train: a satellite and "
                                                       "four more on its orbit 3.5 and 7 km ahead and behind, each "
                                                       "managed alone and threatened by its own object (objects of "
                                                       "them, passes two minutes apart): escapes planned side by side">>},
                   neighbour_join => #{default => <<"agree">>, values => [<<"agree">>, <<"refuse">>],
                                       description => <<"what the manager of a satellite in the way of an escape "
                                                        "answers when asked to join it: refuse makes the threatened "
                                                        "cluster plan again without it, accepting the farthest close "
                                                        "approach an escape allows if it must">>},
                   neighbours => #{default => <<"none">>, values => [<<"none">>, <<"behind">>, <<"ahead">>, <<"both">>],
                                   description => <<"satellites on each threatened satellite's own orbit, neighbour_km "
                                                    "along the track: an escape drifts the satellite along its orbit, so "
                                                    "the maneuver must not bring it close to them (coordination between "
                                                    "clusters); one in the way of every escape joins it">>},
                   neighbour_km => #{default => 3.5, min => 2.0, max => 50.0},
                   object_sigma_m => #{default => 0.0, min => 0.0, max => 5000.0,
                                       description => <<"how well the objects' orbits are known (1-sigma along the track; "
                                                        "0.2 of it radially, 0.4 across): the engine screens and plans with a "
                                                        "catalogued orbit with such an error; 0: exact">>},
                   object_sigma_growth_mps => #{default => 0.0, min => 0.0, max => 1.0,
                                                description => <<"how fast the along-track uncertainty grows with "
                                                                 "the time to the encounter (m per second of lead): "
                                                                 "predicted t seconds ahead, 1-sigma sqrt(sigma^2 + "
                                                                 "(g t)^2), and the catalogued orbit's error shrinks as "
                                                                 "the encounter comes, as fresh tracking would; 0: fixed">>},
                   decision => #{default => <<"miss">>, values => [<<"miss">>, <<"probability">>],
                                 description => <<"maneuver when the predicted miss is below target_m, or when the "
                                                  "collision probability is above pc_threshold">>},
                   pc_threshold => #{default => 1.0e-4, min => 1.0e-8, max => 1.0e-2},
                   hard_body_m => #{default => 10.0, min => 1.0, max => 100.0,
                                    description => <<"the two bodies' combined radius">>}})},
     #{scenario_id => <<"formation">>,
       description => <<"The constellation, and formations of satellites keeping relative orbits around a reference "
                        "satellite (helices: radial and cross-track motions a quarter orbit apart), each in a plane of its "
                        "own at 600 km, independent of the management clusters. Once an orbit the formation's manager "
                        "corrects every member with along-track and normal burns, through the Safety Validator.">>,
       params => maps:merge(Owners, #{population => #{default => 1000, min => 10, max => Max},
                   rate => #{default => 60, min => 1, max => 3600, unit => <<"simulation seconds per wall second">>},
                   planes_per_shell => #{default => 72, min => 1, max => 72},
                   alt_jitter_km => #{default => 0.0, min => 0.0, max => 20.0},
                   perturbations => maps:get(perturbations, SK),
                   navigation => maps:get(navigation, SK),
                   repeatable => maps:get(repeatable, SK),
                   layout => maps:get(layout, SK),
                   formations => #{default => 1, min => 1, max => 200},
                   members => #{default => 9, min => 2, max => 20},
                   shape => #{default => <<"line">>, values => [<<"line">>, <<"ring">>]},
                   disturbance => #{default => true, values => [true, false],
                                    description => <<"a thruster misfire on one member of the first formation, two orbits in">>},
                   chief_failure_at_s => #{default => 0, min => 0, max => 31536000,
                                           description => <<"simulated seconds after the start when the first "
                                                            "formation's reference loses its propulsion; the manager "
                                                            "finds it from the telemetry and makes the member nearest "
                                                            "the centre the reference; 0: never">>},
                   relocate_at_s => #{default => 0, min => 0, max => 31536000,
                                      description => <<"simulated seconds after the start when every formation moves "
                                                       "along its orbit; 0: never">>},
                   relocate_km => #{default => 5.0, min => -50.0, max => 50.0,
                                    description => <<"how far, along the track (+ ahead)">>},
                   relocate_orbits => #{default => 24, min => 4, max => 200,
                                        description => <<"how long the move takes">>},
                   reshape_at_s => #{default => 0, min => 0, max => 31536000,
                                     description => <<"simulated seconds after the start when every formation changes "
                                                      "shape; 0: never">>},
                   reshape_to => #{default => <<"ring">>, values => [<<"line">>, <<"ring">>]},
                   reshape_orbits => #{default => 36, min => 6, max => 200,
                                       description => <<"how long the change takes (shorter ones need longer burns "
                                                        "than the safety rules allow, or come too close)">>}})}].

%% -- gen_server ------------------------------------------------------------------

init([]) ->
    process_flag(trap_exit, true),
    ets:new(?SATS, [named_table, public, set, {read_concurrency, true}]),
    ok = ese_events:init(),
    Ms = swarm_api_app:setting(sample_ms, "SWARM_API_SAMPLE_MS"),
    erlang:send_after(Ms, self(), sample),
    %% the runs kept on disk (swarm_run_store), newest first
    Stored = lists:sublist(lists:sort(fun(A, B) -> maps:get(created_wall, A) >= maps:get(created_wall, B) end,
                                      swarm_run_store:list()), 50),
    {ok, #{run => undefined, history => Stored, series => [], worker => undefined, sample_ms => Ms,
           counts => #{}, seq => 0, base => #{}}}.

handle_call({start, _}, _From, #{run := #{state := St}} = S) when St =/= stopped, St =/= failed ->
    {reply, {error, 409, run_active}, S};
handle_call({start, Body}, _From, S) ->
    case control_enabled() of
        false -> {reply, {error, 403, control_disabled}, S};
        true ->
            case params(Body) of
                {error, Why} -> {reply, {error, 400, Why}, S};
                {ok, Scenario, P} ->
                    Id = run_id(S),
                    Run = #{run_id => Id, scenario_id => Scenario, state => created, params => P,
                            created_wall => iso_now(), population_target => maps:get(population, P),
                            config_hash => hash(#{scenario => Scenario, params => P}), seed => maps:get(seed, P, 0),
                            reference_epoch_utc => <<"2027-01-01T00:00:00Z">>},
                    ets:delete_all_objects(?SATS),
                    ese_events:clear(),
                    Self = self(),
                    ok = swarm_conj:reset(),
                    ok = swarm_formations:reset(),
                    W = spawn_link(fun() -> Self ! {provisioned, Id, provision(Id, Scenario, P)} end),
                    {reply, {ok, Run}, S#{run := Run, history := archive(S), series := [], worker := W,
                                          counts := #{}, seq => 0, base := #{}}}
            end
    end;
handle_call({control, Id, Op}, _From, #{run := #{run_id := Id, state := St} = Run} = S) ->
    case {control_enabled(), Op, St} of
        {false, _, _} -> {reply, {error, 403, control_disabled}, S};
        {_, pause, running} -> ok = ese_clock:pause(), reply_state(Run#{state := paused}, S);
        {_, resume, paused} -> ok = ese_clock:run(), reply_state(Run#{state := running}, S);
        {_, stop, X} when X =:= running; X =:= paused ->
            S1 = sample(S),
            _ = catch ese_clock:pause(),
            ok = swarm_conj:freeze(),
            ok = swarm_formations:freeze(),
            Stopped = Run#{state := stopped, stopped_wall => iso_now(), sim_time_ns => last_sim(S1)},
            %% marked stored once its files are written: without it, a stopped run read from
            %% memory after the next run started answered 410 not_kept until a restart
            Kept = case catch swarm_run_store:save(Stopped, parts(Stopped, S1)) of
                       ok -> Stopped#{stored => true};
                       _ -> Stopped
                   end,
            %% an owner agent's command still waiting when the run stops is withdrawn
            _ = swarm_api_app:eagent() andalso
                [catch eagent_approvals:decide(maps:get(id, A), reject, <<"operator">>, <<"run stopped">>)
                 || A <- eagent_approvals:list(#{status => pending})],
            _ = catch ese_clock:stop(),
            ese_events:emit(run_stopped, info, [Id], #{}),
            _ = application:stop(swarm),
            reply_state(Kept, S1);
        _ -> {reply, {error, 409, {not_allowed_in_state, St}}, S}
    end;
handle_call({control, _, _}, _From, S) ->
    {reply, {error, 404, unknown_run}, S};
handle_call(list, _From, #{run := R, history := H} = S) ->
    Live = case R of
        #{state := St} when St =:= running; St =:= paused ->
            [public(R#{sim_time_ns => case catch ese_clock:now() of #{sim_ns := T} -> T; _ -> null end})];
        undefined -> [];
        _ -> [public(R)]
    end,
    {reply, Live ++ [public(X) || X <- H], S};
handle_call({get, Id}, _From, #{run := R, history := H} = S) ->
    {reply, case [X || #{run_id := I} = X <- [R | H], X =/= undefined, I =:= Id] of
                [X | _] -> {ok, X};
                %% older than the runs kept in memory (the last 20): from the files
                [] -> case [X || #{run_id := I} = X <- swarm_run_store:list(), I =:= Id] of
                          [X | _] -> {ok, X};
                          [] -> not_found
                      end
            end, S};
handle_call(current, _From, #{run := R} = S) -> {reply, R, S};
handle_call(series, _From, #{series := Se} = S) -> {reply, lists:reverse(Se), S}.

handle_cast(_, S) -> {noreply, S}.

%% the engine stops with a run going: the run is kept as interrupted
terminate(_, #{run := #{state := St} = Run} = S) when St =:= running; St =:= paused ->
    R = Run#{state := interrupted, stopped_wall => iso_now(), sim_time_ns => last_sim(S)},
    _ = catch swarm_run_store:save(R, parts(R, S)),
    ok;
terminate(_, _) -> ok.

%% what is kept of a run: its report, series, last snapshot, events, conjunctions
parts(Run, #{series := Se}) ->
    Series = lists:reverse(Se),
    #{report => catch swarm_api_h:report(Run, Series),
      series => Series,
      sats => ets:tab2list(?SATS),
      events => ese_events:since(0, all, 1_000_000),
      formations => catch_list(fun() -> swarm_formations:list() end),
      conjunctions => #{events => catch_list(fun() -> swarm_conj:events(0) end),
                        passes => catch_list(fun() -> swarm_conj:passes() end),
                        objects => catch_list(fun() -> swarm_conj:objects() end),
                        %% object_layout train: its least distances and its last sample (relative
                        %% positions), so a stored run's close-up still has them
                        train => case catch swarm_conj:train() of #{} = T -> T; _ -> null end}}.

handle_info({provisioned, Id, Result}, #{run := #{run_id := Id} = Run} = S) ->
    case Result of
        {ok, Info} ->
            ese_events:emit(run_started, info, [Id], Info),
            {noreply, sample(S#{run := maps:merge(Run#{state := running}, Info), worker := undefined})};
        {error, Why} ->
            {noreply, S#{run := Run#{state := failed, error => fmt(Why)}, worker := undefined}}
    end;
handle_info({provisioned, _, _}, S) -> {noreply, S};
handle_info(sample, #{sample_ms := Ms, run := Run} = S) ->
    S1 = case Run of
        #{state := St} when St =:= running; St =:= paused -> sample(S);
        _ -> S
    end,
    erlang:send_after(Ms, self(), sample),
    {noreply, S1};
handle_info({'EXIT', W, Why}, #{worker := W, run := Run} = S) when Why =/= normal ->
    {noreply, S#{run := Run#{state := failed, error => fmt(Why)}, worker := undefined}};
handle_info(_, S) -> {noreply, S}.

%% -- provisioning ------------------------------------------------------------------

provision(Id, Scenario, #{population := N, rate := Rate, planes_per_shell := Pl, alt_jitter_km := J} = P) ->
    try
        _ = application:stop(swarm),
        Eagent = maps:get(owners, P, <<"light">>) =:= <<"eagent">>,
        application:set_env(ese, eagent_owners, Eagent),
        application:set_env(swarm, perturbations, binary_to_atom(maps:get(perturbations, P, <<"none">>))),
        %% the Earth's pole at the run's reference epoch (for zonal)
        swarm_perturb:set_epoch(epoch_after_j2000(<<"2027-01-01T00:00:00Z">>)),
        application:set_env(swarm, navigation, binary_to_atom(maps:get(navigation, P, <<"exact">>))),
        case Eagent of
            true -> application:set_env(ese, eagent_device_api, <<"http://127.0.0.1:18492/sats">>);
            false -> application:unset_env(ese, eagent_device_api)
        end,
        {ok, _} = application:ensure_all_started(swarm),
        erlang:garbage_collect(),
        M0 = erlang:memory(total),
        T0 = erlang:monotonic_time(millisecond),
        Layout = case maps:get(layout, P, <<"default">>) of
            <<"default">> -> #{};
            L -> #{shells => swarm_provision:layout(L, N)}
        end,
        {ok, Prov} = swarm_provision:run(Layout#{target => N, planes_per_shell => Pl, alt_jitter_km => J}),
        Repeatable = maps:get(repeatable, P, true) =:= true,
        OnStep = case Repeatable of
            true -> [{swarm_formations, at, []} || Scenario =:= <<"formation">>]
                    ++ [{swarm_conj, at, []} || Scenario =:= <<"collision">>];
            false -> []
        end,
        {ok, C} = ese_clock:start_link(#{run_id => Id, step_ns => ?STEP_NS, mode => accelerated, rate => Rate,
                                           on_step => OnStep}),
        unlink(C),
        {ok, _} = ese_clock:step(1),
        _ = maps:get(station_keeping, P, false) =:= true andalso station_keeping(),
        _ = Scenario =:= <<"formation">> andalso
            ok =:= swarm_formations:configure(#{run_id => Id, formations => maps:get(formations, P),
                                                members => maps:get(members, P),
                                                shape => binary_to_atom(maps:get(shape, P)),
                                                disturbance => maps:get(disturbance, P),
                                                relocate_at_s => maps:get(relocate_at_s, P),
                                                chief_failure_at_s => maps:get(chief_failure_at_s, P, 0),
                                                relocate_km => float(maps:get(relocate_km, P)),
                                                relocate_orbits => maps:get(relocate_orbits, P),
                                                reshape_at_s => maps:get(reshape_at_s, P),
                                                reshape_to => binary_to_atom(maps:get(reshape_to, P)),
                                                reshape_orbits => maps:get(reshape_orbits, P),
                                                owners => maps:get(owners, P, <<"light">>),
                                                approve_after_s => maps:get(approve_after_s, P, 120),
                                                repeatable => Repeatable}),
        _ = Scenario =:= <<"collision">> andalso
            ok =:= swarm_conj:configure(#{run_id => Id, objects => maps:get(objects, P), warning_h => maps:get(warning_h, P),
                                          miss0_m => maps:get(miss0_m, P), target_m => maps:get(target_m, P),
                                          owners => maps:get(owners, P, <<"light">>),
                                          approve_after_s => maps:get(approve_after_s, P, 120),
                                          neighbours => binary_to_atom(maps:get(neighbours, P, <<"none">>)),
                                          neighbour_join => binary_to_atom(maps:get(neighbour_join, P, <<"agree">>)),
                                          object_layout => binary_to_atom(maps:get(object_layout, P, <<"spread">>)),
                                          neighbour_km => float(maps:get(neighbour_km, P, 3.5)),
                                          object_sigma_m => float(maps:get(object_sigma_m, P, 0.0)),
                                          object_sigma_growth_mps => float(maps:get(object_sigma_growth_mps, P, 0.0)),
                                          decision => binary_to_atom(maps:get(decision, P, <<"miss">>)),
                                          pc_threshold => float(maps:get(pc_threshold, P, 1.0e-4)),
                                          hard_body_m => float(maps:get(hard_body_m, P, 10.0)),
                                          repeatable => Repeatable}),
        ok = ese_clock:run(),
        {ok, #{population_active => maps:get(satellites, Prov), provision_ms => erlang:monotonic_time(millisecond) - T0,
               memory_before_bytes => M0, acceleration_factor => Rate}}
    catch C2:E -> {error, {C2, E}}
    end.

%% every plane holds its provisioned altitude (the mean of its satellites' a - Re)
station_keeping() ->
    #{sim_ns := Now} = ese_clock:now(),
    Re = swarm_orbit:earth_radius(),
    Alt = fun(Id) -> #{pos_m := R, vel_mps := V} = sat_owner:physics_state(ese:whereis(Id)),
                     (-swarm_orbit:mu() / (2 * swarm_orbit:energy(R, V)) - Re) / 1000 end,
    ByPlane = maps:groups_from_list(fun(Id) -> plane_of(Id) end, [Id || {Id, _} <- ets:tab2list(ese_owners)]),
    [ese_mgr:set_goal(ese_mgr:whereis(P), #{goal_id => <<"station-keeping-", P/binary>>,
                                                 deadline_sim_ns => Now + 3600_000_000_000,
                                                 payload => #{goal_type => station_keeping, tolerance_km => 0.5,
                                                              target_alt_km => lists:sum([Alt(I) || I <- Ids]) / length(Ids)}},
                        self())
     || {P, Ids} <- maps:to_list(ByPlane)],
    ok.

plane_of(<<"sat-", Rest/binary>>) ->
    [Sh, Pl | _] = binary:split(Rest, <<"-">>, [global]),
    <<"p-", Sh/binary, "-", Pl/binary>>.

params(Body) when is_map(Body) ->
    Scenario = maps:get(<<"scenario_id">>, Body, <<"constellation">>),
    case [S || #{scenario_id := I} = S <- scenarios(), I =:= Scenario] of
        [] -> {error, unknown_scenario};
        [#{params := Spec}] ->
            P0 = maps:get(<<"params">>, Body, #{}),
            try
                P = maps:from_list([{K, value(K, maps:get(atom_to_binary(K), P0, maps:get(default, R)), R)}
                                    || {K, R} <- maps:to_list(Spec)]),
                case P of
                    #{owners := <<"eagent">>, population := N} when N > ?EAGENT_MAX -> {error, {eagent_owners_max, ?EAGENT_MAX}};
                    _ -> {ok, Scenario, P#{seed => maps:get(<<"seed">>, Body, 0)}}
                end
            catch throw:Why -> {error, Why}
            end
    end;
params(_) -> {error, body_not_an_object}.

value(K, V, #{values := Vs}) ->
    case lists:member(V, Vs) of true -> V; false -> throw({not_one_of, K, Vs}) end;
value(K, V, #{min := Lo, max := Hi}) when is_number(V), V >= Lo, V =< Hi ->
    case is_integer(Lo) andalso is_integer(Hi) of
        true when is_integer(V) -> V;
        true -> throw({not_an_integer, K});
        false -> float(V)
    end;
value(K, _, _) -> throw({out_of_range, K}).

%% -- sampling ------------------------------------------------------------------------

sample(#{run := Run, series := Se} = S) ->
    T0 = erlang:monotonic_time(millisecond),
    Ids = [Id || {Id, _} <- catch_list(fun() -> ets:tab2list(ese_owners) end)],
    Rows = pmap(fun read_sat/1, Ids),
    ets:insert(?SATS, [R || R <- Rows, R =/= undefined]),
    Ms = erlang:monotonic_time(millisecond) - T0,
    {Counts, Seq} = count_events(maps:get(counts, S), maps:get(seq, S)),
    Base = case maps:get(base, S) of
        B when map_size(B) > 0 -> B;
        _ -> #{propellant_kg => lists:sum([P || {_, #{propellant_kg := P}} <- Rows -- [undefined]])}
    end,
    Point = point(Run, [R || R <- Rows, R =/= undefined], Counts, Base, Ms, Se),
    S#{series := lists:sublist([Point | Se], ?KEEP_POINTS), counts := Counts, seq := Seq, base := Base}.

read_sat(Id) ->
    case ese:whereis(Id) of
        undefined -> undefined;
        Pid ->
            try
                St = sat_owner:status(Pid),
                Ph = sat_owner:physics_state(Pid),
                {Id, maps:merge(maps:with([shell, plane, cluster, cluster_mgr, lifecycle, alerts, battery_wh, temp_k,
                                           state_version, manager_epoch, last_command, objective], St),
                                maps:with([sim_ns, pos_m, vel_mps, mass_kg, propellant_kg, active_burn], Ph))}
            catch _:_ -> undefined
            end
    end.

point(Run, Rows, Counts, Base, SampleMs, Se) ->
    #{sim_ns := Sim} = case catch ese_clock:now() of #{sim_ns := _} = X -> X; _ -> #{sim_ns => null} end,
    Wall = erlang:system_time(millisecond),
    ByL = lists:foldl(fun({_, #{lifecycle := L}}, M) -> maps:update_with(L, fun(C) -> C + 1 end, 1, M) end,
                      maps:from_list([{L, 0} || L <- ?LIFECYCLES]), Rows),
    Alerts = lists:foldl(fun({_, #{alerts := As}}, M) ->
                             lists:foldl(fun(A, M2) -> maps:update_with(severity(A), fun(C) -> C + 1 end, 1, M2) end, M, As)
                         end, #{info => 0, warning => 0, critical => 0}, Rows),
    N = length(Rows),
    Prop = lists:sum([P || {_, #{propellant_kg := P}} <- Rows]),
    Rate = case Se of
        [#{t_sim_ns := S0, wall_ms := W0} | _] when is_integer(Sim), is_integer(S0), Wall > W0 -> (Sim - S0) / 1.0e9 / ((Wall - W0) / 1000);
        _ -> null
    end,
    Mem = erlang:memory(total),
    maps:merge(engine_metrics(),
    maps:merge(
      #{t_sim_ns => Sim, wall_ms => Wall, population_active => N - maps:get(disposed, ByL) - maps:get(failed, ByL),
        by_lifecycle => ByL, alerts => Alerts,
        active_burns => length([x || {_, #{active_burn := B}} <- Rows, B =/= undefined]),
        propellant_used_kg => maps:get(propellant_kg, Base, Prop) - Prop,
        process_count => erlang:system_info(process_count), memory_total_bytes => Mem,
        memory_per_agent_bytes => case N of 0 -> null; _ -> (Mem - maps:get(memory_before_bytes, Run, 0)) / N end,
        run_queue => erlang:statistics(total_run_queue_lengths), sim_rate => Rate, sample_ms => SampleMs,
        <<"approvals.pending">> => case swarm_api_app:eagent() of
            true -> length([x || A <- catch_list(fun() -> eagent_approvals:list(#{status => pending}) end),
                                 maps:get(kind, A, null) =:= <<"write">>]);
            false -> null
        end,
        events => ese_events:count()},
      maps:merge(formation_point(), Counts))).

%% From the swarm's own metrics (ese_metrics, sampled every second): what the
%% contract's §17.2 names, where the engine measures it; nothing it does not
%% measure (latency to completion, stale results) is invented.
engine_metrics() ->
    case catch ese_metrics:last(1) of
        [#{node := Node, rates := Rates, latency_us := Lat, classes := Classes}] ->
            Ms = fun(X) -> X / 1000 end,
            Accept = case maps:get(command_us, Lat, #{}) of
                #{count := N, p50 := P50, p95 := P95, p99 := P99} when N > 0 ->
                    #{<<"latency_accept_ms_p50">> => Ms(P50), <<"latency_accept_ms_p95">> => Ms(P95),
                      <<"latency_accept_ms_p99">> => Ms(P99)};
                _ -> #{}
            end,
            Step = case maps:get(advance_us, Lat, #{}) of
                #{count := N2, p95 := Q95} when N2 > 0 -> #{<<"physics_ms_p95">> => Ms(Q95)};
                _ -> #{}
            end,
            Mailbox = case maps:get(owners, Classes, #{}) of
                #{mailbox := #{p50 := M50, p95 := M95, p99 := M99, max := MMax}} ->
                    #{<<"mailbox_len_p50">> => M50, <<"mailbox_len_p95">> => M95, <<"mailbox_len_p99">> => M99,
                      <<"mailbox_len_max">> => MMax};
                _ -> #{}
            end,
            Util = case maps:get(scheduler_utilization, Node, undefined) of
                #{avg := A} -> #{<<"scheduler_util">> => A};
                _ -> #{}
            end,
            lists:foldl(fun maps:merge/2, #{},
                        [Accept, Step, Mailbox, Util,
                         #{<<"reductions_per_s">> => maps:get(reductions_per_s, Node, null)},
                         maps:from_list([{<<"msgs_per_s.", (atom_to_binary(K))/binary>>, V} || {K, V} <- maps:to_list(Rates)])]);
        _ -> #{}
    end.

%% the formations' errors and separation, in the series (scenario formation)
formation_point() ->
    case catch swarm_formations:summary() of
        #{formations := N, max_error_m := E, min_separation_m := Sep, burns_accepted := B} when N > 0 ->
            #{<<"formations.max_error_m">> => E, <<"formations.min_separation_m">> => Sep,
              <<"formations.burns">> => B};
        _ -> #{}
    end.

%% commands by outcome and the Safety Validator's reasons, counted from the events
count_events(Counts, Seq) ->
    Evs = ese_events:since(Seq, [command_decided, agent_run, approval_requested, approval_decided], 1_000_000),
    Inc = fun(K, M) -> maps:update_with(K, fun(X) -> X + 1 end, 1, M) end,
    C = lists:foldl(fun(#{event_type := agent_run}, M) -> Inc(<<"agent_runs">>, M);
                       (#{event_type := approval_requested}, M) -> Inc(<<"approvals.requested">>, M);
                       (#{event_type := approval_decided, payload := P}, M) ->
                            Inc(case maps:get(decision, P, approve) of
                                    reject -> <<"approvals.rejected">>;
                                    _ -> <<"approvals.approved">>
                                end, M);
                       (#{payload := P}, M) ->
                        M1 = maps:update_with(<<"commands.", (to_bin(maps:get(status, P)))/binary>>, fun(X) -> X + 1 end, 1, M),
                        lists:foldl(fun(R, M2) -> maps:update_with(<<"safety.reason.", (to_bin(R))/binary>>,
                                                                   fun(X) -> X + 1 end, 1, M2) end,
                                    M1, maps:get(reason_codes, P, []))
                    end, Counts, Evs),
    {C, case Evs of [] -> max(Seq, last_seq()); _ -> maps:get(event_id, lists:last(Evs)) end}.

last_seq() -> 0.

severity(propulsion_fault) -> critical;
severity(_) -> warning.

%% -- helpers ---------------------------------------------------------------------------

reply_state(Run, S) ->
    Sim = case catch ese_clock:now() of #{sim_ns := T} -> T; _ -> null end,
    {reply, {ok, #{run_id => maps:get(run_id, Run), state => maps:get(state, Run), sim_time_ns => Sim}}, S#{run := Run}}.

archive(#{run := undefined, history := H}) -> H;
archive(#{run := R, history := H}) -> lists:sublist([R | H], 20).

public(R) -> maps:merge(maps:with([run_id, scenario_id, state, created_wall, population_target, population_active,
                                   config_hash, acceleration_factor, error, stopped_wall, stored, seed, sim_time_ns],
                                  R#{mode => accelerated}),
                        %% the physics and the navigation, for a list (not only in each report)
                        maps:with([perturbations, navigation], maps:merge(#{perturbations => <<"none">>, navigation => <<"exact">>},
                                                                          maps:get(params, R, #{})))).

last_sim(#{series := [#{t_sim_ns := T} | _]}) -> T;
last_sim(_) -> null.

%% seconds from J2000 (2000-01-01T12:00, TT taken as UTC: a minute off, nothing for the pole)
epoch_after_j2000(<<Y:4/binary, "-", Mo:2/binary, "-", D:2/binary, "T", H:2/binary, ":", Mi:2/binary, ":", Se:2/binary, "Z">>) ->
    I = fun binary_to_integer/1,
    calendar:datetime_to_gregorian_seconds({{I(Y), I(Mo), I(D)}, {I(H), I(Mi), I(Se)}})
        - calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}).

control_enabled() -> swarm_api_app:setting(control, "SWARM_API_CONTROL").

%% run-YYYYMMDD-HHMMSS, and -2, -3, ... when a run started in the same second already
%% has it (a short repeatable run ends within a second, and the next one took its id)
run_id(S) ->
    {{Y, Mo, D}, {H, Mi, Se}} = calendar:universal_time(),
    Base = iolist_to_binary(io_lib:format("run-~4..0B~2..0B~2..0B-~2..0B~2..0B~2..0B", [Y, Mo, D, H, Mi, Se])),
    Taken = [I || #{run_id := I} <- [maps:get(run, S) | maps:get(history, S)]],
    free(Base, 1, Taken).

free(Base, K, Taken) ->
    Id = case K of 1 -> Base; _ -> <<Base/binary, "-", (integer_to_binary(K))/binary>> end,
    case lists:member(Id, Taken) orelse stored(Id) of
        true -> free(Base, K + 1, Taken);
        false -> Id
    end.

stored(Id) ->
    case swarm_run_store:dir() of
        undefined -> false;
        Dir -> filelib:is_dir(filename:join(Dir, binary_to_list(Id)))
    end.

iso_now() -> list_to_binary(calendar:system_time_to_rfc3339(erlang:system_time(second), [{offset, "Z"}])).
hash(T) -> binary:encode_hex(crypto:hash(sha256, term_to_binary(T)), lowercase).
fmt(X) -> iolist_to_binary(io_lib:format("~0p", [X])).
to_bin(A) when is_atom(A) -> atom_to_binary(A);
to_bin(B) when is_binary(B) -> B;
to_bin(X) -> fmt(X).
catch_list(F) -> try F() catch _:_ -> [] end.

pmap(F, L) ->
    N = erlang:system_info(schedulers_online),
    Chunks = chunks(L, max(1, ceil(length(L) / N))),
    Self = self(),
    Refs = [begin R = make_ref(), spawn_link(fun() -> Self ! {R, [F(X) || X <- C]} end), R end || C <- Chunks],
    lists:append([receive {R, V} -> V end || R <- Refs]).

chunks([], _) -> [];
chunks(L, N) when length(L) =< N -> [L];
chunks(L, N) -> {A, B} = lists:split(N, L), [A | chunks(B, N)].
