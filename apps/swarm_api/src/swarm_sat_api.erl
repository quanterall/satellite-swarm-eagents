%% swarm_sat_api.erl
%% The satellites' own HTTP API, which their eagent owners call (eagent's
%% device_api tool, api_base_url http://127.0.0.1:<port>/sats/<id>), served by
%% the engine on the loopback only (swarm_api_app, with eagent owners). It
%% reaches only the simulation's satellites. Its logic is eSE's
%% (ese_device_api: status, safe_hold, resume, and the satellite's own
%% commands from sat_entity:api_command/3: a burn, a formation consent).
-module(swarm_sat_api).
-export([init/2]).

init(Req0, State) ->
    {ok, Raw, Req} = case cowboy_req:has_body(Req0) of
        true -> cowboy_req:read_body(Req0);
        false -> {ok, <<>>, Req0}
    end,
    {Code, Body} = ese_device_api:handle(cowboy_req:method(Req), cowboy_req:binding(id, Req),
                                         cowboy_req:binding(op, Req), Raw),
    {ok, cowboy_req:reply(Code, #{<<"content-type">> => <<"application/json">>},
                          json:encode(jsonable(Body)), Req), State}.

jsonable(M) when is_map(M) -> maps:from_list([{K, jsonable(V)} || {K, V} <- maps:to_list(M)]);
jsonable(L) when is_list(L) -> [jsonable(X) || X <- L];
jsonable(X) when is_tuple(X) -> iolist_to_binary(io_lib:format("~0p", [X]));
jsonable(undefined) -> null;
jsonable(X) -> X.
