%% swarm_eagent.erl
%% Real eagent instances as the satellites' owner agents (eagent,
%% https://github.com/quanterall/eagent), running in the same Erlang node.
%%
%% The satellite process (sat_owner) stays the device: its state, the physics,
%% commands and the Safety Validator. Its owner is a full eagent instance, as
%% eagent is meant to be used: a profile with the satellite's metrics and their
%% normal ranges and instructions naming the satellite; eagent's monitor checks
%% the readings and opens eagent's alerts, with a model analysis when asked;
%% eagent's agent answers questions about it. Each cluster has an eagent
%% instance too, which its satellites depend on (eagent's owner-to-owner
%% consultation).
%%
%% With the app env eagent_device_api = BaseUrl, each satellite's eagent may act
%% on it: its profile has api_base_url BaseUrl/<id> with write access and an
%% owner (eagent_owner_name, default "operator"), so a command the agent sends
%% waits in eagent's approvals for that owner (eagent_approvals) and reaches the
%% satellite only when approved. The HTTP API itself is served outside this
%% module (bench/eagent_ops: eo_sat_api); the satellite applies a command with
%% its own checks (sat_owner:command/2).
%%
%% With the app env eagent_owners = true, each satellite records its readings
%% into eagent after every clock step (readings/2). eagent must be running in
%% the node (its applications started); this module only calls its API.
-module(swarm_eagent).

-export([enabled/0, attach_cluster/2, attach_formation/1, attach/1, readings/2, profile/1, rejected/0]).

enabled() -> application:get_env(swarm, eagent_owners, false).

%% The cluster's own eagent instance: a component that its satellites depend on.
attach_cluster(ClusterId, Plane) ->
    {ok, _} = device_profiles:put_profile(#{
        <<"id">> => ClusterId, <<"name">> => <<"Cluster ", ClusterId/binary>>, <<"kind">> => <<"component">>,
        <<"tools">> => [<<"device_metrics">>],
        <<"description">> => iolist_to_binary(["Manager of a cluster of satellites in plane ", Plane, "."]),
        <<"instructions">> => <<"You coordinate the satellites of this cluster. Their owners depend on you.">>}),
    ok.

%% A physical formation's own eagent instance: its satellites depend on it (as on
%% their cluster's), and their owners consult it.
attach_formation(FormationId) ->
    {ok, _} = device_profiles:put_profile(#{
        <<"id">> => FormationId, <<"name">> => <<"Formation ", FormationId/binary>>, <<"kind">> => <<"component">>,
        <<"tools">> => [<<"device_metrics">>],
        <<"description">> => <<"A physical formation: satellites keeping relative orbits around a reference satellite.">>,
        <<"instructions">> => <<"You coordinate the formation's satellites. Their owners depend on you.">>}),
    ok.

%% A satellite's eagent owner.
attach(Spec) ->
    {ok, _} = device_profiles:put_profile(profile(Spec)),
    ok.

