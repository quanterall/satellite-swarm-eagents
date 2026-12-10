%% swarm_geopotential.erl
%% The Earth's gravity field to degree and order 8 with the Earth's rotation: the
%% perturbation modes geopotential and geopotential_drag (swarm_perturb). The math is
%% PQCF's (github.com/quanterall/pqcf), implemented and certified with Lean 4 there at
%% this project's request (docs/requests/PQCF-geopotential.md); this module only wires
%% it to a run:
%%   - the field: EIGEN-6S (priv/eigen-6s.gfc, orekit-data's file) read by pq_icgem, at
%%     the run's epoch with every term (reference, trend, annual and semi-annual), and
%%     its acceleration beyond the point mass by pq_geopotential (Cunningham V/W);
%%   - the Earth-fixed frame by pq_frames, IAU 2006/2000A as in the IERS Conventions
%%     (2010): r_itrs = W R3(GST) N P B r_gcrs. The slow parts (frame bias, precession,
%%     nutation, polar motion, the equation of the equinoxes) are taken at the middle of
%%     each simulated hour, once for all satellites (kept at the run's epoch they drifted
%%     3.5 m a day at the surface, 37 m in ten, mostly precession); the sidereal time is
%%     taken at every force evaluation. Polar motion and UT1 - UTC from the IERS data
%%     (priv/finals2000A.all); a date the data do not cover gets neither (a warning).
%%
%% Times: the engine's T is UTC, seconds after 2000-01-01T12:00 UTC as the calendar counts
%% them. TT and UT1 from it by PQCF's time scales (pq_timescales, the IERS leap-second
%% table) and the IERS data's UT1 - UTC, taken with the frame's slow parts each hour.
%%
%% The engine's own implementation of these (until 10 December 2026) agreed with
%% PQCF's field to 1e-16, without the annual terms (docs/results/fidelity-orekit.md).
-module(swarm_geopotential).

-export([set_epoch/1, epoch/0, accel/2, to_fixed/2, matrix/1, field/1, slow_parts/1]).

-define(KEY, {?MODULE, run}).
-define(N, 8).
-define(JD2000, 2451545.0).

