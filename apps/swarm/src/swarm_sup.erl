%% swarm_sup.erl
%% The partitions' supervisors and steppers. It also holds the owners' lookup
%% tables, so they live as long as the application, not as long as any owner.
-module(swarm_sup).
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() -> supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    swarm:cache_names(),
    _ = ets:new(swarm_owners, [named_table, public, set, {read_concurrency, true}, {write_concurrency, true}]),
    swarm_limits:load(),
    swarm_safety:load_policy(),
    Ns = lists:seq(0, swarm:partitions() - 1),
    [ets:new(swarm:members(N), [named_table, public, set, {write_concurrency, true}]) || N <- Ns],
    %% the partitions' stores when not on disk (swarm_store), and the quarantine
    [ets:new(list_to_atom("swarm_store_" ++ integer_to_list(N)), [named_table, public, set, {write_concurrency, true}])
     || N <- Ns, not swarm_store:durable()],
    _ = ets:new(swarm_quarantine, [named_table, public, set]),
    _ = ets:new(swarm_mgr_epochs, [named_table, public, set]),
    _ = ets:new(swarm_mgr_goals, [named_table, public, set]),
    _ = ets:new(swarm_procedure_versions, [named_table, public, set]),
    _ = ets:new(swarm_procedure_stats, [named_table, public, set, {write_concurrency, true}]),
    _ = ets:new(swarm_managers, [named_table, public, set, {read_concurrency, true}, {write_concurrency, true}]),
    Parts = [#{id => {partition, N}, start => {swarm_part_sup, start_link, [N]}, type => supervisor} || N <- Ns]
         ++ [#{id => {keeper, N}, start => {swarm_keeper, start_link, [N]}} || N <- Ns]
         ++ [#{id => {managers, N}, start => {swarm_mgr_sup, start_link, [N]}, type => supervisor} || N <- Ns]
         ++ [#{id => {stepper, N}, start => {swarm_stepper, start_link, [N]}} || N <- Ns]
         ++ [#{id => {safety, N}, start => {swarm_safety_shard, start_link, [N]}} || N <- Ns]
         ++ [#{id => swarm_model, start => {swarm_model, start_link, []}},
             #{id => swarm_procedures, start => {swarm_procedures, start_link, []}}]
         ++ [#{id => swarm_metrics, start => {swarm_metrics, start_link, []}}
             || application:get_env(swarm, metrics, true)],
    {ok, {#{strategy => one_for_one, intensity => 5, period => 60}, Parts}}.
