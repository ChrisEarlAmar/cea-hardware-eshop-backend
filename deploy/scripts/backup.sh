#!/usr/bin/env bash
# Consistent backup of the database and the uploaded images.
#
#   scripts/backup.sh [--label NAME]
#
# Writes, into $BACKUP_DIR (default: ../../backups next to the repositories):
#   eshop-<UTC time>[-label]-db.sql.gz       mysqldump --single-transaction (no table locks)
#   eshop-<UTC time>[-label]-storage.tar.gz  storage/app/public (product images)
#   eshop-<UTC time>[-label].sha256          checksums of the two files
# Each file is verified before it is kept, and only the newest BACKUP_KEEP
# sets (default 14) are retained. The database password is read inside the db
# container; it never appears on this host's command line or in the output.
#
# This is a local backup: it does NOT survive loss of the instance. See
# RECOVERY.md for getting copies off the machine.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

label=""
while [ $# -gt 0 ]; do
    case "$1" in
        --label) label="${2:?--label needs a value}"; shift 2 ;;
        *) die "unknown argument: $1" ;;
    esac
done
case "$label" in *[!A-Za-z0-9_-]*) die "label may only contain letters, digits, - and _" ;; esac

require_env_file
acquire_lock
KEEP="${BACKUP_KEEP:-$(env_value BACKUP_KEEP)}"; KEEP="${KEEP:-14}"

db_running || die "the database container is not healthy; nothing to back up (start the stack first)"

umask 077
mkdir -p "$BACKUP_DIR"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
prefix="$BACKUP_DIR/eshop-${stamp}${label:+-$label}"
db_file="$prefix-db.sql.gz"
storage_file="$prefix-storage.tar.gz"

cleanup() { rm -f "$db_file.partial" "$storage_file.partial"; }
trap cleanup EXIT

log "dumping database"
dc exec -T db sh -c 'MYSQL_PWD="$MYSQL_PASSWORD" exec mysqldump --single-transaction --no-tablespaces --routines --triggers --default-character-set=utf8mb4 -u"$MYSQL_USER" "$MYSQL_DATABASE"' \
    | gzip -9 > "$db_file.partial"
gzip -t "$db_file.partial"
# mysqldump writes this trailer only when it finished; a truncated dump lacks it.
gunzip -c "$db_file.partial" | tail -n 1 | grep -q '^-- Dump completed' \
    || die "the database dump looks truncated (no completion marker); not keeping it"

log "archiving uploaded images"
dc exec -T gateway tar -C /var/www/storage/app -czf - public > "$storage_file.partial"
tar -tzf "$storage_file.partial" >/dev/null || die "the storage archive is unreadable; not keeping it"

mv "$db_file.partial" "$db_file"
mv "$storage_file.partial" "$storage_file"
(cd "$BACKUP_DIR" && sha256sum "$(basename "$db_file")" "$(basename "$storage_file")" > "$(basename "$prefix").sha256")
trap - EXIT

# Retention: drop whole sets beyond the newest $KEEP.
mapfile -t old < <(ls -1 "$BACKUP_DIR"/eshop-*-db.sql.gz 2>/dev/null | sort | head -n "-$KEEP")
for f in "${old[@]}"; do
    [ -n "$f" ] || continue
    base="${f%-db.sql.gz}"
    rm -f "$f" "$base-storage.tar.gz" "$base.sha256"
    log "removed old backup set $(basename "$base")"
done

log "backup complete: $(basename "$prefix") (db $(du -h "$db_file" | cut -f1), storage $(du -h "$storage_file" | cut -f1)) in $BACKUP_DIR"
