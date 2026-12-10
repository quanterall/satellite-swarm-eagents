# satellite-swarm-eagents: the engine with its HTTP interface (apps/swarm_api).
#
#   docker build --build-arg BUILD=$(git rev-parse --short HEAD) -t satellite-swarm-engine:<sha> .
#
# Runs one Erlang node: the constellation and the interface on :8600. Settings are
# environment variables (apps/swarm_api/src/swarm_api_app.erl); the bearer token is
# a file mounted at SWARM_API_TOKEN_FILE. deploy/engine.sh starts it.

# eagent, built from its own repository (the named build context `eagent`, see
# deploy/engine.sh), as eagent's own image builds it: for runs with owners = eagent.
FROM erlang:27 AS eagent_build
ENV BUILD_WITHOUT_QUIC=1
WORKDIR /eagent
COPY --from=eagent rebar.config rebar.lock ./
RUN rebar3 get-deps
COPY --from=eagent apps apps
COPY --from=eagent config config
RUN rebar3 compile

FROM erlang:27 AS builder
WORKDIR /src
COPY rebar.config rebar.lock ./
RUN rebar3 get-deps
COPY apps ./apps
RUN rebar3 compile

FROM erlang:27-slim
ARG BUILD=dev
# eagent in the same node (SWARM_EAGENT=on): its data in /data/eagent (lost with the
# container: a run's eagent state is the run's), its model the scripted stand-in on
# the loopback unless VLLM_BASE_URL says otherwise, its HTTP service on the loopback.
ENV SWARM_BUILD=${BUILD} SWARM_API_BIND=0.0.0.0 SWARM_API_PORT=8600 \
    SWARM_API_TOKEN_FILE=/run/secrets/swarm-api.token \
    SWARM_EAGENT=on BUILD_WITHOUT_QUIC=1 MQTT_ENABLED=false AGENTS_BIND=127.0.0.1 AGENTS_PORT=18490 \
    AGENTS_DATA_DIR=/data/eagent AGENTS_VECTORDB_DIR=/data/eagent/vectordb AGENTS_PROFILES_DIR=/data/eagent/profiles \
    AGENTS_METRICS_DIR=/data/eagent/metrics AGENTS_PROCEDURES_DIR=/data/eagent/procedures \
    AGENTS_STATS_DIR=/data/eagent/stats AGENTLEARN_DATA_DIR=/data/eagent/agentlearn \
    VLLM_BASE_URL=http://127.0.0.1:18491/v1 LLM_MODEL=stand-in MODEL_MAX_CONCURRENT=32 \
    EAGENT_FALLBACK_URL=http://127.0.0.1:9/v1 MEM0_BASE_URL=http://127.0.0.1:9
# CA certificates: eagent reads the system's at start (as its own image has them)
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=eagent_build /eagent /eagent
COPY --from=builder /src/_build/default/lib ./lib
# the apps' data (rebar3 links an app's priv to its source, which the image does not have): the
# gravity field and the Earth orientation data of the geopotential (apps/swarm/priv)
COPY apps/swarm/priv ./lib/swarm/priv
RUN mkdir -p /data/eagent/vectordb /data/eagent/profiles /data/eagent/metrics /data/eagent/procedures \
             /data/eagent/stats /data/eagent/agentlearn \
 && echo '["/eagent/config/sys.config"].' > /app/sys.config
EXPOSE 8600
CMD ["sh", "-c", "exec erl -noshell -config /app/sys +P 4000000 +A 64 +K true -pa lib/*/ebin -pa /eagent/_build/default/lib/*/ebin -eval 'case application:ensure_all_started(swarm_api) of {ok, _} -> ok; E -> io:format(standard_error, \"~p~n\", [E]), halt(1) end.'"]
