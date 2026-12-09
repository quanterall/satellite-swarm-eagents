%% swarm_eagent.erl
%% The satellites' group agents for eSE's eagent owners (ese_eagent): a
%% cluster's and a physical formation's eagent instance, which their
%% satellites depend on. A satellite's own eagent owner is ese_eagent's, with
%% sat_entity's part (ese_agent).
-module(swarm_eagent).

-export([attach_cluster/2, attach_formation/1]).

%% The cluster's own eagent instance: a component that its satellites depend on.
attach_cluster(ClusterId, Plane) ->
    ese_eagent:attach_group(ClusterId, #{
        name => <<"Cluster ", ClusterId/binary>>,
        description => iolist_to_binary(["Manager of a cluster of satellites in plane ", Plane, "."]),
        instructions => <<"You coordinate the satellites of this cluster. Their owners depend on you.">>}).

%% A physical formation's own eagent instance: its satellites depend on it (as on
%% their cluster's), and their owners consult it.
attach_formation(FormationId) ->
    ese_eagent:attach_group(FormationId, #{
        name => <<"Formation ", FormationId/binary>>,
        description => <<"A physical formation: satellites keeping relative orbits around a reference satellite.">>,
        instructions => <<"You coordinate the formation's satellites. Their owners depend on you.">>}).
