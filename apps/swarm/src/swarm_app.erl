%% swarm_app.erl
%% The satellites as eSE's domain: eSE's entity and its eagent owners' agent part
%% are sat_entity and its Safety Validator's rules sat_rules, unless set
%% otherwise; then eSE's tree (ese_sup).
-module(swarm_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    [application:set_env(ese, K, V) || {K, V} <- [{entity, sat_entity}, {safety_rules, sat_rules}, {agent, sat_entity}],
                                       application:get_env(ese, K) =:= undefined],
    ese_sup:start_link().

stop(_State) -> ok.
