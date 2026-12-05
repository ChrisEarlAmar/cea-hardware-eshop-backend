#!/bin/sh
set -eu

cd /var/www

if [ "$(id -u)" != "0" ]; then
    exec "$@"
fi

# Named volumes keep whatever ownership an earlier container gave them (for
# example root, from a previous image), which would make Laravel unable to
# write sessions, cache or uploads. Fix only what is wrong, so a large
# uploads directory is not rewritten on every start.
mkdir -p storage/app/public storage/framework/cache/data storage/framework/sessions storage/framework/views storage/logs bootstrap/cache
find storage bootstrap/cache ! -user www-data -exec chown www-data:www-data {} + 2>/dev/null || true

# php-fpm keeps a root master (it needs that to open its log streams and to
# drop its workers to www-data); everything else - artisan, queue workers,
# the scheduler, migrations - runs unprivileged so the files it creates in
# the shared storage volume stay writable by the FPM workers.
case "${1:-}" in
    php-fpm|php-fpm8*) exec "$@" ;;
    *) exec su-exec www-data "$@" ;;
esac
