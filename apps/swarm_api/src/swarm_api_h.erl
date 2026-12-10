%% swarm_api_h.erl
%% The HTTP handler of the visualisation interface: every /v1/... path. Each
%% response is JSON with schema_version 1. A bearer token is required unless
%% auth is off (local development); the token itself is never kept, only its
%% SHA-256. A value the engine does not produce is omitted, never zero-filled.
-module(swarm_api_h).
-export([init/2, load_token/0, report/2]).

-define(SCHEMA, 1).
-define(TOKEN, {?MODULE, token_sha256}).
-define(LIFECYCLES, [provisioned, initializing, active, degraded, safe_hold, retiring, disposed, failed]).
-define(HEALTH, [ok, warning, critical]).
-define(MAX_LIMIT, 100_000).

load_token() ->
    case os:getenv("SWARM_API_TOKEN_FILE") of
        false -> persistent_term:put(?TOKEN, undefined);
        F ->
            {ok, B} = file:read_file(F),
            persistent_term:put(?TOKEN, crypto:hash(sha256, string:trim(B)))
    end,
    ok.

init(Req0, State) ->
    Path = cowboy_req:path_info(Req0),
    Method = cowboy_req:method(Req0),
    {Code, Body, Req} = case authorized(Req0) of
        true ->
            try route(Method, Path, Req0)
            catch throw:{http, C, Why} -> {C, #{error => Why}, Req0};
                  Class:Err:St ->
                      logger:warning("[swarm_api] ~s ~p: ~p:~p ~p", [Method, Path, Class, Err, St]),
                      {500, #{error => internal}, Req0}
            end;
        false -> {401, #{error => unauthorized}, Req0}
    end,
    Out = json:encode(jsonable(Body#{schema_version => ?SCHEMA})),
    {ok, cowboy_req:reply(Code, #{<<"content-type">> => <<"application/json">>}, Out, Req), State}.

authorized(Req) ->
    case swarm_api_app:setting(auth, "SWARM_API_AUTH") of
        off -> true;
        _ ->
            case {persistent_term:get(?TOKEN, undefined), cowboy_req:header(<<"authorization">>, Req)} of
                {undefined, _} -> false;
                {Sha, <<"Bearer ", T/binary>>} -> crypto:hash_equals(Sha, crypto:hash(sha256, T));
                _ -> false
            end
    end.

%% -- routes ------------------------------------------------------------------------

route(<<"GET">>, [<<"health">>], R) ->
    %% engine: the project's identifier, as before; name: the engine's name
    {200, #{engine => <<"satellite-swarm-eagents">>, name => <<"eagent Swarm Engine (eSE)">>, build => build(),
            status => ok, nodes => 1}, R};
route(<<"GET">>, [<<"scenarios">>], R) ->
    {200, #{scenarios => swarm_runs:scenarios()}, R};
route(<<"GET">>, [<<"runs">>], R) ->
    {200, #{runs => swarm_runs:list()}, R};
route(<<"POST">>, [<<"runs">>], R0) ->
    {Body, R} = body(R0),
    case swarm_runs:start(Body) of
        {ok, Run} -> {201, maps:with([run_id, state, config_hash], Run), R};
        {error, C, Why} -> {C, #{error => Why}, R}
    end;
route(<<"POST">>, [<<"runs">>, Id, Op], R) when Op =:= <<"pause">>; Op =:= <<"resume">>; Op =:= <<"stop">> ->
    F = binary_to_atom(Op),
    case swarm_runs:F(Id) of
        {ok, X} -> {200, X, R};
        {error, C, Why} -> {C, #{error => Why}, R}
    end;
route(<<"POST">>, [<<"runs">>, _, <<"scale">>], R) ->
    {403, #{error => control_disabled, reason_codes => [scale_not_supported]}, R};
route(<<"GET">>, [<<"runs">>, Id | Rest], R) ->
    Run = case swarm_runs:get(Id) of {ok, X} -> X; not_found -> throw({http, 404, unknown_run}) end,
    %% the current run is read live; an earlier one from its files (swarm_run_store)
    Ctx = case swarm_runs:current() of
        #{run_id := Id} -> live;
        _ when is_map_key(stored, Run) -> {stored, Id};
        _ -> none
    end,
    _ = Ctx =/= none orelse Rest =:= [<<"status">>] orelse throw({http, 410, not_kept}),
    put(swarm_api_ctx, Ctx),
    {200, run_get(Rest, Run, R), R};
route(_, _, R) ->
    {404, #{error => not_found}, R}.

run_get([<<"status">>], Run, _) -> status(Run);
run_get([<<"catalog">>], _, R) -> catalog(cowboy_req:parse_qs(R));
run_get([<<"satellites">>, Sat], Run, _) -> satellite(Sat, Run);
run_get([<<"hierarchy">>], _, R) -> hierarchy(cowboy_req:parse_qs(R));
run_get([<<"conjunctions">>], _, R) ->
    Qs = cowboy_req:parse_qs(R),
    Since = int(qs(<<"since_sim_ns">>, Qs, <<"0">>)),
    Evs = [E || #{response_status := St} = E <- conj(events, Since),
                qs(<<"status">>, Qs, undefined) =:= undefined orelse atom_to_binary(St) =:= qs(<<"status">>, Qs, x)],
    #{events => [E#{history => [H || H <- maps:get(history, E)]} || E <- Evs],
      passes => conj(passes, 0),
      objects => [maps:merge(#{id => I, epoch_ns => Ep, position_m => vec(R0), velocity_mps => vec(V0), target => T,
                               elements => case swarm_orbit:keplerian(R0, V0) of {ok, K} -> K; _ -> #{} end},
                             now_state(R0, V0, Ep))
                  || #{id := I, epoch_ns := Ep, pos_m := R0, vel_mps := V0, target := T} <- conj(objects, 0)],
      %% object_layout train: the train's satellites' least distances from one another
      train => case ctx() of
                   {stored, Id} -> case swarm_run_store:read(Id, conjunctions) of
                                       {ok, #{train := T}} -> T;
                                       _ -> null                        %% stored before the train was kept
                                   end;
                   _ -> swarm_conj:train()
               end,
      risk_classes => #{high => <<"miss below target_m">>, medium => <<"below 2 x target_m">>, low => <<"otherwise">>}};
run_get([<<"metrics">>], _, R) -> metrics(cowboy_req:parse_qs(R));
run_get([<<"formations">>], Run, R) ->
    Stored = fun(Id) -> case swarm_run_store:read(Id, formations) of {ok, L} -> L; _ -> [] end end,
    All = case ctx() of
              {stored, Id} -> Stored(Id);
              _ -> case swarm_formations:list() of [] -> Stored(maps:get(run_id, Run)); L -> L end
          end,
    %% ?formation=<id>: that one only
    Only = proplists:get_value(<<"formation">>, cowboy_req:parse_qs(R)),
    #{formations => [F || F <- All, Only =:= undefined orelse maps:get(formation_id, F, maps:get(<<"formation_id">>, F, null)) =:= Only],
      off_threshold_m => 30.0,
      %% the formation manager's own work: wall time per planning and per sampling round
      manager => case ctx() of
                     live -> case catch swarm_formations:summary() of
                                 #{stats := #{plan_ms := Pm, plans := Pn, sample_ms := Sm, samples := Sn} = Sx} ->
                                     maps:merge(maps:with([nav_pos_rms_m, nav_vel_rms_mmps, nav_pos_max_m, nav_vel_max_mmps,
                                                           nav_estimates, nav_fit_used, nav_fit_rejected, nav_fit_short,
                                                           nav_res_max_m, nav_nees_pos_mean, nav_nees_pos_out95,
                                                           nav_sigma_pos_m], Sx),
                                                #{plans => Pn, plan_ms_per_formation => case Pn of 0 -> null; _ -> Pm / Pn end,
                                                  samples => Sn, sample_ms_per_round => case Sn of 0 -> null; _ -> Sm / Sn end});
                                 _ -> null
                             end;
                     _ -> null
                 end};
run_get([<<"events">>], Run, R) -> events(Run, cowboy_req:parse_qs(R));
run_get([<<"report">>], Run, _) ->
    case ctx() of
        live -> report(Run, swarm_runs:series());
        {stored, Id} -> case swarm_run_store:read(Id, report) of {ok, Rep} -> Rep; _ -> throw({http, 404, no_report}) end
    end;
run_get(_, _, _) -> throw({http, 404, not_found}).

%% -- the run's data: live, or from the run's files ----------------------------------

ctx() -> get(swarm_api_ctx).

sats() ->
    case ctx() of
        {stored, Id} -> case swarm_run_store:read(Id, sats) of {ok, L} -> L; _ -> [] end;
        _ -> swarm_runs:sats()
    end.

series() ->
    case ctx() of
        {stored, Id} -> case swarm_run_store:read(Id, series) of {ok, L} -> L; _ -> [] end;
        _ -> swarm_runs:series()
    end.

conj(Part, Since) ->
    case ctx() of
        {stored, Id} ->
            case swarm_run_store:read(Id, conjunctions) of
                {ok, C} -> [E || E <- maps:get(Part, C, []),
                                 Part =/= events orelse maps:get(last_sim_ns, E, maps:get(tca_ns, E, 0)) >= Since];
                _ -> []
            end;
        _ ->
            case Part of
                events -> swarm_conj:events(Since);
                passes -> swarm_conj:passes();
                objects -> swarm_conj:objects()
            end
    end.

events_since(Seq, Types, Limit) ->
    case ctx() of
        {stored, Id} ->
            All = case swarm_run_store:read(Id, events) of {ok, L} -> L; _ -> [] end,
            lists:sublist([E || #{event_id := N, event_type := T} = E <- All, N > Seq,
                                Types =:= all orelse lists:member(T, Types)], Limit);
        _ -> ese_events:since(Seq, Types, Limit)
    end.

%% -- status ------------------------------------------------------------------------

status(Run) ->
    Clock = case ctx() of
        live -> case catch ese_clock:info() of #{} = I -> I; _ -> #{} end;
        _ -> #{}
    end,
    Sats = sats(),
    Series = series(),
    Last = case Series of [] -> #{}; _ -> lists:last(Series) end,
    maps:merge(maps:with([run_id, state, scenario_id, reference_epoch_utc, seed, population_target, config_hash,
                          acceleration_factor, error], Run),
      #{sim_time_ns => maps:get(sim_ns, Clock, maps:get(t_sim_ns, Last, null)),
        wall_time => iso(erlang:system_time(millisecond)),
        mode => maps:get(mode, Clock, accelerated),
        sim_rate => maps:get(sim_rate, Last, null),
        population => #{target => maps:get(population_target, Run), active => maps:get(population_active, Last, length(Sats)),
                        by_lifecycle => maps:get(by_lifecycle, Last, #{}),
                        by_shell => count_by(fun({_, #{shell := Sh}}) -> Sh end, Sats),
                        by_node => #{node() => length(Sats)}},
        owner_agents => case maps:get(owners, maps:get(params, Run, #{}), <<"light">>) of
                            <<"eagent">> -> #{kind => eagent, model => model()};
                            _ -> #{kind => light}
                        end,
        versions => #{build => build(), config_hash => maps:get(config_hash, Run),
                      physics_model => maps:with([model, model_version, frame, perturbations], swarm_physics:model()),
                      safety_policy => maps:get(version, ese_safety:policy())}}).

%% -- catalog -------------------------------------------------------------------------

catalog(Qs) ->
    Shell = qs(<<"shell">>, Qs, undefined),
    Offset = int(qs(<<"offset">>, Qs, <<"0">>)),
    Limit = min(?MAX_LIMIT, int(qs(<<"limit">>, Qs, <<"100000">>))),
    All = lists:sort([X || {_, #{shell := Sh}} = X <- sats(), Shell =:= undefined orelse Sh =:= Shell]),
    Page = lists:sublist(All, Offset + 1, Limit),
    Rows = [{Id, S, el(S)} || {Id, S} <- Page],
    Col = fun(F) -> [F(X) || X <- Rows] end,
    E = fun(K) -> Col(fun({_, _, El}) -> maps:get(K, El, null) end) end,
    #{epoch_ns => lists:max([0 | [T || {_, #{sim_ns := T}, _} <- Rows]]),
      frame => swarm_physics:frame(), mu_m3_s2 => swarm_orbit:mu(),
      sat_id => Col(fun({Id, _, _}) -> Id end),
      shell => Col(fun({_, S, _}) -> maps:get(shell, S) end),
      plane => Col(fun({_, S, _}) -> maps:get(plane, S) end),
      %% a formation's satellites belong to no management cluster: their cluster is the
      %% formation (a client groups by this column; null would not sort with ids)
      cluster => Col(fun({Id, S, _}) -> case maps:get(cluster_mgr, S, undefined) of
                                             undefined -> formation_of(Id);
                                             C -> C
                                         end end),
      formation => Col(fun({Id, _, _}) -> formation_of(Id) end),
      epoch_ns_each => Col(fun({_, S, _}) -> maps:get(sim_ns, S) end),
      a_m => E(a_m), e => E(e), i_rad => E(i_rad), raan_rad => E(raan_rad), argp_rad => E(argp_rad), 'M_rad' => E(m_rad),
      lifecycle => Col(fun({_, S, _}) -> code(maps:get(lifecycle, S), ?LIFECYCLES) end),
      health => Col(fun({_, S, _}) -> code(health(maps:get(alerts, S)), ?HEALTH) end),
      codes => #{lifecycle => ?LIFECYCLES, health => ?HEALTH},
      total => length(All), offset => Offset}.

%% the formation a satellite belongs to, from its id (form-NNN-...), else null
formation_of(<<"form-", N:3/binary, "-", _/binary>>) -> <<"form-", N/binary>>;
formation_of(_) -> null.

el(#{pos_m := R, vel_mps := V}) ->
    case swarm_orbit:keplerian(R, V) of {ok, K} -> K; _ -> #{} end.

%% -- one satellite -------------------------------------------------------------------

satellite(Sat, Run) ->
    {Live, S} = case {ctx(), maps:get(state, Run), ese:whereis(Sat)} of
        {live, St, Pid} when (St =:= running orelse St =:= paused), is_pid(Pid) ->
            {true, maps:merge(sat_owner:status(Pid), sat_owner:physics_state(Pid))};
        _ ->
            case lists:keyfind(Sat, 1, sats()) of
                {_, X} -> {false, X};
                false -> throw({http, 404, unknown_satellite})
            end
    end,
    L = ese_limits:get(),
    #{sat_id => Sat, live => Live, state_version => maps:get(state_version, S, null), sim_time_ns => maps:get(sim_ns, S),
      identity => #{shell => maps:get(shell, S), plane => maps:get(plane, S), cluster => maps:get(cluster_mgr, S),
                    lifecycle => maps:get(lifecycle, S)},
      orbit => #{position_m => vec(maps:get(pos_m, S)), velocity_mps => vec(maps:get(vel_mps, S)),
                 mass_kg => maps:get(mass_kg, S), elements => el(S), frame => swarm_physics:frame()},
      propulsion => #{propellant_kg => maps:get(propellant_kg, S), thrust_N => maps:get(thrust_n, L),
                      isp_s => maps:get(isp_s, L), active_burn => burn(maps:get(active_burn, S, undefined))},
      power => #{battery_Wh => maps:get(battery_wh, S), capacity_Wh => maps:get(battery_capacity_wh, L)},
      thermal => #{temperature_K => maps:get(temp_k, S)},
      health => #{alerts => maps:get(alerts, S), level => health(maps:get(alerts, S))},
      autonomy => #{objective => maps:get(objective, S, null)},
      control => #{manager_epoch => maps:get(manager_epoch, S, null), last_command => maps:get(last_command, S, null)},
      owner_agent => owner_agent(Sat, Run),
      formation => case ctx() of
                       live when Live -> catch swarm_formations:of_sat(Sat);
                       %% the current run, stopped: what the manager kept at the stop, or (after
                       %% the engine restarted, the manager empty) the run's files
                       live -> formation_group(Sat, case catch_list(fun() -> swarm_formations:list() end) of
                                                        [] -> case swarm_run_store:read(maps:get(run_id, Run), formations) of
                                                                  {ok, Fl} -> Fl; _ -> [] end;
                                                        Fl -> Fl
                                                    end);
                       {stored, Id} -> formation_group(Sat, case swarm_run_store:read(Id, formations) of
                                                                 {ok, Fl} -> Fl; _ -> [] end)
                   end}.

%% a satellite's formation group from the formations as listed (a stopped or stored run)
formation_group(Sat, Fs) ->
    G = fun(K, M) -> maps:get(K, M, maps:get(atom_to_binary(K), M, null)) end,
    case [{F, Ms} || F <- Fs, is_map(F), Ms <- [G(members, F)], is_list(Ms),
                     G(reference, F) =:= Sat orelse lists:any(fun(M) -> G(sat, M) =:= Sat end, Ms)] of
        [{F, Ms} | _] ->
            Ref = G(reference, F),
            Mine = [M || M <- Ms, G(sat, M) =:= Sat],
            #{formation_id => G(formation_id, F), role => case Ref of Sat -> chief; _ -> member end, reference => Ref,
              target => case Mine of [M] -> maps:without([sat, error_m, propellant_used_g, <<"sat">>, <<"error_m">>,
                                                          <<"propellant_used_g">>], M); _ -> null end,
              error_m => case Mine of [M] -> G(error_m, M); _ -> null end};
        [] -> null
    end.

%% the satellite's eagent instance, when the run has eagent owners
owner_agent(Sat, Run) ->
    case ctx() =:= live andalso swarm_api_app:eagent()
         andalso maps:get(owners, maps:get(params, Run, #{}), <<"light">>) =:= <<"eagent">> of
        false -> null;
        true ->
            Alerts = [maps:with([id, metric, value, opened_at, analysis_status], A)
                      || #{instance := I} = A <- catch_list(fun() -> eagent_monitor:alerts(#{}) end), I =:= Sat],
            #{instance => Sat, model => model(),
              open_alerts => Alerts,
              pending_approvals => [maps:with([id, kind, requested_at], A)
                                    || A <- catch_list(fun() -> eagent_approvals:list(#{status => pending, instance => Sat}) end)],
              recent_runs => swarm_conj:agent_runs(Sat)}
    end.

model() ->
    case os:getenv("VLLM_BASE_URL", "") of
        "http://127.0.0.1:18491" ++ _ -> <<"scripted stand-in (not a model)">>;
        _ -> list_to_binary(os:getenv("LLM_MODEL", "unknown"))
    end.

catch_list(F) -> try F() of L when is_list(L) -> L; _ -> [] catch _:_ -> [] end.

%% an object's state at the run's current simulated time (its orbit is elliptical:
%% drawn from its elements as a circle it would be off by up to a*e, ~200 km)
now_state(R0, V0, Ep) ->
    case ctx() =:= live andalso catch ese_clock:now() of
        #{sim_ns := Now} ->
            {ok, R, V, _} = swarm_orbit:propagate(R0, V0, (Now - Ep) / 1.0e9),
            #{now => #{sim_ns => Now, position_m => vec(R), velocity_mps => vec(V)}};
        _ -> #{}
    end.

burn(undefined) -> null;
burn(B) -> maps:with([start_ns, end_ns, direction, thrust_n, isp_s], B).

%% -- hierarchy -----------------------------------------------------------------------

hierarchy(Qs) ->
    Level = qs(<<"level">>, Qs, <<"constellation">>),
    Parent = qs(<<"parent">>, Qs, undefined),
    Sats = sats(),
    {KeyF, ParentF, ChildF} = case Level of
        <<"constellation">> -> {fun(_) -> swarm_provision:root() end, fun(_) -> null end, fun shell_id/1};
        <<"shell">> -> {fun shell_id/1, fun(_) -> swarm_provision:root() end, fun plane_id/1};
        <<"plane">> -> {fun plane_id/1, fun shell_id/1, fun(S) -> maps:get(cluster_mgr, S) end};
        <<"cluster">> -> {fun(S) -> maps:get(cluster_mgr, S) end, fun plane_id/1, fun(_) -> x end};
        _ -> throw({http, 400, unknown_level})
    end,
    Mine = [S#{sat_id => Sat} || {Sat, S} <- Sats, Parent =:= undefined orelse ParentF(S) =:= Parent],
    Groups = maps:groups_from_list(KeyF, Mine),
    Cap = maps:get(battery_capacity_wh, ese_limits:get()),
    %% owner agents (owners = eagent): pending approvals by instance, once for the request
    Owners = ctx() =:= live andalso swarm_api_app:eagent(),
    Pending = case Owners of
        true -> lists:foldl(fun(#{instance := I}, M) -> maps:update_with(I, fun(N) -> N + 1 end, 1, M) end, #{},
                            catch_list(fun() -> eagent_approvals:list(#{status => pending}) end));
        false -> #{}
    end,
    Items = [begin
                 Props = [P || #{propellant_kg := P} <- Ss],
                 Bats = [B / Cap || #{battery_wh := B} <- Ss],
                 Alerts = lists:foldl(fun(#{alerts := As}, M) ->
                                          lists:foldl(fun(A, M2) -> maps:update_with(severity(A), fun(C) -> C + 1 end, 1, M2) end, M, As)
                                      end, #{info => 0, warning => 0, critical => 0}, Ss),
                 #{id => Id, satellites => length(Ss),
                   children => case Level of <<"cluster">> -> length(Ss); _ -> length(lists:usort([ChildF(S) || S <- Ss])) end,
                   by_lifecycle => count_by(fun(#{lifecycle := L}) -> L end, Ss), alerts => Alerts,
                   propellant_kg => #{min => lists:min(Props), mean => lists:sum(Props) / length(Props)},
                   battery_frac => #{min => lists:min(Bats), mean => lists:sum(Bats) / length(Bats)},
                   manager => manager(Id)}
             end || {Id, Ss} <- lists:sort(maps:to_list(Groups))],
    Items1 = case Owners of
        false -> Items;
        true ->
            [begin
                 Ss = maps:get(Id, Groups),
                 Cs = [swarm_conj:owner_counts(Sat) || #{sat_id := Sat} <- Ss],
                 Sum = fun(K) -> lists:sum([maps:get(K, C, 0) || C <- Cs]) end,
                 It#{approvals => #{pending => lists:sum([maps:get(Sat, Pending, 0) || #{sat_id := Sat} <- Ss]),
                                    approved => Sum(approved), rejected => Sum(rejected)},
                     agent_runs => Sum(agent_runs)}
             end || #{id := Id} = It <- Items]
    end,
    #{level => Level, parent => case Parent of undefined -> null; _ -> Parent end, items => Items1}.

shell_id(#{shell := Sh}) -> <<"s-", Sh/binary>>.
plane_id(#{shell := Sh, plane := P}) -> iolist_to_binary(io_lib:format("p-~s-~2..0B", [Sh, P])).

manager(Id) ->
    case catch ese_mgr:info(ese_mgr:whereis(Id)) of
        #{epoch := E} = I -> #{epoch => E, node => node(), escalations => maps:get(escalations, I, 0)};
        _ -> #{}
    end.

%% -- metrics --------------------------------------------------------------------------

metrics(Qs) ->
    From = int(qs(<<"from_ns">>, Qs, <<"0">>)),
    To = case qs(<<"to_ns">>, Qs, undefined) of undefined -> infinity; T -> int(T) end,
    Step = int(qs(<<"step_s">>, Qs, <<"0">>)) * 1_000_000_000,
    Pts = thin([P || #{t_sim_ns := T} = P <- series(), is_integer(T), T >= From, To =:= infinity orelse T =< To], Step),
    Flat = [flatten(maps:without([wall_ms, t_sim_ns], P), <<>>) || P <- Pts],
    Keys = lists:usort(lists:append([maps:keys(F) || F <- Flat])),
    maps:from_list([{t_sim_ns, [T || #{t_sim_ns := T} <- Pts]}, {wall_time, [iso(W) || #{wall_ms := W} <- Pts]}
                    | [{K, [maps:get(K, F, null) || F <- Flat]} || K <- Keys]]).

thin(Pts, 0) -> Pts;
thin(Pts, Step) ->
    lists:reverse(element(2, lists:foldl(fun(#{t_sim_ns := T} = P, {Last, Acc}) when Last =:= none; T - Last >= Step -> {T, [P | Acc]};
                                            (_, X) -> X end, {none, []}, Pts))).

flatten(M, Prefix) ->
    maps:fold(fun(K, V, Acc) ->
                  Key = case Prefix of <<>> -> bin(K); _ -> <<Prefix/binary, ".", (bin(K))/binary>> end,
                  case V of
                      #{} -> maps:merge(Acc, flatten(V, Key));
                      _ -> Acc#{Key => V}
                  end
              end, #{}, M).

%% -- events -----------------------------------------------------------------------------

events(#{run_id := Run}, Qs) ->
    Since = int(qs(<<"since_sim_ns">>, Qs, <<"-1">>)),
    Seq = int(qs(<<"after_seq">>, Qs, <<"0">>)),
    Limit = min(10_000, int(qs(<<"limit">>, Qs, <<"1000">>))),
    Types = case qs(<<"types">>, Qs, undefined) of
        undefined -> all;
        T -> [binary_to_atom(X) || X <- binary:split(T, <<",">>, [global]), X =/= <<>>]
    end,
    Evs = [E || #{sim_time_ns := S} = E <- events_since(Seq, Types, Limit), not is_integer(S) orelse S > Since],
    #{events => [E#{run_id => Run, schema_version => ?SCHEMA, wall_time => iso(W), source => source(E)}
                 || #{wall_time := W} = E <- Evs],
      next_after_seq => case Evs of [] -> Seq; _ -> maps:get(event_id, lists:last(Evs)) end}.

source(#{event_type := T}) when T =:= run_started; T =:= run_stopped -> <<"run_control">>;
source(#{event_type := T}) when T =:= agent_run -> <<"owner_agent">>;
source(#{event_type := T}) when T =:= approval_requested; T =:= approval_decided -> <<"approvals">>;
source(#{event_type := T}) when T =:= object_injected -> <<"screening">>;
source(#{event_type := T}) ->
    case atom_to_list(T) of "conjunction_" ++ _ -> <<"screening">>; _ -> <<"satellite_owner">> end.

%% -- report -------------------------------------------------------------------------------

%% Series given: the run control builds the report while it holds the series.
report(Run, Series) ->
    Eval = evaluate(Run, Series),
    Rates = [R || #{sim_rate := R} <- Series, is_number(R)],
    Max = fun(K) -> lists:max([0 | [V || #{K := V} <- Series, is_number(V)]]) end,
    Last = case Series of [] -> #{}; _ -> lists:last(Series) end,
    #{run_id => maps:get(run_id, Run), scenario_id => maps:get(scenario_id, Run), state => maps:get(state, Run),
      objective => <<"Run the constellation at the requested rate and population; measure its cost and health.">>,
      result => maps:get(result, Eval), criteria => maps:get(criteria, Eval),
      build => build(), config_hash => maps:get(config_hash, Run), params => maps:get(params, Run),
      hardware => #{cpus => erlang:system_info(logical_processors_available), schedulers => erlang:system_info(schedulers_online),
                    otp => list_to_binary(erlang:system_info(otp_release)), memory_total_bytes_now => erlang:memory(total)},
      topology => #{nodes => 1, partitions => application:get_env(ese, partitions, 64)},
      population => #{target => maps:get(population_target, Run), active => maps:get(population_active, Last, null)},
      simulation_rate => case Rates of [] -> #{}; _ -> #{mean => lists:sum(Rates) / length(Rates), min => lists:min(Rates),
                                                          target => maps:get(acceleration_factor, Run, null)} end,
      resources => #{memory_total_bytes_max => Max(memory_total_bytes), process_count_max => Max(process_count),
                     run_queue_max => Max(run_queue), memory_per_agent_bytes => maps:get(memory_per_agent_bytes, Last, null)},
      provision_ms => maps:get(provision_ms, Run, null),
      conjunctions => swarm_conj:summary(),
      commands => maps:filter(fun(K, _) -> is_binary(K) end, Last),
      known_limitations => [<<"one node; two-body orbits without perturbations">>,
                            <<"reference_epoch_utc is nominal; the Sun model is synthetic">>,
                            <<"latency, learning and recovery figures are not measured in this scenario">>],
      reproduce => #{post => <<"/v1/runs">>, body => #{scenario_id => maps:get(scenario_id, Run),
                                                        params => maps:without([seed], maps:get(params, Run)),
                                                        seed => maps:get(seed, Run)}}}.

%% The run's result from stated criteria: pass when all pass, fail when one fails,
%% incomplete while something is still pending (a conjunction not passed yet).
evaluate(Run, Series) ->
    P = maps:get(params, Run, #{}),
    Last = case Series of [] -> #{}; _ -> lists:last(Series) end,
    ByL = maps:get(by_lifecycle, Last, #{}),
    Target = maps:get(population_target, Run),
    Active = maps:get(population_active, Last, null),
    Lost = maps:get(failed, ByL, 0) + maps:get(disposed, ByL, 0),
    Rates = [R || #{sim_rate := R} <- Series, is_number(R)],
    Rate = maps:get(acceleration_factor, Run, maps:get(rate, P, null)),
    %% no satellite lost (a formation run has the formations' satellites besides the target)
    Common = [crit(population_kept, is_integer(Active) andalso Active >= Target andalso Lost =:= 0,
                   #{target => Target, active => Active, failed_or_disposed => Lost}),
              case length(Rates) >= 3 andalso is_number(Rate) of
                  false -> #{criterion => rate_held, result => pending, detail => #{why => <<"fewer than 3 samples">>}};
                  true ->
                      Mean = lists:sum(Rates) / length(Rates),
                      crit(rate_held, Mean >= 0.9 * Rate, #{requested => Rate, measured_mean => Mean, needed => 0.9 * Rate})
              end],
    Conj = case maps:get(scenario_id, Run) of
        <<"collision">> ->
            T = maps:get(target_m, P),
            Evs = catch_list(fun() -> swarm_conj:events(0) end),
            Prob = maps:get(decision, P, <<"miss">>) =:= <<"probability">>,
            Thr = maps:get(pc_threshold, P, 1.0e-4),
            Hbr = maps:get(hard_body_m, P, 10.0),
            %% by probability: a threat is a pass whose probability was over the threshold
            %% when it was detected, and it is kept when the probability is under it at the pass
            Threats = case Prob of
                          true -> [E || #{pc_at_detection := Pc0} = E <- Evs, is_number(Pc0), Pc0 > Thr];
                          false -> [E || #{miss_at_detection_m := M0} = E <- Evs, M0 < T]
                      end,
            _ = Run,
            %% a compromise is short of the target too: not resolved, like an escalation
            Escalated = [maps:get(event_id, E) || #{response_status := St} = E <- Threats, St =:= escalated orelse St =:= compromised],
            Unresolved = [maps:get(event_id, E) || #{response_status := St} = E <- Threats, St =/= resolved, St =/= escalated,
                                                   St =/= compromised],
            Passed = [E || E <- Threats, maps:get(passed, E, false)],
            Short = case Prob of
                        true -> [maps:get(event_id, E) || #{pc := Pc} = E <- Passed, is_number(Pc), Pc > 1.5 * Thr];
                        false -> [maps:get(event_id, E) || #{miss_distance_m := M} = E <- Passed, M < 0.95 * T]
                    end,
            %% judged with the objects' true orbits: no pass within the two bodies' radius
            Hits = [maps:get(event_id, E) || #{true_miss_m := Tm} = E <- Evs, maps:get(passed, E, false),
                                             is_number(Tm), Tm < Hbr],
            [crit(conjunctions_found, Threats =/= [], #{below_target => length(Threats)}),
             case {Escalated, Unresolved} of
                 {[], []} -> crit(conjunctions_resolved, true, #{resolved => length(Threats)});
                 {[_ | _], _} -> crit(conjunctions_resolved, false, #{escalated => Escalated, unresolved => Unresolved});
                 {[], _} -> #{criterion => conjunctions_resolved, result => pending, detail => #{in_progress => Unresolved}}
             end,
             case length(Passed) =:= length(Threats) of
                 true -> crit(misses_kept, Short =:= [], #{passed => length(Passed), short_of_95pct => Short, target_m => T});
                 false -> #{criterion => misses_kept, result => pending,
                            detail => #{passed => length(Passed), total => length(Threats), short_of_95pct => Short}}
             end,
             crit(no_collision, Hits =:= [], #{true_passes_within_hard_body => Hits, hard_body_m => Hbr})];
        <<"formation">> ->
            Fs = catch_list(fun() -> swarm_formations:list() end),
            Errs = [E || #{members := Ms} <- Fs, #{error_m := E} <- Ms, is_number(E)],
            Seps = [S || #{history := H} <- Fs, #{min_sep_m := S} <- H],
            [crit(formations_kept, Errs =/= [] andalso lists:max(Errs) =< 30.0,
                  #{formations => length(Fs), max_error_m => case Errs of [] -> null; _ -> lists:max(Errs) end,
                    limit_m => 30.0}),
             crit(separation_kept, Seps =/= [] andalso lists:min(Seps) >= 100.0,
                  #{min_separation_m => case Seps of [] -> null; _ -> lists:min(Seps) end, limit_m => 100.0})];
        _ -> []
    end,
    Cs = Common ++ Conj,
    Result = case {[x || #{result := fail} <- Cs], [x || #{result := pending} <- Cs]} of
        {[_ | _], _} -> fail;
        {[], [_ | _]} -> incomplete;
        {[], []} -> pass
    end,
    #{result => Result, criteria => Cs}.

crit(Name, true, Detail) -> #{criterion => Name, result => pass, detail => Detail};
crit(Name, false, Detail) -> #{criterion => Name, result => fail, detail => Detail}.

%% -- helpers --------------------------------------------------------------------------------

body(R0) ->
    {ok, B, R} = read(R0, <<>>),
    case B of
        <<>> -> {#{}, R};
        _ -> try {json:decode(B), R} catch _:_ -> throw({http, 400, invalid_json}) end
    end.

read(R0, Acc) ->
    case cowboy_req:read_body(R0) of
        {ok, B, R} -> {ok, <<Acc/binary, B/binary>>, R};
        {more, B, R} -> read(R, <<Acc/binary, B/binary>>)
    end.

health([]) -> ok;
health(As) -> case lists:member(propulsion_fault, As) of true -> critical; false -> warning end.
severity(propulsion_fault) -> critical;
severity(_) -> warning.

code(X, L) -> length(lists:takewhile(fun(Y) -> Y =/= X end, L)).
qs(K, Qs, D) -> proplists:get_value(K, Qs, D).
int(B) -> try binary_to_integer(B) catch _:_ -> throw({http, 400, {not_an_integer, B}}) end.
vec({X, Y, Z}) -> [X, Y, Z].
bin(A) when is_atom(A) -> atom_to_binary(A);
bin(B) when is_binary(B) -> B;
bin(X) -> iolist_to_binary(io_lib:format("~p", [X])).
iso(Ms) -> list_to_binary(calendar:system_time_to_rfc3339(Ms, [{unit, millisecond}, {offset, "Z"}])).
build() -> list_to_binary(os:getenv("SWARM_BUILD", "dev")).
count_by(F, L) -> lists:foldl(fun(X, M) -> maps:update_with(F(X), fun(C) -> C + 1 end, 1, M) end, #{}, L).

jsonable(M) when is_map(M) -> maps:from_list([{jkey(K), jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable({X, Y, Z}) when is_float(X), is_float(Y), is_float(Z) -> [X, Y, Z];
jsonable(X) when is_tuple(X); is_pid(X); is_reference(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(undefined) -> null;
jsonable(infinity) -> null;
jsonable(X) -> X.

jkey(K) when is_atom(K); is_binary(K) -> K;
jkey(K) -> iolist_to_binary(io_lib:format("~0p", [K])).
