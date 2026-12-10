%%% swarm_api_test.erl: the visualisation interface, end to end over HTTP
-module(swarm_api_test).
-include_lib("eunit/include/eunit.hrl").

-define(PORT, 18619).

api_test_() ->
    {setup, fun start/0, fun stop/1,
     [{timeout, 120, fun run_lifecycle/0},
      {timeout, 180, fun collision_resolved/0},
      {timeout, 120, fun formations_kept/0},
      {timeout, 120, fun formation_relocates/0},
      {timeout, 120, fun reference_lost/0},
      {timeout, 180, fun collision_returns/0},
      {timeout, 180, fun train_keeps_running/0},
      {timeout, 120, fun sigma_grows_with_lead/0}]}.

%% the object's uncertainty grows with the time to the encounter: three hours ahead at
%% 0.05 m/s, sqrt(300^2 + 540^2) = 618 m along the track, not 300 m
sigma_grows_with_lead() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"collision">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 60, <<"planes_per_shell">> => 2,
                                          <<"warning_h">> => 3, <<"object_sigma_m">> => 300,
                                          <<"object_sigma_growth_mps">> => 0.05, <<"decision">> => <<"probability">>}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    S = wait_sigma(R, 100),
    ?assert(S > 550 andalso S < 640),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}).

wait_sigma(_, 0) -> error(no_event);
wait_sigma(R, K) ->
    {200, #{<<"events">> := Evs}} = http_get("/runs/" ++ R ++ "/conjunctions"),
    case [S || #{<<"object_sigma_along_m">> := S} <- Evs, is_number(S)] of
        [S | _] -> S;
        [] -> timer:sleep(300), wait_sigma(R, K - 1)
    end.

%% a train of five satellites, each threatened: the run goes on past the maneuvers (a
%% manager retrying busy followers in a loop with nothing changed once froze a
%% repeatable run at its first pass), and the train's distances are reported
train_keeps_running() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"collision">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"warning_h">> => 2, <<"objects">> => 5, <<"object_layout">> => <<"train">>}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    ok = wait_sim(R, 3 * 3600 * 1000000000, 400),
    {200, #{<<"train">> := #{<<"min_m">> := Min, <<"pairs">> := Pairs, <<"reference">> := Ref, <<"sample_ns">> := _,
                             <<"relative">> := #{<<"satellites">> := RelSats, <<"objects">> := RelObjs}}}} =
        http_get("/runs/" ++ R ++ "/conjunctions"),
    ?assertEqual(10, length(Pairs)),
    %% every train satellite and object relative to the middle one: itself at the origin
    ?assertEqual(5, map_size(RelSats)),
    ?assertEqual(5, map_size(RelObjs)),
    [X0, Y0, Z0] = maps:get(Ref, RelSats),
    ?assert(abs(X0) + abs(Y0) + abs(Z0) < 1.0e-6),
    ?assert(is_integer(Min)),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}),
    %% the stored run keeps the train and its last sample, for close-ups after a stop
    %% (the run went on between the two reads: its least distance as at the stop)
    {200, #{<<"train">> := #{<<"min_m">> := MinStop, <<"reference">> := _, <<"relative">> := #{<<"satellites">> := RelStop}}}} =
        http_get("/runs/" ++ R ++ "/conjunctions"),
    ?assert(MinStop =< Min),
    ?assertEqual(5, map_size(RelStop)),
    {ok, #{train := #{min_m := MinStop}}} = swarm_run_store:read(list_to_binary(R), conjunctions).

wait_sim(_, _, 0) -> error(sim_stalled);
wait_sim(R, Ns, K) ->
    {200, #{<<"runs">> := Runs}} = http_get("/runs"),
    case [T || #{<<"run_id">> := I, <<"sim_time_ns">> := T} <- Runs, binary_to_list(I) =:= R, is_integer(T), T >= Ns] of
        [_] -> ok;
        [] -> timer:sleep(300), wait_sim(R, Ns, K - 1)
    end.

%% after the pass the cluster comes back to where it would have been without any maneuver
%% (once ~114 m off: return burns made only with the 10-minute passes, the drift back
%% one burn too long, the four burns' oscillations left to add up)
collision_returns() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"collision">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"warning_h">> => 3}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    #{<<"slot_offset_m">> := #{<<"max">> := Max, <<"satellites">> := Sats}} = wait_returned(R, 500),
    ?assert(map_size(Sats) >= 2),
    ?assert(Max < 10.0),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}).

wait_returned(_, 0) -> error(not_returned);
wait_returned(R, K) ->
    {200, #{<<"events">> := Evs}} = http_get("/runs/" ++ R ++ "/conjunctions"),
    case [E || #{<<"return_status">> := <<"returned">>} = E <- Evs] of
        [E | _] -> E;
        [] -> timer:sleep(300), wait_returned(R, K - 1)
    end.

%% the reference's propulsion fails: the manager finds it in the telemetry, the member
%% nearest the centre becomes the reference, the old one is watched as lost
reference_lost() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"formation">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"formations">> => 1, <<"members">> => 5, <<"disturbance">> => false,
                                          <<"chief_failure_at_s">> => 600}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    timer:sleep(5000),
    {200, #{<<"formations">> := [#{<<"reference">> := New, <<"lost">> := [<<"form-001-chief">>],
                                   <<"members">> := Ms}]}} = http_get("/runs/" ++ R ++ "/formations"),
    ?assertNotEqual(<<"form-001-chief">>, New),
    ?assertEqual(4, length(Ms)),
    ?assertNot(lists:any(fun(#{<<"sat">> := S}) -> S =:= New end, Ms)),
    {200, #{<<"formation">> := #{<<"role">> := <<"lost">>}}} = http_get("/runs/" ++ R ++ "/satellites/form-001-chief"),
    {200, #{<<"formation">> := #{<<"role">> := <<"chief">>}}} = http_get("/runs/" ++ R ++ "/satellites/" ++ binary_to_list(New)),
    {200, #{<<"events">> := [#{<<"payload">> := #{<<"new_reference">> := New, <<"reason">> := <<"propulsion_fault">>}}]}} =
        http_get("/runs/" ++ R ++ "/events?types=formation_reference_changed"),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}).

%% a relocation starts when due: its event, and the formation's maneuver in /formations
formation_relocates() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"formation">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"formations">> => 1, <<"members">> => 3, <<"disturbance">> => false,
                                          <<"relocate_at_s">> => 600, <<"relocate_km">> => 2.0}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    timer:sleep(4000),
    {200, #{<<"formations">> := [#{<<"maneuver">> := #{<<"kind">> := <<"relocation">>, <<"distance_m">> := 2.0e3},
                                   <<"slot_offset_m">> := Off}]}} = http_get("/runs/" ++ R ++ "/formations"),
    ?assert(is_number(Off)),
    {200, #{<<"events">> := [_ | _]}} = http_get("/runs/" ++ R ++ "/events?types=formation_relocation_started"),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}).

%% a formation run: the formations placed, measured and kept; their members' formation group
formations_kept() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"formation">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"formations">> => 2, <<"members">> => 5, <<"disturbance">> => false}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    timer:sleep(4000),
    {200, #{<<"formations">> := [#{<<"formation_id">> := <<"form-001">>, <<"members">> := Ms, <<"history">> := [_ | _]},
                                 #{<<"formation_id">> := <<"form-002">>}],
            <<"manager">> := #{<<"plans">> := _}}} = http_get("/runs/" ++ R ++ "/formations"),
    ?assertEqual(5, length(Ms)),
    ?assert(lists:all(fun(#{<<"error_m">> := E}) -> is_number(E) andalso E < 30 end, Ms)),
    %% in the catalog: every satellite has a cluster (a formation's, its formation), and the formation column
    {200, #{<<"sat_id">> := Ids, <<"cluster">> := Cls, <<"formation">> := Fms}} = http_get("/runs/" ++ R ++ "/catalog"),
    ?assert(lists:all(fun is_binary/1, Cls)),
    [{_, <<"form-001">>, <<"form-001">>}] = [X || {<<"form-001-m01">>, _, _} = X <- lists:zip3(Ids, Cls, Fms)],
    {200, #{<<"formation">> := #{<<"formation_id">> := <<"form-001">>, <<"role">> := <<"member">>}}} =
        http_get("/runs/" ++ R ++ "/satellites/form-001-m01"),
    {200, #{<<"criteria">> := Cs}} = http_get("/runs/" ++ R ++ "/report"),
    ?assert(lists:any(fun(#{<<"criterion">> := <<"formations_kept">>, <<"result">> := <<"pass">>}) -> true; (_) -> false end, Cs)),
    %% each member's position and target relative to the reference at the sample's time, and one formation only
    {200, #{<<"formations">> := [#{<<"formation_id">> := <<"form-002">>, <<"sample_ns">> := Sn,
                                   <<"members">> := [#{<<"position_rtn_m">> := [_, _, _], <<"target_rtn_m">> := [_, _, _]} | _]}]}} =
        http_get("/runs/" ++ R ++ "/formations?formation=form-002"),
    ?assert(is_integer(Sn)),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}),
    %% after the stop (a visualisation client found a 500 here): the satellite, its formation group, the formations
    {200, #{<<"live">> := false, <<"formation">> := #{<<"formation_id">> := <<"form-001">>, <<"role">> := <<"member">>}}} =
        http_get("/runs/" ++ R ++ "/satellites/form-001-m01"),
    {200, #{<<"formation">> := #{<<"role">> := <<"chief">>}}} = http_get("/runs/" ++ R ++ "/satellites/form-001-chief"),
    {200, #{<<"formations">> := [_, _]}} = http_get("/runs/" ++ R ++ "/formations"),
    %% a stopped run is marked stored at once (it answered 410 not_kept once the next run
    %% started), and the runs list carries its physics
    {200, #{<<"runs">> := Runs}} = http_get("/runs"),
    [#{<<"stored">> := true, <<"perturbations">> := <<"none">>, <<"navigation">> := <<"exact">>}] =
        [X || #{<<"run_id">> := I} = X <- Runs, binary_to_list(I) =:= R].

%% a collision run: the object found, the cluster moved, the conjunction resolved
collision_resolved() ->
    {201, #{<<"run_id">> := Id}} =
        post("/runs", #{<<"scenario_id">> => <<"collision">>,
                        <<"params">> => #{<<"population">> => 120, <<"rate">> => 3600, <<"planes_per_shell">> => 2,
                                          <<"warning_h">> => 6}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    Ev = wait_resolved(R, 300),
    #{<<"response_status">> := <<"resolved">>, <<"miss_distance_m">> := M, <<"plan">> := #{<<"satellites">> := N}} = Ev,
    %% figures rounded to the millimetre at the source
    ?assertEqual(M, round(M * 1000) / 1000),
    ?assert(M >= 2000.0 * 0.95),
    ?assert(N >= 1),
    {200, #{<<"objects">> := [#{<<"id">> := <<"obj-001">>, <<"now">> := #{<<"position_m">> := [_, _, _]}}],
            <<"passes">> := [_ | _]}} =
        http_get("/runs/" ++ R ++ "/conjunctions"),
    %% the report's verdict, from its criteria (the run may still be before some passes)
    %% the list of runs carries the seed and the simulation time
    {200, #{<<"runs">> := [#{<<"run_id">> := Id, <<"seed">> := _, <<"sim_time_ns">> := SimT} | _]}} = http_get("/runs"),
    ?assert(is_integer(SimT)),
    {200, #{<<"result">> := Result, <<"criteria">> := Cs}} = http_get("/runs/" ++ R ++ "/report"),
    ?assert(lists:member(Result, [<<"pass">>, <<"incomplete">>])),
    ?assert(lists:any(fun(#{<<"criterion">> := <<"conjunctions_resolved">>, <<"result">> := <<"pass">>}) -> true; (_) -> false end, Cs)),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}).

wait_resolved(_, 0) -> error(not_resolved);
wait_resolved(R, K) ->
    {200, #{<<"events">> := Evs}} = http_get("/runs/" ++ R ++ "/conjunctions"),
    case [E || #{<<"response_status">> := <<"resolved">>, <<"miss_at_detection_m">> := M0} = E <- Evs, M0 < 1000] of
        [E | _] -> E;
        [] -> timer:sleep(300), wait_resolved(R, K - 1)
    end.

start() ->
    os:putenv("SWARM_API_PORT", integer_to_list(?PORT)),
    os:putenv("SWARM_API_AUTH", "off"),
    os:putenv("SWARM_API_SAMPLE_MS", "300"),
    Dir = filename:join(element(2, file:get_cwd()), "_build/test/runs_" ++ integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_dir(filename:join(Dir, "x")),
    os:putenv("SWARM_API_DATA_DIR", Dir),
    {ok, _} = application:ensure_all_started(inets),
    {ok, Apps} = application:ensure_all_started(swarm_api),
    Apps.

stop(Apps) ->
    [application:stop(A) || A <- lists:reverse(Apps)],
    _ = file:del_dir_r(os:getenv("SWARM_API_DATA_DIR")),
    [os:unsetenv(V) || V <- ["SWARM_API_PORT", "SWARM_API_AUTH", "SWARM_API_SAMPLE_MS", "SWARM_API_DATA_DIR"]].

http_get(Path) -> call(get, {url(Path), []}).
post(Path, Body) -> call(post, {url(Path), [], "application/json", json:encode(Body)}).
url(P) -> "http://127.0.0.1:" ++ integer_to_list(?PORT) ++ "/v1" ++ P.
call(M, Req) ->
    {ok, {{_, Code, _}, _, B}} = httpc:request(M, Req, [], [{body_format, binary}]),
    {Code, json:decode(B)}.

run_lifecycle() ->
    {200, #{<<"engine">> := <<"satellite-swarm-eagents">>, <<"name">> := <<"eagent Swarm Engine (eSE)">>, <<"schema_version">> := 1}} = http_get("/health"),
    {400, #{<<"error">> := _}} = post("/runs", #{<<"params">> => #{<<"population">> => 5}}),
    {201, #{<<"run_id">> := Id, <<"state">> := <<"created">>}} =
        post("/runs", #{<<"params">> => #{<<"population">> => 120, <<"rate">> => 60, <<"planes_per_shell">> => 2}}),
    R = binary_to_list(Id),
    ok = wait_running(R, 50),
    {409, #{<<"error">> := <<"run_active">>}} = post("/runs", #{}),
    {200, #{<<"population">> := #{<<"active">> := 120}, <<"versions">> := #{<<"safety_policy">> := _}}} = http_get("/runs/" ++ R ++ "/status"),
    timer:sleep(700),
    {200, Cat} = http_get("/runs/" ++ R ++ "/catalog?limit=50"),
    #{<<"total">> := 120, <<"sat_id">> := Ids, <<"a_m">> := As, <<"lifecycle">> := [L | _],
      <<"codes">> := #{<<"lifecycle">> := Codes}} = Cat,
    ?assertEqual(50, length(Ids)),
    ?assert(lists:all(fun(A) -> A > 6.9e6 andalso A < 7.2e6 end, As)),
    ?assertEqual(<<"active">>, lists:nth(L + 1, Codes)),
    {200, #{<<"orbit">> := #{<<"elements">> := #{<<"e">> := _}}, <<"live">> := true}} =
        http_get("/runs/" ++ R ++ "/satellites/" ++ binary_to_list(hd(Ids))),
    {200, #{<<"items">> := Shells}} = http_get("/runs/" ++ R ++ "/hierarchy?level=shell"),
    ?assertEqual(120, lists:sum([N || #{<<"satellites">> := N} <- Shells])),
    %% the engine's own measurements in the series (its sampler's first snapshot comes after a second)
    Keys = [<<"scheduler_util">>, <<"physics_ms_p95">>, <<"mailbox_len_p99">>, <<"msgs_per_s.advance">>,
            <<"reductions_per_s">>],
    M = wait_metrics(R, Keys, 25),
    #{<<"t_sim_ns">> := Ts, <<"population_active">> := [_ | _]} = M,
    ?assert(length(Ts) >= 1),
    {200, #{<<"events">> := [#{<<"event_type">> := <<"run_started">>} | _]}} = http_get("/runs/" ++ R ++ "/events"),
    {200, #{<<"state">> := <<"paused">>}} = post("/runs/" ++ R ++ "/pause", #{}),
    {409, _} = post("/runs/" ++ R ++ "/pause", #{}),
    {200, #{<<"state">> := <<"running">>}} = post("/runs/" ++ R ++ "/resume", #{}),
    {403, #{<<"error">> := <<"control_disabled">>}} = post("/runs/" ++ R ++ "/scale", #{<<"target_count">> => 500}),
    {200, #{<<"state">> := <<"stopped">>}} = post("/runs/" ++ R ++ "/stop", #{}),
    %% a stopped run stays readable
    {200, #{<<"total">> := 120}} = http_get("/runs/" ++ R ++ "/catalog?limit=1"),
    {200, #{<<"reproduce">> := #{<<"body">> := _}, <<"result">> := Res, <<"criteria">> := [_ | _]}} =
        http_get("/runs/" ++ R ++ "/report"),
    ?assert(lists:member(Res, [<<"pass">>, <<"incomplete">>])),
    {404, _} = http_get("/runs/run-nope/status"),
    %% and after a restart of the engine's interface, from its files
    ok = application:stop(swarm_api),
    {ok, _} = application:ensure_all_started(swarm_api),
    {200, #{<<"runs">> := Runs}} = http_get("/runs"),
    ?assert(lists:any(fun(#{<<"run_id">> := I, <<"stored">> := true}) -> I =:= Id; (_) -> false end, Runs)),
    {200, #{<<"state">> := <<"stopped">>}} = http_get("/runs/" ++ R ++ "/status"),
    {200, #{<<"total">> := 120}} = http_get("/runs/" ++ R ++ "/catalog?limit=5"),
    {200, #{<<"items">> := [_ | _]}} = http_get("/runs/" ++ R ++ "/hierarchy?level=shell"),
    {200, #{<<"t_sim_ns">> := [_ | _]}} = http_get("/runs/" ++ R ++ "/metrics"),
    {200, #{<<"events">> := [#{<<"event_type">> := <<"run_started">>} | _]}} = http_get("/runs/" ++ R ++ "/events"),
    {200, #{<<"result">> := Res}} = http_get("/runs/" ++ R ++ "/report").

wait_metrics(_, Keys, 0) -> error({metrics_missing, Keys});
wait_metrics(R, Keys, K) ->
    {200, M} = http_get("/runs/" ++ R ++ "/metrics"),
    case lists:all(fun(Key) -> maps:is_key(Key, M) end, Keys) of
        true -> M;
        false -> timer:sleep(200), wait_metrics(R, Keys, K - 1)
    end.

wait_running(_, 0) -> error(not_running);
wait_running(R, K) ->
    case http_get("/runs/" ++ R ++ "/status") of
        {200, #{<<"state">> := <<"running">>}} -> ok;
        _ -> timer:sleep(200), wait_running(R, K - 1)
    end.
