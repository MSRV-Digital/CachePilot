#!/usr/bin/env bash
# Runs the end-to-end suite in a throwaway privileged sandbox.
#
# Usage: tests/e2e/run.sh [pytest args]
#   SRC=/path/to/checkout  test another checkout (default: this one)
#   KEEP=1                 leave the sandbox running after the tests
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${SRC:-$(cd "$HERE/../.." && pwd)}"
CACHE="${E2E_CACHE:-/var/tmp/cachepilot-e2e}"
NAME="cachepilot-e2e-$$"
API_KEY="$(openssl rand -hex 24)"

mkdir -p "$CACHE"
if [[ ! -f "$CACHE/images.tar" ]]; then
    docker save -o "$CACHE/images.tar" redis:7-alpine nginx:alpine redis/redisinsight:latest
fi

# Build the frontend in a Node container so the host needs no Node.
DIST="$CACHE/dist-$$"
rm -rf "$DIST" "$CACHE/fe-$$"
mkdir -p "$DIST" "$CACHE/fe-$$"
tar -C "$SRC/frontend" --exclude=node_modules --exclude=dist -cf - . | tar -C "$CACHE/fe-$$" -xf -
docker run --rm -v "$CACHE/fe-$$:/src" -v "$DIST:/out" -w /src node:24-bookworm-slim \
    sh -c 'npm ci --silent && npm run build --silent && cp -r dist/. /out/' >/dev/null
rm -rf "$CACHE/fe-$$"

cp "$SRC/api/requirements.txt" "$HERE/requirements.txt"
docker build -q -t cachepilot-e2e "$HERE" >/dev/null
rm -f "$HERE/requirements.txt"

cleanup() {
    if [[ "${KEEP:-}" != "1" ]]; then
        docker rm -f -v "$NAME" >/dev/null 2>&1 || true
        rm -rf "$DIST"
    else
        echo "Sandbox kept: $NAME"
    fi
}
trap cleanup EXIT

docker run -d --privileged --name "$NAME" --hostname cachepilot-e2e \
    -v /var/lib/docker \
    -v "$SRC:/opt/cachepilot:ro" \
    -v "$HERE:/srv/tests:ro" \
    -v "$CACHE/images.tar:/srv/images.tar:ro" \
    -v "$DIST:/srv/frontend-dist:ro" \
    -e E2E_API_KEY="$API_KEY" \
    cachepilot-e2e bash /srv/sandbox-init.sh >/dev/null

for _ in $(seq 1 180); do
    docker exec "$NAME" test -f /srv/ready 2>/dev/null && break
    if [[ "$(docker inspect -f '{{.State.Running}}' "$NAME")" != "true" ]]; then
        docker logs "$NAME" | tail -20
        exit 1
    fi
    sleep 1
done

docker exec -e PYTHONDONTWRITEBYTECODE=1 "$NAME" \
    /srv/venv/bin/pytest -p no:cacheprovider /srv/tests -q "$@"
