#!/usr/bin/env bash
# Restore the database (and optionally the uploaded images) from a backup.
#
#   scripts/restore.sh --db /path/eshop-...-db.sql.gz [--storage /path/eshop-...-storage.tar.gz] --yes
#
# THIS REPLACES THE CURRENT DATABASE CONTENT. Without --yes it only describes
# what it would do. Before touching anything it takes a safety backup of the
# current state (label "pre-restore") unless --no-safety-backup is given, so
# a mistaken restore can itself be undone.
#
# Steps: verify the files -> stop the web app, API, queue and scheduler ->
# drop every table in the application database and load the dump -> replace
# storage/app/public from the archive -> start everything (the migrate job
# applies any migrations newer than the dump) -> wait for healthy.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

db_dump=""; storage_archive=""; yes=0; safety=1
while [ $# -gt 0 ]; do
    case "$1" in
        --db) db_dump="${2:?--db needs a file}"; shift 2 ;;
        --storage) storage_archive="${2:?--storage needs a file}"; shift 2 ;;
        --yes) yes=1; shift ;;
        --no-safety-backup) safety=0; shift ;;
        *) die "unknown argument: $1" ;;
    esac
done
[ -n "$db_dump" ] || die "usage: restore.sh --db FILE [--storage FILE] --yes"
[ -f "$db_dump" ] || die "not found: $db_dump"
[ -z "$storage_archive" ] || [ -f "$storage_archive" ] || die "not found: $storage_archive"

require_env_file

log "verifying the backup files"
gzip -t "$db_dump" || die "$db_dump is not a valid gzip file"
gunzip -c "$db_dump" | tail -n 1 | grep -q '^-- Dump completed' || die "$db_dump looks truncated (no completion marker)"
[ -z "$storage_archive" ] || tar -tzf "$storage_archive" >/dev/null || die "$storage_archive is not a readable archive"
sums="${db_dump%-db.sql.gz}.sha256"
if [ -f "$sums" ]; then
    (cd "$(dirname "$sums")" && sha256sum -c --ignore-missing "$(basename "$sums")") || die "checksum mismatch: the backup is damaged"
else
    log "no .sha256 next to the dump; skipping the checksum comparison"
fi

if [ "$yes" -ne 1 ]; then
    [ "$safety" -eq 1 ] && note="take a safety backup, " || note="skip the safety backup, "
    echo "Dry run. With --yes this would: ${note}stop frontend/gateway/api/queue/scheduler,"
    echo "replace ALL tables in the application database with $db_dump,"
    [ -z "$storage_archive" ] || echo "replace storage/app/public with $storage_archive,"
    echo "then start the stack again. Nothing was changed."
    exit 2
fi

acquire_lock

if ! db_running; then
    log "starting the database container"
    dc up -d db
    wait_healthy 180 db || die "the database did not become healthy"
fi

if [ "$safety" -eq 1 ]; then
    log "taking a safety backup of the current state"
    ESHOP_LOCK_HELD=1 bash "$DEPLOY_DIR/scripts/backup.sh" --label pre-restore
fi

log "stopping the application"
dc stop gateway frontend api queue scheduler

log "replacing the database content"
{
    echo 'SET FOREIGN_KEY_CHECKS=0;'
    dc exec -T db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" exec mysql -u"$MYSQL_USER" -N -B -e "SELECT CONCAT(\"DROP TABLE IF EXISTS \`\", table_name, \"\`;\") FROM information_schema.tables WHERE table_schema = DATABASE()" "$MYSQL_DATABASE"'
    echo 'SET FOREIGN_KEY_CHECKS=1;'
} | dc exec -T db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" exec mysql -u"$MYSQL_USER" "$MYSQL_DATABASE"'
gunzip -c "$db_dump" | dc exec -T db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" exec mysql -u"$MYSQL_USER" "$MYSQL_DATABASE"'

if [ -n "$storage_archive" ]; then
    log "replacing uploaded images"
    dc run --rm --no-deps -T --entrypoint sh api -c 'mkdir -p /var/www/storage/app/public && rm -rf /var/www/storage/app/public/* && tar -xzf - -C /var/www/storage/app && chown -R www-data:www-data /var/www/storage/app/public' < "$storage_archive"
fi

log "starting the application"
dc up -d
wait_healthy 240 db api queue scheduler frontend gateway || die "the stack did not become healthy after the restore; check: scripts/dc ps && scripts/dc logs --tail=100"
log "restore complete"
