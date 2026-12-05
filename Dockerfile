# syntax=docker/dockerfile:1

FROM composer:2 AS vendor

WORKDIR /app

COPY composer.json composer.lock ./
RUN composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader --no-scripts

FROM node:22-alpine AS assets

WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

COPY . .
RUN npm run build

FROM php:8.3-fpm-alpine

ARG GIT_SHA=unknown
LABEL org.opencontainers.image.title="cea-hardware-eshop-backend" \
      org.opencontainers.image.revision=$GIT_SHA

WORKDIR /var/www

RUN apk add --no-cache icu-libs libzip su-exec \
    && apk add --no-cache --virtual .build-deps $PHPIZE_DEPS icu-dev libzip-dev oniguruma-dev \
    && docker-php-ext-install bcmath intl mbstring opcache pdo_mysql pcntl zip \
    && apk del .build-deps

# Runtime tuning for a 2 GiB host: see docker/php.ini and docker/php-fpm.conf.
COPY docker/php.ini $PHP_INI_DIR/conf.d/zz-eshop.ini
COPY docker/php-fpm.conf /usr/local/etc/php-fpm.d/zzz-eshop.conf

COPY --chown=www-data:www-data . .
COPY --from=vendor --chown=www-data:www-data /app/vendor ./vendor
COPY --from=assets --chown=www-data:www-data /app/public/build ./public/build
COPY docker/entrypoint.sh /usr/local/bin/docker-entrypoint
COPY docker/migrate.sh /usr/local/bin/eshop-migrate

# CRLF would break the #! line on a Windows checkout; .gitattributes also pins
# these scripts to LF, this is the belt-and-braces copy of that rule.
RUN sed -i 's/\r$//' /usr/local/bin/docker-entrypoint /usr/local/bin/eshop-migrate \
    && chmod +x /usr/local/bin/docker-entrypoint /usr/local/bin/eshop-migrate \
    && mkdir -p storage/app/public storage/framework/cache/data storage/framework/sessions storage/framework/views storage/logs bootstrap/cache \
    && chown -R www-data:www-data storage bootstrap/cache \
    && php artisan package:discover --ansi

ENTRYPOINT ["docker-entrypoint"]

CMD ["php-fpm"]
