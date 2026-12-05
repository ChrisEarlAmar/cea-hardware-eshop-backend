#!/bin/sh
# One-shot migration job for the "migrate" compose service.
#
# 1. Wait until MySQL accepts this application's credentials. Every failed
#    attempt prints the real driver error (connection refused, access denied,
#    unknown database...) so a misconfiguration is visible immediately and is
#    not hidden behind a generic "retrying".
# 2. Run `migrate --force` exactly once. Migrations are never retried: a
#    half-applied migration must be looked at, not repeated blindly.
#
# It never seeds, resets or drops anything.
set -eu

tries="${DB_WAIT_TRIES:-40}"
delay="${DB_WAIT_DELAY:-3}"
attempt=1

while :; do
    if error="$(php -r '
        try {
            new PDO(
                sprintf("mysql:host=%s;port=%s;dbname=%s", getenv("DB_HOST"), getenv("DB_PORT") ?: 3306, getenv("DB_DATABASE")),
                getenv("DB_USERNAME"),
                getenv("DB_PASSWORD"),
                [PDO::ATTR_TIMEOUT => 5, PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION]
            );
        } catch (Throwable $e) {
            fwrite(STDERR, $e->getMessage());
            exit(1);
        }
    ' 2>&1)"; then
        break
    fi

    echo "database not ready (attempt ${attempt}/${tries}): ${error}" >&2

    if [ "$attempt" -ge "$tries" ]; then
        echo "giving up: the database never became reachable with the configured credentials" >&2
        exit 1
    fi

    attempt=$((attempt + 1))
    sleep "$delay"
done

exec php artisan migrate --force --no-interaction
