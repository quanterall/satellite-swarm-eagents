#!/usr/bin/env bash
# Collision avoidance with eagent owners and approvals (ce_bench.erl; the eagent set-up of bench/eagent_ops).
#
#   bench/collision_eagent/run.sh [satellites] [cases...]   default: 1000 nominal late reject battery short
#
# Needs eagent's source compiled (rebar3 compile) in EAGENT_DIR (default ~/eagent).
# The model behind eagent is a fake server in the node (SSE_MODEL_DELAY_MS, default 200).
# eagent's metric store goes to files (AGENTS_DB_DIR unset unless SSE_EAGENT_DB=on: its Mnesia
# copy of every reading ran out of memory at 10,000, see bench/eagent_owners).
# eagent is sized for a fleet: 30 samples per metric (its default, 10,000 for 7 days,
# is for a few devices) and up to 100,000 metric series (its default, 10,000, refuses
# a fleet's series beyond the first 2,500 satellites).
# Runs under bench/guard.sh (SSE_MEM_MAX_GB, SSE_RESERVE_GB).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
EAGENT_DIR="${EAGENT_DIR:-$HOME/eagent}"
N="${1:-1000}"; shift || true
POPS=("$@"); [ ${#POPS[@]} -gt 0 ] || POPS=(nominal late reject battery short)
RUN="$REPO/runs/collision-eagent-$(date +%Y%m%d-%H%M%S)"
DATA="$RUN/data"
mkdir -p "$RUN/ebin" "$DATA"/{vectordb,profiles,metrics,procedures,stats,agentlearn,mnesia}
write_manifest "$RUN"
(cd "$REPO" && rebar3 compile >/dev/null)
erlc -o "$RUN/ebin" "$HERE"/../eagent_ops/eo_model.erl "$HERE"/../eagent_ops/eo_sat_api.erl "$HERE"/ce_bench.erl
PORT=18491
export AGENTS_DATA_DIR="$DATA" AGENTS_VECTORDB_DIR="$DATA/vectordb" AGENTS_PROFILES_DIR="$DATA/profiles" \
       AGENTS_METRICS_DIR="$DATA/metrics" AGENTS_PROCEDURES_DIR="$DATA/procedures" \
       AGENTS_STATS_DIR="$DATA/stats" AGENTLEARN_DATA_DIR="$DATA/agentlearn" AGENTS_DB_DIR="$DATA/mnesia" \
       MQTT_ENABLED=false AGENTS_BIND=127.0.0.1 AGENTS_PORT=18490 \
       VLLM_BASE_URL="http://127.0.0.1:$PORT/v1" LLM_MODEL=fake-model EAGENT_FALLBACK_URL=http://127.0.0.1:9/v1 \
       MEM0_BASE_URL=http://127.0.0.1:9
unset OPENAI_API_KEY OPENROUTER_API_KEY VLLM_API_KEY
# eagent's own limit on model calls in flight per node (openai_chat, default 8): every
# instance of a node shares it. 32: what one vLLM server like host A's serves at once.
export MODEL_MAX_CONCURRENT="${MODEL_MAX_CONCURRENT:-32}"
# SSE_MODEL=pearl: the real model through pearl (FVLLMP), with this project's token
# (~/.config/sse-pearl.token, scoped to $REPO/instances/*), never printed. Each instance's
# system prompt names its project, "Working directory: $REPO/instances/<id>".
if [ "${SSE_MODEL:-stand-in}" = pearl ]; then
    test -s "$HOME/.config/sse-pearl.token" || { echo "no pearl token in ~/.config/sse-pearl.token" >&2; exit 1; }
    VLLM_API_KEY="$(cat "$HOME/.config/sse-pearl.token")"; export VLLM_API_KEY
    export VLLM_BASE_URL="${SSE_PEARL_URL:-http://127.0.0.1:8500/v1}" LLM_MODEL="${SSE_PEARL_MODEL:-Qwen3-Coder-Next}" \
           EAGENT_INSTANCES_ROOT="$REPO/instances" MODEL_MAX_CONCURRENT="${SSE_PEARL_CONCURRENT:-4}"
fi
# SSE_EAGENT_DB=off: eagent persists to files only (AGENTS_DB_DIR unset), not to Mnesia
[ "${SSE_EAGENT_DB:-off}" = off ] && unset AGENTS_DB_DIR
echo "[\"$EAGENT_DIR/config/sys.config\"]." > "$RUN/sys.config"
PA=(-pa "$RUN/ebin")
for d in "$EAGENT_DIR"/_build/default/lib/*/ebin "$REPO"/_build/default/lib/*/ebin; do PA+=(-pa "$d"); done
echo "==> $(git -C "$REPO" rev-parse --short HEAD), eagent $(git -C "$EAGENT_DIR" rev-parse --short HEAD), $N satellites, cases ${POPS[*]}, ${SSE_PLANES_PER_SHELL:-72} planes per shell, ${SSE_CA_RATE:-60}x, eagent db ${SSE_EAGENT_DB:-off}, model ${SSE_MODEL:-stand-in} ${LLM_MODEL}, model calls in flight ${MODEL_MAX_CONCURRENT}, delay ${SSE_MODEL_DELAY_MS:-200} ms, run in $RUN"
guarded_run erl -noshell -config "$RUN/sys" "${PA[@]}" -agents metrics_max_samples 30 -agents metrics_max_series 100000 +A 64 +K true +P 4000000 \
    -eval '
        Apps = [jsx, thoas, cowboy, gun, emqtt, models, vecstore, agents, stem, mqtt_bridge, sandbox, ncm, web, learn, tools],
        [case application:ensure_all_started(A) of {ok, _} -> ok;
             {error, R} -> io:format(standard_error, "failed to start ~p: ~p~n", [A, R]), halt(1) end || A <- Apps],
        {ok, _} = cowboy:start_clear(fake_model, #{socket_opts => [{ip, {127,0,0,1}}, {port, '"$PORT"'}], num_acceptors => 32},
                                     #{env => #{dispatch => cowboy_router:compile([{list_to_atom("_"), [{"/v1/chat/completions", eo_model, []}]}])}}),
        {ok, _} = cowboy:start_clear(sat_api, #{socket_opts => [{ip, {127,0,0,1}}, {port, 18492}], num_acceptors => 32},
                                     #{env => #{dispatch => cowboy_router:compile([{list_to_atom("_"), [{"/sats/:id/:op", eo_sat_api, []}]}])}}),
        try ce_bench:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "$N" "${POPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -E '^(==|report|guard|failed)|error' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
