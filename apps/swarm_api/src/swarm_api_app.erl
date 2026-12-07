%% swarm_api_app.erl
%% The engine's HTTP interface (INTERFACE.md, contract v0.1 with the engine's
%% review of 6 December 2026): read the runs, the constellation, its hierarchy,
%% events and metrics; start, pause, resume and stop runs.
%%
%% Settings (app env swarm_api, or the environment, which wins):
%%   port   SWARM_API_PORT   [8600]
%%   bind   SWARM_API_BIND   ["127.0.0.1"]   (in the container: "0.0.0.0")
%%   token  SWARM_API_TOKEN_FILE             a file holding the one bearer token;
%%                                           only its SHA-256 is kept in memory
%%   auth   SWARM_API_AUTH   [on]            off: no token checked (local development only)
%%   control SWARM_API_CONTROL [true]        false: every control call is refused (403)
%% Simulation only: nothing here reaches a real spacecraft or ground system.
-module(swarm_api_app).
-behaviour(application).
-export([start/2, stop/1, setting/2, eagent/0]).

%% is eagent running in this node, for owners = eagent
eagent() -> persistent_term:get(swarm_api_eagent, false).

start(_Type, _Args) ->
    ok = start_eagent(),
    {ok, Sup} = swarm_api_sup:start_link(),
    ok = swarm_api_h:load_token(),
    Port = setting(port, "SWARM_API_PORT"),
    {ok, Ip} = inet:parse_address(setting(bind, "SWARM_API_BIND")),
    Dispatch = cowboy_router:compile([{'_', [{"/v1/[...]", swarm_api_h, []}]}]),
    {ok, _} = cowboy:start_clear(swarm_api_http, #{socket_opts => [{ip, Ip}, {port, Port}]},
                                 #{env => #{dispatch => Dispatch}}),
    logger:notice("[swarm_api] listening on ~s:~p", [inet:ntoa(Ip), Port]),
    {ok, Sup}.

stop(_State) ->
    _ = cowboy:stop_listener(swarm_api_http),
    ok.

%% eagent in the same node, for runs with owners = eagent: with SWARM_EAGENT=on
%% and eagent's code on the path. Its settings come from the environment
%% (AGENTS_*, VLLM_BASE_URL, LLM_MODEL, MODEL_MAX_CONCURRENT: see the Dockerfile),
%% sized for a fleet here: 30 samples per metric, up to 100,000 metric series.
%% On the loopback only: the scripted stand-in model (127.0.0.1:18491, used when
%% VLLM_BASE_URL points there) and the satellites' own API (127.0.0.1:18492).
-define(EAGENT_APPS, [jsx, thoas, cowboy, gun, emqtt, models, vecstore, agents, stem, mqtt_bridge, sandbox,
                      ncm, web, learn, tools]).

start_eagent() ->
    case {os:getenv("SWARM_EAGENT", "off"), code:which(eagent_chat)} of
        {"on", F} when is_list(F) ->
            ok = application:load(agents),
            application:set_env(agents, metrics_max_samples, 30),
            application:set_env(agents, metrics_max_series, 100_000),
            [case application:ensure_all_started(A) of
                 {ok, _} -> ok;
                 {error, R} -> logger:error("[swarm_api] eagent: ~p did not start: ~p", [A, R]), error({eagent, A, R})
             end || A <- ?EAGENT_APPS],
            Lo = {127, 0, 0, 1},
            {ok, _} = cowboy:start_clear(swarm_standin_model, #{socket_opts => [{ip, Lo}, {port, 18491}]},
                                         #{env => #{dispatch => cowboy_router:compile(
                                             [{'_', [{"/v1/chat/completions", swarm_standin_model, []}]}])}}),
            {ok, _} = cowboy:start_clear(swarm_sat_api, #{socket_opts => [{ip, Lo}, {port, 18492}]},
                                         #{env => #{dispatch => cowboy_router:compile(
                                             [{'_', [{"/sats/:id/:op", swarm_sat_api, []}]}])}}),
            persistent_term:put(swarm_api_eagent, true),
            logger:notice("[swarm_api] eagent started; model ~s", [os:getenv("VLLM_BASE_URL", "")]),
            ok;
        _ ->
            persistent_term:put(swarm_api_eagent, false),
            ok
    end.

%% an app env setting, overridden by an environment variable
setting(Key, Env) ->
    Default = application:get_env(swarm_api, Key, undefined),
    case os:getenv(Env) of
        false -> Default;
        V when is_integer(Default) -> list_to_integer(V);
        V when is_boolean(Default) -> V =:= "true";
        V when is_atom(Default) -> list_to_atom(V);
        V -> V
    end.
