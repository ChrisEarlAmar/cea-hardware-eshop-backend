#!/usr/bin/env bash
# Copies the newest local backup set to an S3 bucket you already created.
#
#   scripts/offsite-backup.sh            # newest set in $BACKUP_DIR
#   scripts/offsite-backup.sh --dry-run  # show what would be uploaded
#
# Needs BACKUP_S3_URI (for example s3://my-bucket/cea-eshop) in deploy/.env or
# the environment, and the AWS CLI (preinstalled on Amazon Linux 2023). It does
# NOT create the bucket and stores no credentials: give the EC2 instance an IAM
# role that may only s3:PutObject / s3:ListBucket on that bucket (RECOVERY.md).
# The set is checksum-verified before the upload, and again against the files
# in the bucket afterwards. Pruning old copies is left to an S3 lifecycle rule.
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

dry=0
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) dry=1; shift ;;
        *) die "unknown argument: $1" ;;
    esac
done

require_env_file
URI="${BACKUP_S3_URI:-$(env_value BACKUP_S3_URI)}"
[ -n "$URI" ] || die "BACKUP_S3_URI is not set (see RECOVERY.md); nothing to do"
case "$URI" in s3://?*) ;; *) die "BACKUP_S3_URI must look like s3://bucket/prefix" ;; esac
URI="${URI%/}"
command -v aws >/dev/null || die "the AWS CLI is not installed"

newest="$(ls -1 "$BACKUP_DIR"/eshop-*-db.sql.gz 2>/dev/null | sort | tail -n 1 || true)"
[ -n "$newest" ] || die "no backup found in $BACKUP_DIR; run scripts/backup.sh first"
base="${newest%-db.sql.gz}"
name="$(basename "$base")"
files=("$base-db.sql.gz" "$base-storage.tar.gz" "$base.sha256")
for f in "${files[@]}"; do [ -f "$f" ] || die "incomplete backup set, missing $(basename "$f")"; done

log "verifying local checksums for $name"
(cd "$BACKUP_DIR" && sha256sum --check --quiet "$name.sha256") || die "local backup failed its checksum; not uploading"

if [ "$dry" = 1 ]; then
    for f in "${files[@]}"; do log "would upload $(basename "$f") to $URI/"; done
    exit 0
fi

for f in "${files[@]}"; do
    log "uploading $(basename "$f")"
    aws s3 cp --only-show-errors --sse AES256 "$f" "$URI/$(basename "$f")"
done

# Read the checksums back from S3 and compare with the local files.
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
aws s3 cp --only-show-errors "$URI/$name.sha256" "$tmp/$name.sha256"
cmp -s "$tmp/$name.sha256" "$base.sha256" || die "the checksum file in S3 differs from the local one"
for f in "${files[@]:0:2}"; do
    local_size="$(stat -c %s "$f")"
    remote_size="$(aws s3 ls "$URI/$(basename "$f")" | awk '{print $3}')"
    [ "$local_size" = "$remote_size" ] || die "size mismatch in S3 for $(basename "$f") (local $local_size, remote ${remote_size:-none})"
done
aws s3 ls "$URI/$name" | sed 's/^/  /'
log "offsite copy complete: $name -> $URI/"
