%% swarm_run_store.erl
%% Runs kept on disk, so that a restart of the engine keeps them readable:
%% SWARM_API_DATA_DIR (or the app env data_dir); without it nothing is kept.
%% <dir>/<run_id>/ holds one file per part, written whole and renamed into place:
%%   run.etf          the run record (and run.json, the same for people)
%%   report.etf       the report as it was when the run ended
%%   series.etf       the time series
%%   sats.etf         the last snapshot of every satellite
%%   events.etf       the run's events
%%   conjunctions.etf events, passes and objects (scenario collision)
-module(swarm_run_store).
-export([dir/0, save/2, list/0, read/2]).

-define(PARTS, [report, series, sats, events, conjunctions, formations]).

dir() ->
    case os:getenv("SWARM_API_DATA_DIR") of
        D when is_list(D), D =/= "" -> D;
        _ -> application:get_env(swarm_api, data_dir, undefined)
    end.

%% Parts: #{report, series, sats, events, conjunctions} (any of them)
save(#{run_id := Id} = Run, Parts) ->
    case dir() of
        undefined -> ok;
        D ->
            RunDir = filename:join(D, binary_to_list(Id)),
            ok = filelib:ensure_dir(filename:join(RunDir, "x")),
            [ok = write(filename:join(RunDir, atom_to_list(K) ++ ".etf"), term_to_binary(V, [compressed]))
             || {K, V} <- maps:to_list(maps:with(?PARTS, Parts))],
            ok = write(filename:join(RunDir, "run.json"), iolist_to_binary(json:encode(json_safe(Run)))),
            %% the record last: a run is listed only once its parts are there
            write(filename:join(RunDir, "run.etf"), term_to_binary(Run#{stored => true}))
    end.

list() ->
    case dir() of
        undefined -> [];
        D -> [R || F <- filelib:wildcard(filename:join([D, "*", "run.etf"])),
                   {ok, B} <- [file:read_file(F)], R <- [catch binary_to_term(B)], is_map(R)]
    end.

read(Id, Part) ->
    case dir() of
        undefined -> not_found;
        D ->
            case file:read_file(filename:join([D, binary_to_list(Id), atom_to_list(Part) ++ ".etf"])) of
                {ok, B} -> {ok, binary_to_term(B)};
                _ -> not_found
            end
    end.

write(F, Bin) ->
    Tmp = F ++ ".tmp",
    ok = file:write_file(Tmp, Bin),
    file:rename(Tmp, F).

json_safe(M) when is_map(M) -> maps:from_list([{k(K), json_safe(V)} || {K, V} <- maps:to_list(M)]);
json_safe(L) when is_list(L) -> [json_safe(X) || X <- L];
json_safe(X) when is_atom(X); is_number(X); is_binary(X) -> X;
json_safe(X) -> iolist_to_binary(io_lib:format("~0p", [X])).
k(K) when is_atom(K); is_binary(K) -> K;
k(K) -> iolist_to_binary(io_lib:format("~0p", [K])).
