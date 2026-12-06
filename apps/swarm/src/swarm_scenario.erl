%% swarm_scenario.erl
%% What a scenario does at a point of simulation time, run by the clock as a
%% scheduled event (swarm_clock:schedule/1). The clock runs it after every
%% partition reached that time and before the next step, so it sees each
%% satellite's state as of that time, the same on every run.
-module(swarm_scenario).

-export([command/4, burn_event/6]).

%% Send a satellite a command at its current state version.
command(SatId, Type, Payload, Key) ->
    case swarm:whereis(SatId) of
        undefined -> {error, not_found};
        Pid ->
            #{state_version := V, sim_ns := Now, manager_epoch := E} = sat_owner:status(Pid),
            sat_owner:command(Pid, #{command_id => Key, idempotency_key => Key, type => Type,
                                     expected_state_version => V, source_epoch => E,
                                     deadline_sim_ns => Now + 60_000_000_000, payload => Payload})
    end.

%% A clock event that starts a burn of Duration seconds at AtNs.
burn_event(SatId, AtNs, Direction, DurationS, Priority, EventId) ->
    #{sim_ns => AtNs, priority => Priority, partition => swarm:partition(SatId), event_id => EventId,
      mfa => {?MODULE, command, [SatId, burn, #{direction => Direction, duration_s => DurationS}, EventId]}}.
