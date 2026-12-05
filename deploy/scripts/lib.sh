#!/usr/bin/env bash
# Shared helpers for the deployment scripts. Source this file; do not run it.

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Default: a sibling of the repository folders, e.g. /opt/cea-hardware-eshop/backups
BACKUP_DIR="${BACKUP_DIR:-$(cd "$DEPLOY_DIR/../.." && pwd)/backups}"

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# docker compose with the project's two env files, always from deploy/.
# Shell environment variables (e.g. API_TAG=...) override both files.
dc() {
    (cd "$DEPLOY_DIR" && docker compose --env-file "$DEPLOY_DIR/.env" --env-file "$DEPLOY_DIR/release.env" "$@")
}

require_env_file() {
    [ -f "$DEPLOY_DIR/.env" ] || die "deploy/.env is missing. Run scripts/init-env.sh to create it with fresh secrets."
}

# One deployment/backup/restore at a time on this host, across both
# repositories' workflows and any manual run. Nested calls from a script that
# already holds the lock set ESHOP_LOCK_HELD=1.
acquire_lock() {
    [ "${ESHOP_LOCK_HELD:-}" = "1" ] && return 0
    exec 9>"$DEPLOY_DIR/.deploy.lock"
    flock -n 9 || die "another deploy, backup or restore is running (lock: $DEPLOY_DIR/.deploy.lock)"
    export ESHOP_LOCK_HELD=1
}

# Read one KEY=VALUE from deploy/.env without sourcing the file.
env_value() {
    sed -n "s/^$1=//p" "$DEPLOY_DIR/.env" | tail -n 1 | sed -e 's/^"//' -e 's/"$//'
}

service_health() {
    local cid
    cid="$(dc ps -q "$1" 2>/dev/null | head -n 1)"
    [ -n "$cid" ] || { echo missing; return; }
    docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$cid" 2>/dev/null || echo missing
}

# wait_healthy TIMEOUT_SECONDS service...  (returns 1 on timeout)
wait_healthy() {
    local timeout="$1"; shift
    local deadline=$((SECONDS + timeout)) svc pending
    while :; do
        pending=""
        for svc in "$@"; do
            [ "$(service_health "$svc")" = "healthy" ] || pending="$pending $svc"
        done
        [ -z "$pending" ] && return 0
        if [ "$SECONDS" -ge "$deadline" ]; then
            log "not healthy after ${timeout}s:${pending}"
            return 1
        fi
        sleep 3
    done
}

db_running() { [ "$(service_health db)" = "healthy" ]; }
