#!/usr/bin/env bash
# Real eagent instances as the satellites' owners, against light owners only.
#
#   bench/eagent_owners/run.sh [wall seconds per run] [populations...]   default: 150 1000 10000
#
# Needs eagent's source compiled (rebar3 compile) in EAGENT_DIR (default ~/eagent).
# The model behind eagent is a fake server in the node (SSE_MODEL_DELAY_MS, default 200).
# eagent is sized for a fleet: 30 samples per metric (its default, 10,000 for 7 days,
# is for a few devices) and up to 100,000 metric series (its default, 10,000, refuses
# a fleet's series beyond the first 2,500 satellites).
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
EAGENT_DIR="${EAGENT_DIR:-$HOME/eagent}"
W="${1:-150}"; shift || true
POPS=("$@"); [ ${#POPS[@]} -gt 0 ] || POPS=(1000 10000)
RUN="$REPO/runs/eagent-owners-$(date +%Y%m%d-%H%M%S)"
DATA="$RUN/data"
mkdir -p "$RUN/ebin" "$DATA"/{vectordb,profiles,metrics,procedures,stats,agentlearn,mnesia}
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE/eo_bench.erl"
PORT=18491
export AGENTS_DATA_DIR="$DATA" AGENTS_VECTORDB_DIR="$DATA/vectordb" AGENTS_PROFILES_DIR="$DATA/profiles" \
       AGENTS_METRICS_DIR="$DATA/metrics" AGENTS_PROCEDURES_DIR="$DATA/procedures" \
       AGENTS_STATS_DIR="$DATA/stats" AGENTLEARN_DATA_DIR="$DATA/agentlearn" AGENTS_DB_DIR="$DATA/mnesia" \
       MQTT_ENABLED=false AGENTS_BIND=127.0.0.1 AGENTS_PORT=18490 \
       VLLM_BASE_URL="http://127.0.0.1:$PORT/v1" LLM_MODEL=fake-model EAGENT_FALLBACK_URL=http://127.0.0.1:9/v1 \
       MEM0_BASE_URL=http://127.0.0.1:9
unset OPENAI_API_KEY OPENROUTER_API_KEY VLLM_API_KEY
# SSE_EAGENT_DB=off: eagent persists to files only (AGENTS_DB_DIR unset), not to Mnesia
[ "${SSE_EAGENT_DB:-on}" = off ] && unset AGENTS_DB_DIR
echo "[\"$EAGENT_DIR/config/sys.config\"]." > "$RUN/sys.config"
PA=(-pa "$RUN/ebin")
for d in "$EAGENT_DIR"/_build/default/lib/*/ebin "$REPO"/_build/default/lib/*/ebin; do PA+=(-pa "$d"); done
echo "==> $(git -C "$REPO" rev-parse --short HEAD), eagent $(git -C "$EAGENT_DIR" rev-parse --short HEAD), $W s per run, ${POPS[*]}, eagent db ${SSE_EAGENT_DB:-on}, run in $RUN"
guarded_run erl -noshell -config "$RUN/sys" "${PA[@]}" -agents metrics_max_samples 30 -agents metrics_max_series 100000 +A 64 +K true +P 4000000 \
    -eval '
        Apps = [jsx, thoas, cowboy, gun, emqtt, models, vecstore, agents, stem, mqtt_bridge, sandbox, ncm, web, learn, tools],
        [case application:ensure_all_started(A) of {ok, _} -> ok;
             {error, R} -> io:format(standard_error, "failed to start ~p: ~p~n", [A, R]), halt(1) end || A <- Apps],
        {ok, _} = cowboy:start_clear(fake_model, #{socket_opts => [{ip, {127,0,0,1}}, {port, '"$PORT"'}]},
                                     #{env => #{dispatch => cowboy_router:compile([{list_to_atom("_"), [{"/v1/chat/completions", eo_bench, []}]}])}}),
        try eo_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$W" "${POPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard|failed)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
