%% swarm_sat_api.erl
%% The satellites' own HTTP API, which their eagent owners call (eagent's
%% device_api tool, api_base_url http://127.0.0.1:<port>/sats/<id>), served by
%% the engine on the loopback only (swarm_api_app, with eagent owners). It
%% reaches only the simulation's satellites. Originally bench/eagent_ops:
%%   GET  /sats/<id>/status     the satellite's state (sat_owner:status/1)
%%   POST /sats/<id>/commands   {"type": "safe_hold" | "resume"}, or
%%                              {"type": "burn", "direction": "prograde" | "retrograde", "duration_s": N}
%%                              (a burn starts now; the Safety Validator decides it), or
%%                              {"type": "formation_consent", "formation": F, "maneuver": "relocation" | "reshape"}
%%                              (the owner's consent to its formation's maneuver, to the formation's manager)
%% A command goes to the satellite with its current state version and manager
%% epoch and a 10-minute (simulated) deadline; the satellite decides with its
%% own checks (sat_owner:command/2). Any other type is refused here.
-module(swarm_sat_api).
-export([init/2]).

init(Req0, State) ->
    Id = cowboy_req:binding(id, Req0),
    {Code, Body, Req} = case {cowboy_req:method(Req0), cowboy_req:binding(op, Req0), swarm:whereis(Id)} of
        {_, _, undefined} -> {404, #{error => unknown_satellite}, Req0};
        {<<"GET">>, <<"status">>, Pid} -> {200, sat_owner:status(Pid), Req0};
        {<<"POST">>, <<"commands">>, Pid} ->
            {ok, Raw, R1} = cowboy_req:read_body(Req0),
            {C, B} = command(Pid, Id, catch json:decode(Raw)),
            {C, B, R1};
        _ -> {404, #{error => not_found}, Req0}
    end,
    {ok, cowboy_req:reply(Code, #{<<"content-type">> => <<"application/json">>},
                          json:encode(jsonable(Body)), Req), State}.

command(Pid, Id, #{<<"type">> := T}) when T =:= <<"safe_hold">>; T =:= <<"resume">> ->
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("eagent-~s-~p", [Id, erlang:unique_integer([positive])])),
    case sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => binary_to_atom(T),
                                  expected_state_version => V, source_epoch => E,
                                  deadline_sim_ns => Now + 600_000_000_000}) of
        {accepted, Out} -> {200, Out};
        {S, Out} -> {409, Out#{status => S}}
    end;
command(Pid, Id, #{<<"type">> := <<"burn">>, <<"direction">> := D, <<"duration_s">> := S})
  when (D =:= <<"prograde">> orelse D =:= <<"retrograde">>), is_number(S), S > 0 ->
    #{state_version := V, manager_epoch := E, sim_ns := Now} = sat_owner:status(Pid),
    Cmd = iolist_to_binary(io_lib:format("eagent-~s-~p", [Id, erlang:unique_integer([positive])])),
    case sat_owner:command(Pid, #{command_id => Cmd, idempotency_key => Cmd, type => burn,
                                  expected_state_version => V, source_epoch => E,
                                  deadline_sim_ns => Now + 600_000_000_000,
                                  payload => #{direction => binary_to_atom(D), duration_s => float(S), start_ns => Now}}) of
        {accepted, Out} -> {200, Out};
        {St, Out} -> {409, Out#{status => St}}
    end;
command(_, Id, #{<<"type">> := <<"formation_consent">>, <<"formation">> := F, <<"maneuver">> := K}) ->
    case swarm_formations:consent(Id, F, K) of
        ok -> {200, #{consent => recorded, formation => F, maneuver => K}};
        {error, Why} -> {409, #{error => Why}}
    end;
command(_, _, _) ->
    {400, #{error => <<"type must be safe_hold, resume, burn with direction (prograde or retrograde) and duration_s, "
                       "or formation_consent with formation and maneuver">>}}.

jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(undefined) -> null;
jsonable(X) -> X.
