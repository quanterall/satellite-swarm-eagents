%% swarm_standin_model.erl
%% In the engine (scenarios with owners = eagent and model = stand-in), served on
%% the loopback only; status and report say the model is this stand-in. It is a
%% script, not a model: it shows eagent's path at scale, not a model's judgement.
%% Originally bench/eagent_ops/eo_model.erl.
%%
%% A scripted stand-in for the model behind eagent: an OpenAI-compatible
%% /v1/chat/completions that answers after SSE_MODEL_DELAY_MS (default 200) and
%% drives eagent's tools the way an operator's model would, deciding from what
%% the tools return, not from the benchmark's knowledge:
%%
%%   "ALERT sat=<id> cluster=<c>"   (the alert dispatcher)
%%       round 1: device_metrics summary of battery_wh, and ask_owner <c>
%%       round 2: last battery value below 400 Wh -> device_api POST /commands
%%                {"type": "safe_hold"}; otherwise a final answer, no action
%%       round 3: a final answer naming the command's outcome
%%   "QUESTION sat=<id>"            round 1: device_metrics summary of battery_wh;
%%                                  round 2: "battery <value> Wh"
%%   "CLUSTER-QUESTION ..."         (a satellite's owner asking its cluster's owner)
%%                                  a final answer
%%   "CONJUNCTION sat=<id> ... burn direction=<d> duration_s=<s>"   (the cluster manager's plan)
%%       round 1: device_metrics summary of battery_wh
%%       round 2: battery at or above 400 Wh -> device_api POST /commands
%%                {"type": "burn", "direction": <d>, "duration_s": <s>}; otherwise no burn
%%       round 3: a final answer naming the command's outcome
%%   "FORMATION-MANEUVER sat=<id> formation=<f> maneuver=<k>"   (the formation's manager asks consent)
%%       round 1: device_metrics summary of battery_wh
%%       round 2: battery at or above 400 Wh -> device_api POST /commands
%%                {"type": "formation_consent", "formation": <f>, "maneuver": <k>}; otherwise no consent
%%       round 3: a final answer naming the command's outcome
%%   anything else                  (alert analyses, ...) a short final answer
%% Calls are counted by kind (persistent_term eo_model_calls).
-module(swarm_standin_model).
-export([init/2, kinds/0]).

kinds() -> [alert_round1, alert_command, alert_no_action, alert_final, question_round1, question_final,
            cluster, other, unparsed, conj_round1, conj_command, conj_no_burn, conj_final,
            form_round1, form_consent, form_decline, form_final].

init(Req0, State) ->
    {ok, Body, Req1} = read_all(Req0, <<>>),
    %% calls in flight here, and the most seen at once (eo_model_inflight: now, max)
    In = persistent_term:get(eo_model_inflight, undefined),
    Now = case In of undefined -> 0; _ -> atomics:add_get(In, 1, 1) end,
    _ = In =/= undefined andalso Now > atomics:get(In, 2) andalso atomics:put(In, 2, Now),
    timer:sleep(list_to_integer(os:getenv("SSE_MODEL_DELAY_MS", "200"))),
    _ = In =/= undefined andalso atomics:sub(In, 1, 1),
    Msgs = try maps:get(<<"messages">>, json:decode(Body)) catch _:_ -> [] end,
    {Kind, Message} = respond(Msgs),
    count(Kind),
    Resp = #{<<"id">> => <<"eo">>, <<"object">> => <<"chat.completion">>, <<"model">> => <<"fake-model">>,
             <<"choices">> => [#{<<"index">> => 0, <<"message">> => Message,
                                 <<"finish_reason">> => case maps:is_key(<<"tool_calls">>, Message) of
                                                            true -> <<"tool_calls">>; false -> <<"stop">> end}],
             <<"usage">> => #{<<"prompt_tokens">> => 100, <<"completion_tokens">> => 20, <<"total_tokens">> => 120}},
    {ok, cowboy_req:reply(200, #{<<"content-type">> => <<"application/json">>}, json:encode(Resp), Req1), State}.

read_all(Req, Acc) ->
    case cowboy_req:read_body(Req) of
        {ok, B, R} -> {ok, <<Acc/binary, B/binary>>, R};
        {more, B, R} -> read_all(R, <<Acc/binary, B/binary>>)
    end.

%% Only the request that carries a marker and what follows it count: eagent keeps
%% earlier questions in the conversation and adds notes of its own as user
%% messages between tool rounds.
respond(Msgs0) ->
    {User, Msgs} = current(Msgs0),
    case re:run(User, <<"CONJUNCTION sat=([A-Za-z0-9_-]+).*burn direction=(prograde|retrograde) duration_s=([0-9.]+)">>,
                [dotall, {capture, all_but_first, binary}]) of
        {match, [Sat, Dir, Dur]} -> conjunction(Sat, Dir, Dur, Msgs);
        nomatch ->
            case re:run(User, <<"FORMATION-MANEUVER sat=([A-Za-z0-9_-]+) formation=([A-Za-z0-9_-]+) maneuver=([a-z]+)">>,
                        [{capture, all_but_first, binary}]) of
                {match, [Sat, F, K]} -> formation(Sat, F, K, Msgs);
                nomatch -> respond1(User, Msgs)
            end
    end.

formation(Sat, F, K, Msgs) ->
    Called = [N || #{<<"role">> := <<"assistant">>, <<"tool_calls">> := Cs} <- Msgs, is_list(Cs),
                   #{<<"function">> := #{<<"name">> := N}} <- Cs],
    Results = [C || #{<<"role">> := <<"tool">>, <<"content">> := C} <- Msgs, is_binary(C)],
    case {Called, lists:member(<<"device_api">>, Called), battery(Results)} of
        {[], _, _} -> {form_round1, calls([{<<"device_metrics">>, summary(Sat)}])};
        {_, true, _} -> {form_final, text(<<"Consent sent: ", (outcome(Results))/binary>>)};
        {_, false, B} when is_number(B), B >= 400 ->
            {form_consent, calls([{<<"device_api">>, #{<<"device">> => Sat, <<"path">> => <<"/commands">>, <<"method">> => <<"POST">>,
                                                       <<"body">> => #{<<"type">> => <<"formation_consent">>,
                                                                       <<"formation">> => F, <<"maneuver">> => K}}}])};
        {_, false, B} ->
            {form_decline, text(iolist_to_binary(io_lib:format("Battery ~p Wh is below its minimum: the satellite cannot take part.", [B])))}
    end.

conjunction(Sat, Dir, Dur, Msgs) ->
    Called = [N || #{<<"role">> := <<"assistant">>, <<"tool_calls">> := Cs} <- Msgs, is_list(Cs),
                   #{<<"function">> := #{<<"name">> := N}} <- Cs],
    Results = [C || #{<<"role">> := <<"tool">>, <<"content">> := C} <- Msgs, is_binary(C)],
    case {Called, lists:member(<<"device_api">>, Called), battery(Results)} of
        {[], _, _} -> {conj_round1, calls([{<<"device_metrics">>, summary(Sat)}])};
        {_, true, _} -> {conj_final, text(<<"Burn requested as planned: ", (outcome(Results))/binary>>)};
        {_, false, B} when is_number(B), B >= 400 ->
            {conj_command, calls([{<<"device_api">>, #{<<"device">> => Sat, <<"path">> => <<"/commands">>, <<"method">> => <<"POST">>,
                                                       <<"body">> => #{<<"type">> => <<"burn">>, <<"direction">> => Dir,
                                                                       <<"duration_s">> => num(Dur)}}}])};
        {_, false, B} ->
            {conj_no_burn, text(iolist_to_binary(io_lib:format("Battery ~p Wh is below its minimum: the satellite cannot burn now.", [B])))}
    end.

respond1(User, Msgs) ->
    Called = [N || #{<<"role">> := <<"assistant">>, <<"tool_calls">> := Cs} <- Msgs, is_list(Cs),
                   #{<<"function">> := #{<<"name">> := N}} <- Cs],
    Results = [C || #{<<"role">> := <<"tool">>, <<"content">> := C} <- Msgs, is_binary(C)],
    case {re:run(User, <<"ALERT sat=([A-Za-z0-9_-]+) cluster=([A-Za-z0-9_-]+)">>, [{capture, all_but_first, binary}]),
          re:run(User, <<"QUESTION sat=([A-Za-z0-9_-]+)">>, [{capture, all_but_first, binary}])} of
        _ when Called =:= [], Results =:= [] ->
            first(User);
        {{match, [Sat, _]}, _} ->
            case lists:member(<<"device_api">>, Called) of
                true -> {alert_final, text(<<"Battery below its limit; safe hold requested: ", (outcome(Results))/binary>>)};
                false ->
                    case battery(Results) of
                        B when is_number(B), B < 400 ->
                            {alert_command, calls([{<<"device_api">>, #{<<"device">> => Sat, <<"path">> => <<"/commands">>,
                                                                         <<"method">> => <<"POST">>,
                                                                         <<"body">> => #{<<"type">> => <<"safe_hold">>}}}])};
                        B -> {alert_no_action, text(iolist_to_binary(io_lib:format("Battery ~p Wh is within its limits; no action.", [B])))}
                    end
            end;
        {_, {match, [_]}} ->
            {question_final, text(iolist_to_binary(io_lib:format("battery ~p Wh", [battery(Results)])))};
        _ -> {other, text(<<"Noted.">>)}
    end.

first(User) ->
    case {re:run(User, <<"ALERT sat=([A-Za-z0-9_-]+) cluster=([A-Za-z0-9_-]+)">>, [{capture, all_but_first, binary}]),
          re:run(User, <<"QUESTION sat=([A-Za-z0-9_-]+)">>, [{capture, all_but_first, binary}]),
          binary:match(User, <<"CLUSTER-QUESTION">>)} of
        {{match, [Sat, Cluster]}, _, _} ->
            {alert_round1, calls([{<<"device_metrics">>, summary(Sat)},
                                  {<<"ask_owner">>, #{<<"owner">> => Cluster,
                                                      <<"question">> => <<"CLUSTER-QUESTION: satellite ", Sat/binary,
                                                                          " reports a low battery. Do other satellites of the cluster too?">>}}])};
        {_, {match, [Sat]}, _} -> {question_round1, calls([{<<"device_metrics">>, summary(Sat)}])};
        {_, _, {_, _}} -> {cluster, text(<<"No other satellite of this cluster has reported a power problem: treat it as a fault of that satellite.">>)};
        _ when User =:= <<>> -> {unparsed, text(<<"Noted.">>)};
        _ -> {other, text(<<"Noted.">>)}
    end.

summary(Sat) -> #{<<"operation">> => <<"summary">>, <<"device">> => Sat, <<"metric">> => <<"battery_wh">>}.

%% the last battery value in a device_metrics result
battery(Results) ->
    lists:foldl(fun(C, Acc) ->
        case re:run(C, <<"\"?last(?:_value)?\"?\\s*[:=]>?\\s*(-?[0-9]+(?:\\.[0-9]+)?(?:e[-+]?[0-9]+)?)">>,
                    [{capture, all_but_first, binary}]) of
            {match, [V]} -> num(V);
            nomatch -> Acc
        end end, undefined, Results).

outcome(Results) ->
    case [R || R <- Results, binary:match(R, [<<"approval">>, <<"owner">>, <<"accepted">>, <<"rejected">>]) =/= nomatch] of
        [R | _] -> binary:part(R, 0, min(120, byte_size(R)));
        [] -> <<"no result">>
    end.

num(V) -> try binary_to_float(V) catch _:_ -> try float(binary_to_integer(V)) catch _:_ -> undefined end end.

current(Msgs) ->
    Marked = [I || {I, #{<<"role">> := <<"user">>, <<"content">> := C}} <- lists:enumerate(Msgs), is_binary(C),
                   binary:match(C, [<<"ALERT sat=">>, <<"QUESTION sat=">>, <<"CLUSTER-QUESTION">>,
                                    <<"CONJUNCTION sat=">>, <<"FORMATION-MANEUVER sat=">>]) =/= nomatch],
    case Marked of
        [] ->
            Us = [C || #{<<"role">> := <<"user">>, <<"content">> := C} <- Msgs, is_binary(C)],
            {case Us of [] -> <<>>; _ -> lists:last(Us) end, []};
        _ ->
            I = lists:last(Marked),
            {maps:get(<<"content">>, lists:nth(I, Msgs)), lists:nthtail(I, Msgs)}
    end.

text(T) -> #{<<"role">> => <<"assistant">>, <<"content">> => T}.
calls(L) ->
    #{<<"role">> => <<"assistant">>, <<"content">> => null,
      <<"tool_calls">> => [#{<<"id">> => iolist_to_binary(["call_", integer_to_list(erlang:unique_integer([positive]))]),
                             <<"type">> => <<"function">>,
                             <<"function">> => #{<<"name">> => N, <<"arguments">> => iolist_to_binary(json:encode(A))}} || {N, A} <- L]}.

count(Kind) ->
    {Ix, _} = lists:keyfind(Kind, 2, lists:enumerate(kinds())),
    case persistent_term:get(eo_model_calls, undefined) of
        undefined -> ok;
        C -> counters:add(C, Ix, 1)
    end.
