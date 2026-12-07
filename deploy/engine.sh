#!/usr/bin/env bash
# Build and (re)start the engine container on the Docker network its clients are on
# (ENGINE_NETWORK, required): http://swarm-engine:8600/v1 from there.
#
#   deploy/engine.sh          build the current commit and start it, with eagent from
#                             EAGENT_DIR (~/eagent) built in, for owners = eagent
#
# The bearer token: ~/.config/swarm-engine/api.token (created once, 64 hex digits,
# mode 600), mounted read-only; a client gets its copy by a private channel,
# never a chat or a repository. Memory: the container is
# capped (ENGINE_MEMORY, default 4g) and the engine refuses populations above
# SWARM_API_MAX_POPULATION (default 20000). On this host: 127.0.0.1:18600 for checks.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SHA="$(git -C "$REPO" rev-parse --short HEAD)"
TOKEN="$HOME/.config/swarm-engine/api.token"
NAME=swarm-engine
NETWORK="${ENGINE_NETWORK:?set ENGINE_NETWORK to the Docker network the clients are on}"
if [ ! -s "$TOKEN" ]; then
    mkdir -p "$(dirname "$TOKEN")"; chmod 700 "$(dirname "$TOKEN")"
    (umask 077; openssl rand -hex 32 > "$TOKEN")
    echo "new token in $TOKEN (not printed)"
fi
EAGENT_DIR="${EAGENT_DIR:-$HOME/eagent}"
EAGENT_SHA="$(git -C "$EAGENT_DIR" rev-parse --short HEAD)"
docker build -q --build-arg BUILD="$SHA+eagent-$EAGENT_SHA" --build-context eagent="$EAGENT_DIR" \
    -t "satellite-swarm-engine:$SHA" "$REPO" >/dev/null
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --restart unless-stopped \
    --network "$NETWORK" --memory "${ENGINE_MEMORY:-4g}" --memory-swap "${ENGINE_MEMORY:-4g}" \
    -p 127.0.0.1:18600:8600 \
    -e SWARM_API_MAX_POPULATION="${SWARM_API_MAX_POPULATION:-20000}" \
    -v "$TOKEN:/run/secrets/swarm-api.token:ro" \
    -v swarm-engine-runs:/data/engine -e SWARM_API_DATA_DIR=/data/engine \
    "satellite-swarm-engine:$SHA" >/dev/null
echo "started $NAME (satellite-swarm-engine:$SHA) on $NETWORK; http://swarm-engine:8600/v1"
