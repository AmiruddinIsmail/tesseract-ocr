#!/usr/bin/env bash
# =============================================================================
# Jenkins "Execute shell" step for node-pdf-parser (Fastify API; same flow as spider-backend:
# rsync the workspace to the app EC2, build + start there over SSH).
#
#   bash ./node-pdf-parser/docker/jenkins/deploy.sh
#
# The script finds the checkout from its own location. Managed-file Targets
# must point inside that checkout directory.
#
# Expected from the Jenkins job:
#   SERVER_IP        target EC2 (arm64)                  [folder properties]
#   SERVER_DIR       parent dir for ALL apps on the EC2  (default: /home/ubuntu/rp-cam-project)
#   DEPLOY_TARGET    uat | production                    (default: uat)
#   GIT_COMMIT, BUILD_NUMBER   set by Jenkins; used for the image tag
#
# Config files from Jenkins Managed Files ("Provide Configuration files"):
#   Compose vars -> Target: node-pdf-parser/docker/.env.<DEPLOY_TARGET>
# (the app itself needs no env file). Alternatively give the managed file a
# Variable instead of a Target: COMPOSE_ENV_SOURCE (copied into place below).
# =============================================================================
set -euo pipefail

APP_NAME=node-pdf-parser          # folder name under SERVER_DIR on the EC2
PROJECT_NAME=rp-pdf-parser            # compose project: isolates this stack
SERVER_DIR=${SERVER_DIR:-/home/ubuntu/rp-cam-project}
SERVER_USER=${SERVER_USER:-ubuntu}
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SERVER_IP=${SERVER_IP:?SERVER_IP is not set}
DEPLOY_TARGET=${DEPLOY_TARGET:-uat}
IMAGE_TAG="${GIT_COMMIT:-build}"
IMAGE_TAG="${IMAGE_TAG:0:12}-${BUILD_NUMBER:-0}"

case "$DEPLOY_TARGET" in uat|production) ;; *) echo "DEPLOY_TARGET must be uat or production"; exit 1 ;; esac

COMPOSE_ENV_PATH="${REPO_DIR}/docker/.env.${DEPLOY_TARGET}"
echo "Checkout: ${REPO_DIR}  ->  ${SERVER_USER}@${SERVER_IP}:${SERVER_DIR}/${APP_NAME}"

[[ -n "${COMPOSE_ENV_SOURCE:-}" ]] && cp "$COMPOSE_ENV_SOURCE" "$COMPOSE_ENV_PATH"

[[ -s "$COMPOSE_ENV_PATH" ]] \
    || { echo "Missing $COMPOSE_ENV_PATH: add the compose managed file (Target: <checkout dir>/docker/.env.${DEPLOY_TARGET})"; exit 1; }
grep -qE '^PARSER_HOST=.+' "$COMPOSE_ENV_PATH" \
    || { echo "PARSER_HOST is empty in the compose managed file"; exit 1; }

ssh ${SERVER_USER}@${SERVER_IP} "mkdir -p ${SERVER_DIR}/${APP_NAME}"

# node_modules / dist are built inside the image. *.traineddata IS needed.
rsync -ravz \
    --delete-after \
    --cvs-exclude \
    --exclude .git/ \
    --exclude .github/ \
    --exclude .vscode/ \
    --exclude .idea/ \
    --exclude node_modules/ \
    --exclude dist/ \
    --exclude /docker/.deployed-version \
    -e ssh \
    "${REPO_DIR}/" \
    "${SERVER_USER}@${SERVER_IP}:${SERVER_DIR}/${APP_NAME}"

ssh ${SERVER_USER}@${SERVER_IP} << EOF
set -e
cd ${SERVER_DIR}/${APP_NAME}
chmod 600 docker/.env.${DEPLOY_TARGET}
cd docker
export COMPOSE_PROJECT_NAME=${PROJECT_NAME}
export IMAGE_TAG=${IMAGE_TAG}
bash ./deploy.sh ${DEPLOY_TARGET}
EOF
