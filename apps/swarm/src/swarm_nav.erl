%% swarm_nav.erl
%% Navigation uncertainty: what a manager knows of a satellite's state is not the
%% state itself. Pure and deterministic. Switched by the app env swarm navigation =
%% exact (default: managers read the true states, as before) | dgnss | gnss.
%%
%% A measured state is the true one plus two errors, each drawn anew every minute of
%% simulated time:
%%   common     the same for every satellite at that minute (the errors GNSS receivers
%%              near each other share: ephemeris, clocks, the atmosphere's delay)
%%   own        each satellite's own (its receiver's noise, multipath)
%% Between two satellites close together the common error cancels, so their relative
%% state is known far better than either absolute one, as with differential GNSS.
%% The values (1-sigma, per axis) are synthetic, of the order of filtered navigation
%% solutions, not any receiver's:
%%   dgnss   absolute 1 m and 1 cm/s, relative 0.1 m and 0.1 mm/s
%%   gnss    absolute 5 m and 5 cm/s, relative 1 m and 1 mm/s
%% (For a formation velocity matters most: an along-track velocity error of 1 mm/s
%% reads as an offset of the mean orbit of ~1.8 m, a drift of ~17 m an orbit.)
-module(swarm_nav).

-export([mode/0, sigma/1, measure/4]).

-define(NS, 1000000000).
-define(BUCKET_NS, (60 * ?NS)).

mode() -> application:get_env(swarm, navigation, exact).

sigma(exact) -> none;
sigma(dgnss) -> #{abs_m => 1.0, abs_mps => 0.01, rel_m => 0.1, rel_mps => 0.0001};
sigma(gnss) -> #{abs_m => 5.0, abs_mps => 0.05, rel_m => 1.0, rel_mps => 0.001}.

%% The state of satellite Id at the time Now ({R, V}) as navigation gives it
measure(exact, _, _, RV) -> RV;
measure(Mode, Id, Now, {R, V}) ->
    #{abs_m := Am, abs_mps := Av, rel_m := Rm, rel_mps := Rv} = sigma(Mode),
    B = Now div ?BUCKET_NS,
    %% the common part carries the absolute error; with the own part the total is
    %% about the absolute sigma, and the difference of two satellites' errors has
    %% the relative one (two own parts: rel / sqrt 2 each)
    Own = math:sqrt(0.5),
    {Cr, Cv} = draw({common, B}),
    {Or, Ov} = draw({Id, B}),
    {swarm_orbit:add(R, swarm_orbit:add(swarm_orbit:scale(Am, Cr), swarm_orbit:scale(Rm * Own, Or))),
     swarm_orbit:add(V, swarm_orbit:add(swarm_orbit:scale(Av, Cv), swarm_orbit:scale(Rv * Own, Ov)))}.

%% two vectors of independent standard normal values, fixed by Key
draw(Key) ->
    S0 = rand:seed_s(exsss, {erlang:phash2(Key), erlang:phash2({Key, 1}), erlang:phash2({Key, 2})}),
    {L, _} = lists:foldl(fun(_, {Acc, S}) -> {X, S1} = rand:normal_s(S), {[X | Acc], S1} end, {[], S0}, lists:seq(1, 6)),
    [A, B, C, D, E, F] = L,
    {{A, B, C}, {D, E, F}}.
