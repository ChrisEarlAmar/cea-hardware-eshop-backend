#!/usr/bin/env bash
# Deploy the release named in release.env on this host.
#
#   scripts/deploy.sh [--local-images] [--skip-backup] [--no-rollback]
#
# - takes the shared deploy lock (no overlapping deployments, whichever
#   workflow or person started them)
# - refuses placeholder or malformed image tags
# - pulls the two images (nothing is built on this host)
# - takes a "pre-deploy" backup of the running database and uploads
# - `up -d`: the one-shot migrate job runs first; if it fails nothing else is
#   replaced and the old containers keep serving
# - waits for every service to report healthy and runs a smoke check
# - on failure, puts the PREVIOUS image tags back (images only)
#
# ROLLBACK LIMIT: rolling back swaps images, not data. Migrations that already
# ran stay applied. Previous code keeps working only while migrations are
# additive (see RELEASES.md). If a destructive migration shipped, restore the
# pre-deploy backup instead (RECOVERY.md).
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

skip_backup=0; rollback=1; local_images=0
while [ $# -gt 0 ]; do
    case "$1" in
        --local-images) local_images=1; shift ;;
        --skip-backup) skip_backup=1; shift ;;
        --no-rollback) rollback=0; shift ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_env_file
command -v docker >/dev/null || die "docker is not installed"
acquire_lock

state_file="$DEPLOY_DIR/.deployed-release"
prev_api=""; prev_web=""
if [ -f "$state_file" ]; then
    prev_api="$(sed -n 's/^API_TAG=//p' "$state_file")"
    prev_web="$(sed -n 's/^WEB_TAG=//p' "$state_file")"
fi

api_tag="${API_TAG:-$(sed -n 's/^API_TAG=//p' "$DEPLOY_DIR/release.env")}"
web_tag="${WEB_TAG:-$(sed -n 's/^WEB_TAG=//p' "$DEPLOY_DIR/release.env")}"
for tag in "$api_tag" "$web_tag"; do
    case "$tag" in
        ""|unset|*[!A-Za-z0-9_.-]*) die "release.env must name real image tags (found '${tag}'). Set API_TAG and WEB_TAG to sha-<commit>." ;;
    esac
done

free_mb="$(df -Pm "$DEPLOY_DIR" | awk 'NR==2 {print $4}')"
[ "${free_mb:-0}" -ge "${MIN_FREE_MB:-2048}" ] || die "only ${free_mb} MB free; need at least ${MIN_FREE_MB:-2048} MB"

dc config --quiet || die "the compose configuration is invalid"
log "deploying api ${api_tag} + frontend ${web_tag} (previous: ${prev_api:-none} + ${prev_web:-none})"

if [ "$local_images" -eq 1 ]; then
    log "using application images already loaded on this host"
else
    dc pull api frontend
fi

if [ "$skip_backup" -eq 0 ]; then
    if db_running; then
        log "taking a pre-deploy backup"
        ESHOP_LOCK_HELD=1 bash "$DEPLOY_DIR/scripts/backup.sh" --label pre-deploy
    else
        log "database is not running (first install?); skipping the pre-deploy backup"
    fi
else
    log "--skip-backup given: NOT taking a pre-deploy backup"
fi

fail() {
    log "DEPLOY FAILED: $*"
    dc ps -a || true
    for svc in migrate api queue scheduler frontend gateway db; do
        log "--- last log lines: $svc"
        dc logs --no-color --tail=25 "$svc" 2>&1 || true
    done
    if [ "$rollback" -eq 1 ] && [ -n "$prev_api" ] && [ -n "$prev_web" ] && { [ "$prev_api" != "$api_tag" ] || [ "$prev_web" != "$web_tag" ]; }; then
        log "putting the previous images back (${prev_api} + ${prev_web}); the database is NOT reverted"
        API_TAG="$prev_api" WEB_TAG="$prev_web" dc up -d --no-deps api queue scheduler frontend || log "rollback of the images failed too; the stack needs manual attention"
    fi
    exit 1
}

dc up -d --remove-orphans || fail "docker compose up failed (a failing migration stops here before anything is replaced)"
wait_healthy 240 db api queue scheduler frontend gateway || fail "services did not become healthy in time"

dc exec -T gateway wget -q -O - http://127.0.0.1:8080/api/health | grep -q '"status":"ok"' || fail "API smoke check failed"
dc exec -T frontend wget -q -O - http://127.0.0.1:3000/healthz | grep -q '^ok' || fail "frontend smoke check failed"

{
    echo "API_TAG=${api_tag}"
    echo "WEB_TAG=${web_tag}"
    echo "DEPLOYED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "DEPLOY_CHECKOUT=$(git -C "$DEPLOY_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
} > "$state_file"

docker image prune -f >/dev/null
log "deployed api ${api_tag} + frontend ${web_tag}"
