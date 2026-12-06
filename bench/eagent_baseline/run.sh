#!/usr/bin/env bash
# Phase 0, step 1: measure the full eagent instance as released.
#
#   bench/eagent_baseline/run.sh [steps...]     default steps: 100 1000 10000
#
# Starts a fresh eagent node from EAGENT_DIR (default ~/eagent, already
# compiled with rebar3) with an empty data directory under runs/, on a
# loopback port, with no model reachable; grows it to each population and
# writes runs/eagent-baseline-<time>/report.json. Nothing of an existing
# eagent installation is touched.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
. "$HERE/../guard.sh"          # memory cap, reserve and watchdog: see bench/guard.sh
EAGENT_DIR="${EAGENT_DIR:-$HOME/eagent}"
STEPS=("$@"); [ ${#STEPS[@]} -gt 0 ] || STEPS=(100 1000 10000)

RUN="$REPO/runs/eagent-baseline-$(date +%Y%m%d-%H%M%S)"
DATA="$RUN/data"
mkdir -p "$RUN/ebin" "$DATA"/{vectordb,profiles,metrics,procedures,stats,agentlearn,mnesia}
write_manifest "$RUN"
erlc -o "$RUN/ebin" "$HERE/sse_baseline.erl"

export AGENTS_DATA_DIR="$DATA" AGENTS_VECTORDB_DIR="$DATA/vectordb" AGENTS_PROFILES_DIR="$DATA/profiles" \
       AGENTS_METRICS_DIR="$DATA/metrics" AGENTS_PROCEDURES_DIR="$DATA/procedures" \
       AGENTS_STATS_DIR="$DATA/stats" AGENTLEARN_DATA_DIR="$DATA/agentlearn" AGENTS_DB_DIR="$DATA/mnesia" \
       MQTT_ENABLED=false AGENTS_BIND=127.0.0.1 AGENTS_PORT="${SSE_PORT:-18480}"
# no model and no memory service: their URLs point at a closed loopback port, so
# this node never reaches the models or memory services running on the host
export VLLM_BASE_URL=http://127.0.0.1:9/v1 EAGENT_FALLBACK_URL=http://127.0.0.1:9/v1 MEM0_BASE_URL=http://127.0.0.1:9
unset OPENAI_API_KEY OPENROUTER_API_KEY VLLM_API_KEY
export SSE_EAGENT_COMMIT="$(git -C "$EAGENT_DIR" rev-parse --short HEAD) $(git -C "$EAGENT_DIR" describe --tags --always 2>/dev/null || true)"

cat > "$RUN/sys.config" <<EOF
["$EAGENT_DIR/config/sys.config"].
EOF
PA=(-pa "$RUN/ebin")
for d in "$EAGENT_DIR"/_build/default/lib/*/ebin; do PA+=(-pa "$d"); done

echo "==> eagent $SSE_EAGENT_COMMIT, steps ${STEPS[*]}, run in $RUN${SSE_ERL_ARGS:+, erl $SSE_ERL_ARGS}"
# SSE_ERL_ARGS: more erl arguments, e.g. "-agents monitor_max_starts_per_tick 20000"
read -r -a EXTRA <<< "${SSE_ERL_ARGS:-}"
guarded_run erl -noshell -config "$RUN/sys" "${PA[@]}" "${EXTRA[@]}" +A 64 +K true +P 4000000 \
    -eval '
        Apps = [jsx, thoas, cowboy, gun, emqtt, models, vecstore, agents, stem,
                mqtt_bridge, sandbox, ncm, web, learn, tools],
        [case application:ensure_all_started(A) of
             {ok, _} -> ok;
             {error, R} -> io:format(standard_error, "failed to start ~p: ~p~n", [A, R]), halt(1)
         end || A <- Apps],
        try sse_baseline:main(init:get_plain_arguments()) of _ -> halt(0)
        catch C:E:St -> io:format(standard_error, "~p:~p~n~p~n", [C, E, St]), halt(2) end.' \
    -extra "$RUN/report.json" "${STEPS[@]}" 2>&1 | tee "$RUN/console.log" | grep -v -E '^\s*$' | grep -E '^(==|report|failed|error|guard|\{|[a-z_]+:)' || true
test -s "$RUN/report.json" && echo "==> $RUN/report.json"
python3 "$REPO/tools/archive_runs.py" "$RUN" || true     # into docs/results/history
