%% sat_owner.erl
%% The owner of one simulated satellite: its API. The owner itself is eSE's
%% generic owner (ese_owner: versions, commands at the current version,
%% deadline and manager epoch, idempotency, alerts, safe hold, every burn
%% through the Safety Validator, snapshots and recovery); what is particular
%% to a satellite (its orbit, burns, power, thermal, station-keeping) is
%% sat_entity.
-module(sat_owner).

-export([start_link/1, telemetry/2, telemetry_sync/2, command/2, status/1, hot_state/1, physics_state/1,
         inject_fault/2]).

%% -- API ----------------------------------------------------------------------

%% Spec: #{id, shell, plane, cluster, pos_m, vel_mps, mass_kg, propellant_kg,
%% battery_wh, temp_k, sim_ns}, or {restore, Id}.
start_link(Spec) -> ese_owner:start_link(sat_entity, Spec).

%% A sensor sample: #{sim_ns, and any of battery_wh, temp_k}. The orbit, mass
%% and propellant are not sensor readings here: they change only through the
%% physics (or a fault injection). A sample older than the last one is
%% ignored, so a late sample never overwrites newer readings; a sample never
%% moves the owner's simulation time.
%% Asynchronous; telemetry_sync/2 waits for it and says whether it was used.
telemetry(Pid, Sample) -> gen_server:cast(Pid, {telemetry, Sample}).
telemetry_sync(Pid, Sample) -> gen_server:call(Pid, {telemetry, Sample}).

%% A command envelope (§14.2): #{command_id, idempotency_key, type,
%% expected_state_version, source_epoch, deadline_sim_ns, payload}.
%% {accepted | rejected, Outcome}.
command(Pid, Env) -> gen_server:call(Pid, {command, Env}).

%% Faults for tests and scenarios (§14.3 FaultInjection):
%%   invalid_state   the orbit becomes invalid: safe hold (SAT-010)
%%   propulsion      the thruster fails: alert, no burn approved
%%   battery         battery cells fail: its capacity drops to 200 Wh (sat_entity), below
%%                   the battery limit, so the satellite stays degraded until cleared
%%   clear           all cleared (a held satellite still needs a resume)
inject_fault(Pid, Fault) -> gen_server:call(Pid, {fault, Fault}).

%% The physical state, for checks and replay comparisons.
physics_state(Pid) -> gen_server:call(Pid, physics_state).

%% A concise summary (§8.1: no histories in routine status).
status(Pid) -> gen_server:call(Pid, status).

%% The hot state, serialized as it would be checkpointed (SAT-011).
hot_state(Pid) -> gen_server:call(Pid, hot_state).