%% The run's epoch, seconds after J2000: the field's coefficients then, and the frame's
%% slow parts.
set_epoch(SecondsAfterJ2000) ->
    T = float(SecondsAfterJ2000),
    Model = pq_icgem:model(parsed(), decimal_year(T), #{n => ?N}),
    persistent_term:put(?KEY, #{epoch => T, prepared => pq_geopotential:prepare(Model, #{central => false})}).

slow_parts(T) -> slow(T).

%% the frame's slow parts for the simulated hour holding T, at the hour's middle: computed
%% once, by whichever process needs them first, and shared
-define(SLOW_S, 3600.0).
slow(T) ->
    #{epoch := E} = run(),
    K = floor((T - E) / ?SLOW_S),
    Key = {?MODULE, slow, E, K},
    case persistent_term:get(Key, undefined) of
        undefined -> S = slow_at(E + (K + 0.5) * ?SLOW_S), persistent_term:put(Key, S), S;
        S -> S
    end.

slow_at(T) ->
    {Xp, Yp, Dut1} = eop(T),
    Dtt = tt_minus_utc(T),
    Ut1 = ut1(T, Dut1), Tt = tt(T, Dtt),
    As = math:pi() / (180 * 3600),
    W = pq_frames:polar_motion(Xp * As, Yp * As, pq_frames:centuries(element(1, Tt), element(2, Tt))),
    Gst = pq_frames:gst06(element(1, Ut1), element(2, Ut1), element(1, Tt), element(2, Tt)),
    Gmst = pq_frames:gmst06(element(1, Ut1), element(2, Ut1), element(1, Tt), element(2, Tt)),
    %% the full transformation then, and its parts without the rotation: N P B
    M = pq_frames:gcrs_to_itrs(Ut1, Tt, Xp * As, Yp * As, #{}),
    Npb = pq_frames:mmul([pq_frames:transpose(pq_frames:r3(Gst)), pq_frames:transpose(W), M]),
    #{w => W, npb => Npb, ee => Gst - Gmst, dut1 => Dut1, dtt => Dtt}.

epoch() -> maps:get(epoch, run()).

run() ->
    case persistent_term:get(?KEY, undefined) of
        undefined -> set_epoch(0.0), persistent_term:get(?KEY);
        R -> R
    end.

%% The field's acceleration beyond the point mass at R (GCRS/J2000 frame) and T seconds
%% after J2000.
accel(R, T) ->
    #{prepared := Pr} = run(),
    M = matrix(T),
    pq_frames:mvec(pq_frames:transpose(M), pq_geopotential:accel(Pr, pq_frames:mvec(M, R))).

%% R (GCRS) in the Earth-fixed frame at T seconds after J2000
to_fixed(R, T) -> pq_frames:mvec(matrix(T), R).

%% GCRS -> ITRS at T: W R3(GST(T)) N P B, the slow parts at the middle of T's hour
matrix(T) ->
    #{w := W, npb := Npb, ee := Ee, dut1 := Dut1, dtt := Dtt} = slow(T),
    {U1, U2} = ut1(T, Dut1), {T1, T2} = tt(T, Dtt),
    pq_frames:mmul([W, pq_frames:r3(pq_frames:gmst06(U1, U2, T1, T2) + Ee), Npb]).

%% the field's acceleration at a position in the Earth-fixed frame (for tests)
field(Ref) -> pq_geopotential:accel(maps:get(prepared, run()), Ref).

ut1(T, Dut1) -> {?JD2000, (T + Dut1) / 86400}.
tt(T, Dtt) -> {?JD2000, (T + Dtt) / 86400}.

%% TT - UTC in seconds at T (32.184 s + the leap seconds then), by PQCF's time scales
tt_minus_utc(T) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:gregorian_seconds_to_datetime(
                                 calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}) + floor(T)),
    Utc = pq_timescales:utc_from_calendar(Y, Mo, D, H, Mi, S + (T - floor(T))),
    {U1, U2} = Utc, {T1, T2} = pq_timescales:utc_to_tt(Utc),
    ((T1 - U1) + (T2 - U2)) * 86400.

%% the epoch as a decimal year (the coefficients' time), from its calendar date
decimal_year(T) ->
    {{Y, Mo, D}, {H, Mi, S}} = calendar:gregorian_seconds_to_datetime(
                                 calendar:datetime_to_gregorian_seconds({{2000, 1, 1}, {12, 0, 0}}) + floor(T)),
    Frac = (H * 3600 + Mi * 60 + S + (T - floor(T))) / 86400,
    pq_icgem:decimal_year(io_lib:format("~4..0B~2..0B~2..0B~s", [Y, Mo, D, tl(float_to_list(Frac, [{decimals, 6}]))])).

%% the pole (arcseconds) and UT1 - UTC (seconds) at the epoch; none outside the data
eop(T) ->
    Mjd = 51544.5 + T / 86400,
    try pq_frames:eop_at(eop_table(), Mjd)
    catch throw:{frames, {no_eop, _}} ->
        logger:warning("[swarm_geopotential] no Earth orientation data for MJD ~.1f: pole and UT1 - UTC taken as 0", [Mjd]),
        {0.0, 0.0, 0.0}
    end.

parsed() -> cached(parsed, fun() -> {ok, P} = pq_icgem:read(priv("eigen-6s.gfc")), P end).
eop_table() -> cached(eop, fun() -> pq_frames:read_eop(priv("finals2000A.all")) end).

cached(K, F) ->
    case persistent_term:get({?MODULE, K}, undefined) of
        undefined -> V = F(), persistent_term:put({?MODULE, K}, V), V;
        V -> V
    end.

priv(File) -> filename:join(code:priv_dir(swarm), File).
