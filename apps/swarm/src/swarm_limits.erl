%% swarm_limits.erl
%% The limits every owner checks its state against, and the default thruster, shared by all of them in
%% persistent_term (read without copying, so a million owners do not each
%% hold a copy). Values are synthetic scenario defaults (§10.5, Appendix C),
%% overridden by the app env `limits`.
-module(swarm_limits).

-export([load/0, get/0, defaults/0]).

-define(KEY, {?MODULE, limits}).

defaults() ->
    #{battery_min_wh => 400.0,
      temp_min_k => 220.0,
      temp_max_k => 350.0,
      propellant_reserve_kg => 2.0,
      max_active_alerts => 8,
      %% the generic electric thruster every satellite has unless its spec says
      %% otherwise: synthetic values, not any operator's (§10.5)
      thrust_n => 0.05,
      isp_s => 1500.0,
      thruster_efficiency => 0.5,
      %% power and heat (swarm_power), synthetic: an orbital compute satellite whose
      %% solar power about balances its loads over an orbit with ~38% in shadow
      battery_capacity_wh => 5000.0,
      solar_w => 3000.0,
      housekeeping_w => 300.0,
      payload_w => 1500.0,
      heat_capacity_j_per_k => 2.0e5,
      conductance_w_per_k => 50.0,
      env_temp_k => 250.0,
      absorbed_solar_w => 1500.0}.

load() ->
    persistent_term:put(?KEY, maps:merge(defaults(), application:get_env(swarm, limits, #{}))).

get() -> persistent_term:get(?KEY, defaults()).
