#!/usr/bin/env bash
# Creates deploy/.env from .env.example with freshly generated secrets.
# Refuses to overwrite an existing file. Secrets are written to the file only,
# never printed. The file is created readable by its owner alone.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

[ ! -e .env ] || { echo "deploy/.env already exists; not touching it." >&2; exit 1; }
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 1; }

rand() { openssl rand -base64 48 | tr -d '/+=\n' | cut -c1-32; }

umask 077
sed \
    -e "s|^APP_KEY=.*|APP_KEY=base64:$(openssl rand -base64 32)|" \
    -e "s|^DB_PASSWORD=.*|DB_PASSWORD=$(rand)|" \
    -e "s|^MYSQL_ROOT_PASSWORD=.*|MYSQL_ROOT_PASSWORD=$(rand)|" \
    .env.example > .env

echo "Created deploy/.env (mode 600) with generated APP_KEY, DB_PASSWORD and MYSQL_ROOT_PASSWORD."
echo "Review it and add Stripe/mail values only if you need them. Keep a private copy of this file off the"
echo "server: the secrets in it are not part of the database or upload backups. (This app stores no encrypted"
echo "columns today, so a lost APP_KEY would invalidate sessions rather than data, but treat changing it as deliberate.)"