profile(#{id := Id} = Spec) ->
    L = swarm_limits:get(),
    Metric = fun(Name, Unit, Desc, Range) -> maps:merge(#{<<"name">> => Name, <<"unit">> => Unit, <<"description">> => Desc}, Range) end,
    Api = case application:get_env(swarm, eagent_device_api, undefined) of
        undefined -> #{};
        Base -> #{<<"api_base_url">> => iolist_to_binary([Base, "/", Id]), <<"api_access">> => <<"read_write">>,
                  <<"owner">> => #{<<"name">> => application:get_env(swarm, eagent_owner_name, <<"operator">>)}}
    end,
    maps:merge(Api, #{<<"id">> => Id, <<"name">> => <<"Satellite ", Id/binary>>, <<"kind">> => <<"device">>,
      <<"tools">> => [<<"device_metrics">>],
      <<"description">> => iolist_to_binary(["Simulated satellite in shell ", maps:get(shell, Spec), "."]),
      <<"metrics">> => [Metric(<<"altitude_km">>, <<"km">>, <<"mean altitude">>, #{}),
                        Metric(<<"battery_wh">>, <<"Wh">>, <<"battery energy">>, #{<<"min">> => maps:get(battery_min_wh, L)}),
                        Metric(<<"temp_k">>, <<"K">>, <<"temperature">>, #{<<"min">> => maps:get(temp_min_k, L),
                                                                         <<"max">> => maps:get(temp_max_k, L)}),
                        Metric(<<"propellant_kg">>, <<"kg">>, <<"propellant left">>,
                               #{<<"min">> => maps:get(propellant_reserve_kg, L)})]
                     %% a member of a physical formation: its distance from its place in it
                     ++ [Metric(<<"formation_error_m">>, <<"m">>, <<"distance from its place in the formation">>,
                                #{<<"max">> => 30.0}) || is_map_key(formation, Spec)],
      <<"monitor">> => #{<<"every_minutes">> => 1, <<"window_minutes">> => 1, <<"cooldown_minutes">> => 10,
                         <<"analyze">> => application:get_env(swarm, eagent_analyze, true)},
      <<"depends_on">> => case maps:get(cluster_mgr, Spec, undefined) of undefined -> []; C -> [C] end
                          ++ [F || F <- [maps:get(formation, Spec, undefined)], F =/= undefined],
      <<"instructions">> => iolist_to_binary(["You are the owner agent of simulated satellite ", Id,
                                              ". Read its metrics with device_metrics (device \"", Id,
                                              "\") before answering. Answer briefly.", api_manual(Api, L)])}).

%% The satellite's operating manual, when its owner may act on it.
api_manual(Api, _) when map_size(Api) =:= 0 -> [];
api_manual(_, L) ->
    io_lib:format("~n~nThe satellite's API (device_api): GET /status returns its state; POST /commands with "
                  "{\"type\": \"safe_hold\"} puts it in safe hold (payload off, no burns), "
                  "{\"type\": \"resume\"} returns it to operation; {\"type\": \"burn\", \"direction\": "
                  "\"prograde\" or \"retrograde\", \"duration_s\": seconds} starts a thruster burn now (the "
                  "satellite's Safety Validator may refuse it). A command waits for your human owner's "
                  "approval before it is sent.~n"
                  "Burns are made only as the cluster's manager plans them (collision avoidance, station keeping): "
                  "send exactly the direction and duration it gives, after checking the satellite can do it.~n"
                  "A satellite in a formation: when the formation's manager asks for consent to a maneuver of the "
                  "whole formation (relocation, reshape), check the satellite (battery, propellant) and, if it can "
                  "take part, send {\"type\": \"formation_consent\", \"formation\": id, \"maneuver\": kind}.~n"
                  "Operating rule: if battery_wh is below its minimum of ~p Wh, the satellite is put in safe hold. "
                  "Check the readings yourself before acting; do not act on a report alone.",
                  [maps:get(battery_min_wh, L)]).

%% A satellite's readings after a step, into eagent's metric store.
%% Readings eagent refuses (e.g. beyond its metrics_max_series) are counted, not
%% ignored: rejected/0.
readings(Id, #{} = R) ->
    case device_metrics:record(Id, R, erlang:system_time(millisecond)) of
        {ok, #{rejected := []}} -> ok;
        {ok, #{rejected := Rej}} -> count_rejected(length(Rej)), {rejected, Rej};
        Other -> count_rejected(map_size(R)), Other
    end.

count_rejected(N) ->
    C = case persistent_term:get({?MODULE, rejected}, undefined) of
        undefined -> R = counters:new(1, [write_concurrency]), persistent_term:put({?MODULE, rejected}, R), R;
        R -> R
    end,
    counters:add(C, 1, N).

rejected() ->
    case persistent_term:get({?MODULE, rejected}, undefined) of
        undefined -> 0;
        C -> counters:get(C, 1)
    end.
