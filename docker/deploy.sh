#!/usr/bin/env bash
#
# Build and (re)start node-pdf-parser on this host. Run over SSH by the Jenkins
# job after it rsyncs the repo to the server (see docker/jenkins/deploy.sh).
#
#   ./deploy.sh <uat|production>
#   ./deploy.sh rollback <uat|production> <image-tag>
#   ./deploy.sh images                                  # list rollback targets
#
# Environment (all optional):
#   IMAGE_TAG             image tag, e.g. Jenkins GIT_COMMIT/BUILD_NUMBER
#                         (default: git short SHA, else a timestamp)
#   COMPOSE_PROJECT_NAME  stack name (Jenkins sets e.g. rp-pdf-parser)
#   KEEP_IMAGES           builds kept for rollback  (default: 5)
#   WAIT_TIMEOUT          seconds to become healthy (default: 120)
#
set -Eeuo pipefail

DOCKER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$DOCKER_DIR")"
cd "$DOCKER_DIR"

IMAGE_REPO=node-pdf-parser
COMPOSE_FILE="$DOCKER_DIR/docker-compose.yml"
KEEP_IMAGES="${KEEP_IMAGES:-1}"
WAIT_TIMEOUT="${WAIT_TIMEOUT:-120}"
TRAEFIK_NETWORK=web

log()   { echo "[deploy] $*"; }
fail()  { echo "[deploy] ERROR: $*" >&2; exit 1; }
usage() { sed -n '3,15p' "${BASH_SOURCE[0]}"; exit 1; }

select_target() {
    case "$1" in uat|production) ;; *) usage ;; esac
    COMPOSE_VARS="$DOCKER_DIR/.env.$1"
}

compose() { docker compose --env-file "$COMPOSE_VARS" -f "$COMPOSE_FILE" "$@"; }

preflight() {
    [[ -f "$COMPOSE_VARS" ]] || fail "compose variables file not found: $COMPOSE_VARS (Jenkins managed file, see docker/.env.example)"
    grep -qE '^PARSER_HOST=.+' "$COMPOSE_VARS" || fail "PARSER_HOST is empty in $COMPOSE_VARS"
    docker compose version >/dev/null 2>&1 || fail "docker compose plugin is not installed"
    docker network inspect "$TRAEFIK_NETWORK" >/dev/null 2>&1 \
        || fail "docker network '$TRAEFIK_NETWORK' not found: start the Traefik stack first"
    case "$(uname -m)" in
        aarch64|arm64) ;;
        *) log "WARNING: host is $(uname -m); the image targets linux/arm64" ;;
    esac
}

start_and_wait() {
    if ! compose up -d --no-build --force-recreate --remove-orphans --wait --wait-timeout "$WAIT_TIMEOUT"; then
        compose ps
        compose logs --tail=100
        fail "container did not become healthy within ${WAIT_TIMEOUT}s"
    fi
    compose ps
}

[[ $# -ge 1 ]] || usage
ACTION="$1"; shift

if [[ "$ACTION" == "images" ]]; then
    docker images "$IMAGE_REPO" --format 'table {{.Tag}}\t{{.CreatedSince}}\t{{.Size}}'
    [[ -f "$DOCKER_DIR/.deployed-version" ]] && echo "current: $(cat "$DOCKER_DIR/.deployed-version")"
    exit 0
fi

if [[ "$ACTION" == "rollback" ]]; then
    [[ $# -ge 2 ]] || usage
    select_target "$1"
    TAG="$2"
    preflight
    docker image inspect "$IMAGE_REPO:$TAG" >/dev/null 2>&1 \
        || { docker images "$IMAGE_REPO"; fail "image $IMAGE_REPO:$TAG is not on this host"; }
    export PARSER_IMAGE="$IMAGE_REPO:$TAG" IMAGE_TAG="$TAG"
    log "Rolling back $1 to $PARSER_IMAGE"
    start_and_wait
    echo "$TAG" > "$DOCKER_DIR/.deployed-version"
    exit 0
fi

# --------------------------------------------------------------------------
# Build + deploy
# --------------------------------------------------------------------------
select_target "$ACTION"

if [[ -z "${IMAGE_TAG:-}" ]]; then
    IMAGE_TAG="$(git -C "$REPO_DIR" rev-parse --short=12 HEAD 2>/dev/null || date +%Y%m%d%H%M%S)"
fi
IMAGE_TAG="${IMAGE_TAG//[^A-Za-z0-9_.-]/-}"
export IMAGE_TAG PARSER_IMAGE="$IMAGE_REPO:$IMAGE_TAG"

preflight
log "target=$ACTION host=$(grep -E "^PARSER_HOST=" "$COMPOSE_VARS" | cut -d= -f2) project=${COMPOSE_PROJECT_NAME:-node-pdf-parser} image=$PARSER_IMAGE"

log "Building image (npm ci + tsc)"
compose build --pull node-pdf-parser

log "Starting container"
start_and_wait
echo "$IMAGE_TAG" > "$DOCKER_DIR/.deployed-version"

log "Pruning old images (keeping $KEEP_IMAGES)"
docker images "$IMAGE_REPO" --format '{{.CreatedAt}}|{{.Tag}}' \
    | grep -vE '\|(latest|<none>)$' | sort -r | tail -n +"$((KEEP_IMAGES + 1))" | cut -d'|' -f2 \
    | while read -r tag; do
        [[ -z "$tag" || "$tag" == "$IMAGE_TAG" ]] && continue
        docker rmi "$IMAGE_REPO:$tag" >/dev/null 2>&1 && log "  removed $IMAGE_REPO:$tag" || true
      done
docker image prune -f >/dev/null || true

log "Deployed $IMAGE_TAG to $ACTION"
