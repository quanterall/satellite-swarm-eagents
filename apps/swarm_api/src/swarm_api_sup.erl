%% swarm_api_sup.erl
-module(swarm_api_sup).
-behaviour(supervisor).
-export([start_link/0, init/1]).

start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    {ok, {#{strategy => one_for_one, intensity => 5, period => 60},
          [#{id => swarm_conj, start => {swarm_conj, start_link, []}},
           #{id => swarm_formations, start => {swarm_formations, start_link, []}},
           #{id => swarm_runs, start => {swarm_runs, start_link, []}}]}}.
