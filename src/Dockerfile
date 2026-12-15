# syntax=docker/dockerfile:1.7
#==============================================================================
# Yii2 Docker - Debian Trixie + PHP for Yii2 applications, one target per flavor
#
#   apache       Apache with HTTP/2 in front of PHP-FPM, both under supervisord
#   fpm          PHP-FPM alone, FastCGI on port 9000, behind a web server in another container
#   cli          PHP command line: console commands, queue workers, CI
#   road-runner  RoadRunner serving HTTP on port 8080 through PHP worker processes
#   frankenphp   FrankenPHP serving HTTP on port 8080, in classic or worker mode
#
# Variants: full (testing), dev (development), prod (production), selected with BUILD_TYPE.
# docker-bake.hcl builds one target per flavor, PHP version and variant.
#
# Build flow:
#   ext-base -> ext-prod -> ext-dev -> ext-full   PHP, packages and extensions of each variant, shared by the flavors
#                                                 built on the upstream PHP image
#   php-rootfs                                    fpm and cli root filesystem: toolchain purged, result verified
#   road-runner-rootfs                            the same plus the sockets extension, for the road-runner flavor
#   apache-packages                               Apache and supervisord on top of the extensions
#   apache-json                                   native JSON log module, compiled against that Apache
#   apache-rootfs                                 apache root filesystem: toolchain and Apache SDK purged, verified
#   frankenphp-ext-base -> ... -> frankenphp-ext-full
#                                                 the same extension stages on the upstream FrankenPHP image, whose
#                                                 thread-safe PHP the FrankenPHP binary is linked against
#   frankenphp-rootfs                             frankenphp root filesystem: toolchain purged, file capability removed
#   php-env -> fpm-env                            environment and labels shared by the flavors (metadata, no layer)
#   apache, fpm, cli, road-runner, frankenphp     the root filesystem as one layer, then small configuration layers
#   final                                         default target of a plain docker build: the apache image
#
# The fpm and cli images copy the same root filesystem stage, so when they are built together their first layer is
# the same blob, which a host running both stores and pulls once. The road-runner image has its own, because it adds
# the sockets extension, and so has the frankenphp image, built on another upstream image.
#
# Reproducible layers: two builds of the same sources and upstream images give the same layers, so a registry stores
# and a host pulls only the layers whose content changed. docker-bake.hcl passes the constant SOURCE_DATE_EPOCH, which
# the stages that compile or install declare, and its digest targets rewrite the file times of every layer to it; the
# linker writes no build ID, and src/script/rootfs.sh removes the caches and logs that record when the build ran.
#==============================================================================

ARG BUILD_TYPE=dev
ARG PHP_VERSION=8.5

# Upstream tag prefix, differs from PHP_VERSION for release candidates (for example 8.6-rc)
ARG PHP_BASE_TAG=${PHP_VERSION}

# Extension lists, overridable per PHP version from docker-bake.hcl
ARG PHP_EXTENSIONS_PROD="@composer apcu bcmath gd imagick intl opcache pcntl pdo_mysql pdo_pgsql redis zip"
ARG PHP_EXTENSIONS_DEV="memcached mongodb soap xdebug yaml"
ARG PHP_EXTENSIONS_FULL="oci8 pdo_oci pdo_sqlsrv sqlsrv tidy"

# RoadRunner release of the road-runner flavor; docker-bake.hcl passes its ROADRUNNER_VERSION, keep both the same.
# Dependabot does not track an image reference built from an argument.
ARG ROADRUNNER_VERSION=3.4.0

# FrankenPHP release of the frankenphp flavor (the upstream image dunglas/frankenphp:<version>-php<PHP>-trixie);
# docker-bake.hcl passes its FRANKENPHP_VERSION, keep both the same. Dependabot does not track it either.
ARG FRANKENPHP_VERSION=1.14.1

#------------------------------------------------------------------------------
# Build Tools
#------------------------------------------------------------------------------
FROM mlocati/php-extension-installer:2.13.4 AS installer

FROM node:24-trixie-slim AS node

# RoadRunner, a static binary (MIT license) copied into the road-runner flavor
FROM ghcr.io/roadrunner-server/roadrunner:${ROADRUNNER_VERSION} AS roadrunner

#------------------------------------------------------------------------------
# Base: the upstream PHP-FPM image, which also holds the PHP command line, with the packages every flavor needs
#------------------------------------------------------------------------------
FROM php:${PHP_BASE_TAG}-fpm-trixie AS ext-base

# Set shell options for better error handling
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Build-time only settings, not persisted in the image environment
ARG DEBIAN_FRONTEND=noninteractive

# No GNU build ID in what the following stages link: the installer builds each PECL extension in a directory of a
# random name, so the ID, computed over debug information that is stripped afterwards, would differ in every build.
# Only the build stages carry this environment; the images start from php-env.
ENV LDFLAGS="-Wl,--build-id=none"

# Layer 01: Runtime packages; curl, openssl and ca-certificates are listed so the toolchain purge keeps them
# The auto-installed package list is saved because the installer marks some of them, toolchain included, as manual
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    openssl \
    && apt-mark showauto >/usr/src/apt-auto-packages.txt \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Layer 02: Install php-extension-installer tool
COPY --from=installer /usr/bin/install-php-extensions /usr/local/bin/

#------------------------------------------------------------------------------
# Production Extensions
#------------------------------------------------------------------------------
FROM ext-base AS ext-prod

ARG DEBIAN_FRONTEND=noninteractive
ARG IPE_GD_WITHOUTAVIF=1

# Build time that compilers and PECL write into what they build (build dates, registry files) instead of the clock:
# the constant of docker-bake.hcl. Declared in every stage that compiles or installs, as a build argument reaches
# only those; unset in a build without it, as before.
ARG SOURCE_DATE_EPOCH

# Extension list, default declared before the first stage
ARG PHP_EXTENSIONS_PROD

# Layer 03: Production extensions
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_PROD}

#------------------------------------------------------------------------------
# Development Extensions
#------------------------------------------------------------------------------
FROM ext-prod AS ext-dev

ARG DEBIAN_FRONTEND=noninteractive
ARG PHP_EXTENSIONS_DEV
ARG SOURCE_DATE_EPOCH

# Layer 04: Development extensions
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_DEV}

# Layer 05: Node.js and npm for front-end assets
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

#------------------------------------------------------------------------------
# Full Testing Extensions
#------------------------------------------------------------------------------
FROM ext-dev AS ext-full

ARG DEBIAN_FRONTEND=noninteractive
ARG PHP_EXTENSIONS_FULL
ARG SOURCE_DATE_EPOCH

# Layer 06: Full extensions (Oracle Instant Client and Microsoft ODBC Driver 18 are installed by the installer)
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_FULL}

#==============================================================================
# Root filesystem of the fpm and cli flavors
#==============================================================================
FROM ext-${BUILD_TYPE} AS php-rootfs

ARG BUILD_TYPE
ARG DEBIAN_FRONTEND=noninteractive

# Layer 07: tini, the init process the cli flavor runs its command under (signals, orphaned processes)
RUN apt-get update && apt-get install -y --no-install-recommends tini \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Layer 08: Remove the compiler toolchain and PHP sources with the purge logic install-extensions ships, and record
# the upstream PHP source (its ENV is not carried into the image) so install-extensions can rebuild extensions later
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs purge

# Layer 09: Integrity gate, fails the build when the purge broke a binary, an extension or PHP itself
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs verify

# Layer 10: Directories
# /run/yii2 holds the runtime state; the entrypoint creates its content at every start for the running user, so it is
# world-writable with the sticky bit (like /tmp) instead of belonging to one user. /etc/entrypoint.d belongs to root
# and ships empty for the startup hooks of derived images; /app is the default APP_BASE_DIR.
RUN install -d -o www-data -g www-data /var/www/.composer /var/www/.composer/cache /var/www/.npm /app \
    && install -d -m 1777 /run/yii2 \
    && install -d -m 0755 /etc/entrypoint.d

#==============================================================================
# Root filesystem of the road-runner flavor: the steps of php-rootfs, with the sockets extension built first
#==============================================================================
FROM ext-${BUILD_TYPE} AS road-runner-rootfs

ARG BUILD_TYPE
ARG DEBIAN_FRONTEND=noninteractive
ARG SOURCE_DATE_EPOCH

# Layer 07: sockets, which the Composer packages of a RoadRunner worker require (roadrunner/goridge and
# roadrunner/worker); built here only, so the other flavors do not load it
RUN install-php-extensions sockets

# Layer 08: tini, the init process RoadRunner and the commands run under (signals, orphaned processes)
RUN apt-get update && apt-get install -y --no-install-recommends tini \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Layer 09: Remove the compiler toolchain and PHP sources, and record the upstream PHP source
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs purge

# Layer 10: Integrity gate, fails the build when the purge broke a binary, an extension or PHP itself
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs verify

# Layer 11: Directories, as in php-rootfs
RUN install -d -o www-data -g www-data /var/www/.composer /var/www/.composer/cache /var/www/.npm /app \
    && install -d -m 1777 /run/yii2 \
    && install -d -m 0755 /etc/entrypoint.d

#==============================================================================
# Root filesystem of the apache flavor
#==============================================================================
FROM ext-${BUILD_TYPE} AS apache-packages

ARG DEBIAN_FRONTEND=noninteractive

# With it, Python compiles the byte code of supervisor and its own library validated by a hash of the source instead
# of its time, which the image exporter rewrites
ARG SOURCE_DATE_EPOCH

# Layer 07: Apache, its SDK and supervisor, resolved together so the JSON log module is compiled against the runtime
# Apache; the SDK is purged in apache-rootfs (gcc and libc6-dev are the upstream toolchain, kept until then)
RUN apt-get update && apt-get install -y --no-install-recommends \
    apache2 \
    apache2-dev \
    gcc \
    libc6-dev \
    supervisor \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Compile against the same Apache package as the runtime, keeping headers and compilers out of the final image.
FROM apache-packages AS apache-json

WORKDIR /build
COPY src/apache/ ./
RUN test "$(dpkg-query -W -f='${Version}' apache2-bin)" = "$(dpkg-query -W -f='${Version}' apache2-dev)" \
    && apxs -c -Wc,-std=c99 -Wc,-Wall -Wc,-Wextra -Wc,-Werror mod_yii2_log_json.c \
    && install -D -m 0755 .libs/mod_yii2_log_json.so /out/mod_yii2_log_json.so

FROM apache-packages AS apache-rootfs

ARG BUILD_TYPE
ARG DEBIAN_FRONTEND=noninteractive

# Layer 08: Remove the Apache SDK, the compiler toolchain and PHP sources, and record the upstream PHP source
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs purge apache2-dev

# Layer 09: Integrity gate, fails the build when the purge broke a binary, an extension or PHP itself
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs verify

#==============================================================================
# Extensions of the frankenphp flavor: the steps of ext-base to ext-full on the upstream FrankenPHP image, whose binary
# is linked against the thread-safe PHP of that image (built from php:<PHP>-zts-trixie, php:8.6-cli-trixie for 8.6).
# A chain of its own, so the stages and cache keys of the chain above stay as they are.
#==============================================================================
FROM dunglas/frankenphp:${FRANKENPHP_VERSION}-php${PHP_BASE_TAG}-trixie AS frankenphp-ext-base

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ARG DEBIAN_FRONTEND=noninteractive

# No GNU build ID in what the following stages link, as in ext-base
ENV LDFLAGS="-Wl,--build-id=none"

# Layer 01: Runtime packages, and the auto-installed package list the toolchain purge restores, as in ext-base
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    openssl \
    && apt-mark showauto >/usr/src/apt-auto-packages.txt \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Layer 02: Install php-extension-installer tool, the release the other flavors use instead of the image's own
COPY --from=installer /usr/bin/install-php-extensions /usr/local/bin/

FROM frankenphp-ext-base AS frankenphp-ext-prod

ARG DEBIAN_FRONTEND=noninteractive
ARG IPE_GD_WITHOUTAVIF=1
ARG SOURCE_DATE_EPOCH
ARG PHP_EXTENSIONS_PROD

# Layer 03: Production extensions
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_PROD}

FROM frankenphp-ext-prod AS frankenphp-ext-dev

ARG DEBIAN_FRONTEND=noninteractive
ARG PHP_EXTENSIONS_DEV
ARG SOURCE_DATE_EPOCH

# Layer 04: Development extensions
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_DEV}

# Layer 05: Node.js and npm for front-end assets
COPY --from=node /usr/local/bin/node /usr/local/bin/node
COPY --from=node /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/npm
RUN ln -s ../lib/node_modules/npm/bin/npm-cli.js /usr/local/bin/npm \
    && ln -s ../lib/node_modules/npm/bin/npx-cli.js /usr/local/bin/npx

FROM frankenphp-ext-dev AS frankenphp-ext-full

ARG DEBIAN_FRONTEND=noninteractive
ARG PHP_EXTENSIONS_FULL
ARG SOURCE_DATE_EPOCH

# Layer 06: Full extensions
# hadolint ignore=SC2086
RUN install-php-extensions ${PHP_EXTENSIONS_FULL}

#==============================================================================
# Root filesystem of the frankenphp flavor
#==============================================================================
FROM frankenphp-ext-${BUILD_TYPE} AS frankenphp-rootfs

ARG BUILD_TYPE
ARG DEBIAN_FRONTEND=noninteractive

# Layer 07: tini, the init process FrankenPHP and the commands run under (signals, orphaned processes)
RUN apt-get update && apt-get install -y --no-install-recommends tini \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Layer 08: Remove the compiler toolchain and PHP sources, and record the upstream PHP source
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs purge

# Layer 09: Integrity gate, fails the build when the purge broke a binary, an extension or PHP itself
RUN --mount=type=bind,source=src/script/rootfs.sh,target=/mnt/rootfs \
    --mount=type=bind,source=src/script/install-extensions.sh,target=/mnt/install-extensions \
    bash /mnt/rootfs verify

# Layer 10: FrankenPHP without the file capability cap_net_bind_service, which upstream adds so that a non-root user
# can bind ports 80 and 443: with it the kernel refuses to run the binary under --cap-drop ALL or no-new-privileges,
# and the image listens on port 8080. Removed here, in the stage the image copies as one layer, it costs no copy of
# the 60 MB binary. Then the upstream files this image replaces or does not use: its Caddyfile, its demo application
# and the Caddy directories /config and /data (XDG_CONFIG_HOME and XDG_DATA_HOME point to /tmp instead).
RUN setcap -r /usr/local/bin/frankenphp \
    && test -z "$(getcap /usr/local/bin/frankenphp)" \
    && frankenphp version \
    && rm -rf /app/public /config /data /etc/frankenphp/Caddyfile

# Layer 11: Directories, as in php-rootfs
RUN install -d -o www-data -g www-data /var/www/.composer /var/www/.composer/cache /var/www/.npm /app \
    && install -d -m 1777 /run/yii2 \
    && install -d -m 0755 /etc/entrypoint.d

#==============================================================================
# Environment and labels shared by the flavors (no layer: each flavor starts from one of these, then copies its root
# filesystem as its first layer)
#==============================================================================
FROM scratch AS php-env

ARG BUILD_TYPE
ARG PHP_BASE_TAG
ARG PHP_VERSION

# Upstream environment needed to run PHP and to build extensions (docker-php-ext-*, phpize, install-extensions)
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    PHPIZE_DEPS="autoconf dpkg-dev file g++ gcc libc-dev make pkg-config re2c" \
    PHP_INI_DIR=/usr/local/etc/php \
    PHP_CFLAGS="-fstack-protector-strong -fpic -fpie -O2 -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64" \
    PHP_CPPFLAGS="-fstack-protector-strong -fpic -fpie -O2 -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64" \
    PHP_LDFLAGS="-Wl,-O1 -pie"

# Variant and Composer home of the image user
ENV BUILD_TYPE=${BUILD_TYPE} \
    COMPOSER_HOME=/var/www/.composer

# Image metadata labels of every flavor; each flavor adds its title, description and flavor key. created, revision and
# version come from docker-bake.hcl. base.name names the upstream PHP image; a flavor built on another upstream image
# (frankenphp) sets it again.
LABEL io.github.yii2-extensions.build.type="${BUILD_TYPE}" \
    io.github.yii2-extensions.debian.version="trixie" \
    io.github.yii2-extensions.php.version="${PHP_VERSION}" \
    org.opencontainers.image.authors="@terabytesoftw" \
    org.opencontainers.image.base.name="php:${PHP_BASE_TAG}-fpm-trixie" \
    org.opencontainers.image.documentation="https://github.com/yii2-extensions/docker-images#readme" \
    org.opencontainers.image.licenses="BSD-3-Clause" \
    org.opencontainers.image.source="https://github.com/yii2-extensions/docker-images" \
    org.opencontainers.image.vendor="yii2-extensions"

FROM php-env AS fpm-env

# PHP settings of web requests (the PHP-FPM pool, php-fpm.d/zz-docker.conf) and the pool itself, shared by the apache
# and fpm flavors; the command line reads the variant's ini file instead
ENV PHP_MAX_EXECUTION_TIME=30 \
    PHP_MAX_FILE_UPLOADS=20 \
    PHP_MAX_INPUT_TIME=60 \
    PHP_MAX_INPUT_VARS=1000 \
    PHP_MEMORY_LIMIT=256M \
    PHP_POST_MAX_SIZE=50M \
    PHP_UPLOAD_MAX_FILESIZE=50M \
    # PHP Error Configuration
    PHP_DISPLAY_ERRORS=0 \
    PHP_DISPLAY_STARTUP_ERRORS=0 \
    PHP_ERROR_LOG=/proc/self/fd/2 \
    PHP_ERROR_REPORTING="E_ALL & ~E_DEPRECATED" \
    PHP_EXPOSE=0 \
    PHP_LOG_ERRORS=1 \
    # PHP Security Configuration
    PHP_ALLOW_URL_FOPEN=0 \
    PHP_ALLOW_URL_INCLUDE=0 \
    PHP_DATE_TIMEZONE="UTC" \
    PHP_DISABLE_FUNCTIONS="exec,passthru,shell_exec,system,proc_open,popen" \
    # PHP Session Configuration
    PHP_SESSION_HANDLER=files \
    PHP_SESSION_PATH=/run/yii2/sessions \
    # PHP-FPM Configuration
    PHP_FPM_ACCESS_LOG=/proc/self/fd/1 \
    PHP_FPM_CATCH_OUTPUT=yes \
    PHP_FPM_IDLE_TIMEOUT="10s" \
    PHP_FPM_LOG_LEVEL=warning \
    PHP_FPM_MAX_CHILDREN=50 \
    PHP_FPM_MAX_REQUESTS=500 \
    PHP_FPM_MAX_SPARE=35 \
    PHP_FPM_MIN_SPARE=5 \
    PHP_FPM_PING_PATH=/fpm-ping \
    PHP_FPM_PM=dynamic \
    PHP_FPM_REQUEST_TIMEOUT=30 \
    PHP_FPM_RLIMIT_FILES=131072 \
    PHP_FPM_SLOWLOG_TIMEOUT="5s" \
    PHP_FPM_START_SERVERS=5 \
    PHP_FPM_STATUS_PATH=/fpm-status

#==============================================================================
# apache: Apache with HTTP/2 in front of PHP-FPM, both under supervisord
#==============================================================================
FROM fpm-env AS apache

ARG BUILD_TYPE
ARG PHP_BASE_TAG
ARG PHP_VERSION

# Layer 01: Root filesystem as one layer, rebuilt only when the base image, packages or extensions change
# hadolint ignore=DL3067
COPY --from=apache-rootfs / /

# Environment variables (declared before the configuration layers, apache2ctl configtest reads them)
ENV SERVICE_TYPE=apache-fpm \
    # Application directory and its public directory, relative to it; the entrypoint derives the document root from them
    APP_BASE_DIR=/var/www/app \
    APP_BASE_DIR_REGEX=/var/www/app \
    APP_PUBLIC_DIR=web \
    # Apache Configuration
    APACHE_DOCUMENT_ROOT=/var/www/app/web \
    APACHE_DOCUMENT_ROOT_REGEX=/var/www/app/web \
    APACHE_HTTP_PORT=80 \
    APACHE_HTTPS_PORT=443 \
    APACHE_ERROR_LOG_FILE=/proc/self/fd/2 \
    # Seconds browsers may cache images, CSS, JavaScript and fonts (vhost-common.conf): one year; 0 revalidates on use
    APACHE_STATIC_CACHE_MAX_AGE=31536000 \
    # Apache MPM Event Configuration
    APACHE_ASYNC_REQUEST_WORKER_FACTOR=2 \
    # Seconds a stopping container gives the requests in flight; the whole stop fits Docker's 10-second grace period
    APACHE_GRACEFUL_SHUTDOWN_TIMEOUT=4 \
    APACHE_SERVER_LIMIT=32 \
    APACHE_MAX_CONNECTIONS_PER_CHILD=5000 \
    APACHE_MAX_REQUEST_WORKERS=800 \
    APACHE_MAX_SPARE_THREADS=100 \
    APACHE_MIN_SPARE_THREADS=25 \
    APACHE_START_SERVERS=4 \
    APACHE_THREAD_LIMIT=64 \
    APACHE_THREADS_PER_CHILD=25 \
    APACHE_LISTEN_BACKLOG=511 \
    # Apache Logging Configuration
    APACHE_ACCESS_LOG=/proc/self/fd/1 \
    # Apache optional: Enable HTTP to HTTPS redirect
    APACHE_SSL_ENABLED=true \
    # SSL Configuration
    SSL_AUTO_GENERATE=true

#------------------------------------------------------------------------------
# BEGIN runtime configuration
#------------------------------------------------------------------------------

# Layer 02: Apache, PHP-FPM, PHP and supervisor configuration
COPY src/etc/apache2/ /etc/apache2/
COPY --from=apache-json /out/mod_yii2_log_json.so /usr/lib/apache2/modules/mod_yii2_log_json.so
COPY src/etc/php-fpm.d/ /usr/local/etc/php-fpm.d/
COPY src/etc/php/${BUILD_TYPE}.ini /usr/local/etc/php/conf.d/99-app.ini
COPY src/supervisor/supervisord.conf /etc/supervisor/
COPY src/supervisor/conf.d/ /etc/supervisor/conf.d/

# Layer 03: Entrypoint with its library, health script, PHP-FPM runner, healthcheck command and extension installer
COPY src/script/common/ src/flavor/apache/common/ /usr/local/lib/yii2-docker/common/
COPY src/script/health/ /usr/local/lib/yii2-docker/health/
COPY --chmod=0755 src/script/php-fpm.sh /usr/local/lib/yii2-docker/yii2-php-fpm
COPY --chmod=0755 src/script/entrypoint.sh /usr/local/bin/entrypoint
COPY --chmod=0755 src/script/healthcheck.sh /usr/local/bin/healthcheck
COPY --chmod=0755 src/script/install-extensions.sh /usr/local/bin/install-extensions

# Layer 04: Directories, then an explicit list of Apache modules, configurations and sites
# /run/yii2 holds the runtime state; the entrypoint creates its content at every start for the running user, so it is
# world-writable with the sticky bit (like /tmp) instead of belonging to one user. Everything under /etc stays root's,
# including /etc/entrypoint.d, which ships empty for the startup hooks of derived images.
RUN install -d -o www-data -g www-data /var/www/.composer /var/www/.composer/cache /var/www/.npm /var/www/app \
    && install -d -m 1777 /run/yii2 \
    && install -d -m 0755 /etc/entrypoint.d \
    && chown -R root:root /etc/apache2 \
    && chmod 0755 /etc/apache2/ssl \
    && rm -rf /var/cache/apache2 /var/lib/php /var/lock/apache2 /var/run/apache2 \
    && rm -f /etc/apache2/conf-enabled/* /etc/apache2/sites-enabled/* /var/log/apache2/*.log \
    && a2dismod -q mpm_prefork mpm_worker \
    && a2enmod -q mpm_event alias env headers expires filter brotli http2 proxy proxy_fcgi rewrite setenvif ssl unique_id yii2_log_json \
    && a2enconf -q 01-performance 02-security 03-ssl-tls 04-compression 05-php-fpm 06-logging 07-health \
    && a2ensite -q vhost \
    && apache2ctl configtest \
    && rm -rf /run/yii2/apache

#------------------------------------------------------------------------------
# END runtime configuration
#------------------------------------------------------------------------------

# Labels of the flavor. The keys without a namespace repeat four of the io.github.yii2-extensions keys of the earlier
# releases and stay for compatibility (removing them is a breaking change); maintainer is covered by authors and vendor.
LABEL apache.version="2.4" \
    build.type="${BUILD_TYPE}" \
    debian.version="trixie" \
    maintainer="yii2-extensions" \
    php.version="${PHP_VERSION}" \
    io.github.yii2-extensions.apache.version="2.4" \
    io.github.yii2-extensions.flavor="apache" \
    org.opencontainers.image.description="Debian Trixie + PHP ${PHP_VERSION} FPM + Apache with HTTP/2 support for Yii2 applications. Build type: ${BUILD_TYPE}" \
    org.opencontainers.image.title="Yii2 Apache Docker Image"

# Default of APP_BASE_DIR; a container that moves the application sets its working directory as well (-w, working_dir)
WORKDIR /var/www/app

# The whole stack runs as www-data; --user <uid>:<gid> runs it as any user, --user root restores the root start
# hadolint ignore=DL3066
USER www-data

# Defaults of APACHE_HTTP_PORT and APACHE_HTTPS_PORT
EXPOSE 80 443

# Probes every second while the container starts (start interval, Docker Engine 25 or newer), every 30 seconds after
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --start-interval=1s --retries=3 CMD ["healthcheck"]

# supervisord, the container's main process, stops on SIGTERM: it stops Apache gracefully (SIGWINCH), then PHP-FPM
# (SIGQUIT), within Docker's default 10-second grace period. A command given to docker run receives SIGTERM itself.
STOPSIGNAL SIGTERM

ENTRYPOINT ["entrypoint"]

#==============================================================================
# fpm: PHP-FPM alone, FastCGI on port 9000 for a web server in another container
#==============================================================================
FROM fpm-env AS fpm

ARG BUILD_TYPE
ARG PHP_VERSION

# Layer 01: Root filesystem as one layer, the same as the cli flavor's
# hadolint ignore=DL3067
COPY --from=php-rootfs / /

# Application directory and its public directory, relative to it; the seconds a request in flight gets on a stop; the
# request log on standard error, because PHP-FPM, the main process here, points its own standard output to /dev/null
ENV APP_BASE_DIR=/app \
    APP_PUBLIC_DIR=public \
    PHP_FPM_ACCESS_LOG=/proc/self/fd/2 \
    PHP_FPM_PROCESS_CONTROL_TIMEOUT=5

# Layer 02: PHP-FPM pool (the apache flavor's, then the listener and stop timeout of this flavor) and PHP configuration
COPY src/etc/php-fpm.d/ src/flavor/fpm/php-fpm.d/ /usr/local/etc/php-fpm.d/
COPY src/etc/php/${BUILD_TYPE}.ini /usr/local/etc/php/conf.d/99-app.ini

# Layer 03: Entrypoint with its library, healthcheck command and extension installer
COPY src/script/common/ src/flavor/fpm/common/ /usr/local/lib/yii2-docker/common/
COPY --chmod=0755 src/script/entrypoint.sh /usr/local/bin/entrypoint
COPY --chmod=0755 src/flavor/fpm/healthcheck.php /usr/local/bin/healthcheck
COPY --chmod=0755 src/script/install-extensions.sh /usr/local/bin/install-extensions

LABEL io.github.yii2-extensions.flavor="fpm" \
    org.opencontainers.image.description="Debian Trixie + PHP ${PHP_VERSION} FPM for Yii2 applications behind a separate web server. Build type: ${BUILD_TYPE}" \
    org.opencontainers.image.title="Yii2 PHP-FPM Docker Image"

# Default of APP_BASE_DIR
WORKDIR /app

# PHP-FPM runs as www-data; --user <uid>:<gid> runs it as any user, --user root makes only its workers www-data
# hadolint ignore=DL3066
USER www-data

# FastCGI, for the web server container on the same network only
EXPOSE 9000

# Asks PHP-FPM for its ping page over FastCGI; every second while the container starts, every 30 seconds after
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --start-interval=1s --retries=3 CMD ["healthcheck"]

# PHP-FPM, the container's main process, stops gracefully on SIGQUIT: a request in flight gets
# PHP_FPM_PROCESS_CONTROL_TIMEOUT seconds, within Docker's default 10-second grace period. A command given to docker
# run receives SIGQUIT itself.
STOPSIGNAL SIGQUIT

ENTRYPOINT ["entrypoint"]

#==============================================================================
# cli: PHP command line for console commands, queue workers and CI
#==============================================================================
FROM php-env AS cli

ARG BUILD_TYPE
ARG PHP_VERSION

# Layer 01: Root filesystem as one layer, the same as the fpm flavor's (it holds PHP-FPM, which this flavor never runs)
# hadolint ignore=DL3067
COPY --from=php-rootfs / /

# Application directory and its public directory, relative to it
ENV APP_BASE_DIR=/app \
    APP_PUBLIC_DIR=public

# Layer 02: PHP configuration
COPY src/etc/php/${BUILD_TYPE}.ini /usr/local/etc/php/conf.d/99-app.ini

# Layer 03: Entrypoint with its library and extension installer
COPY src/script/common/ src/flavor/cli/common/ /usr/local/lib/yii2-docker/common/
COPY --chmod=0755 src/script/entrypoint.sh /usr/local/bin/entrypoint
COPY --chmod=0755 src/script/install-extensions.sh /usr/local/bin/install-extensions

LABEL io.github.yii2-extensions.flavor="cli" \
    org.opencontainers.image.description="Debian Trixie + PHP ${PHP_VERSION} CLI for Yii2 console commands, queue workers and CI. Build type: ${BUILD_TYPE}" \
    org.opencontainers.image.title="Yii2 PHP CLI Docker Image"

# Default of APP_BASE_DIR
WORKDIR /app

# The command runs as www-data; --user <uid>:<gid> runs it as any user, --user root as root
# hadolint ignore=DL3066
USER www-data

# tini, the container's main process, passes SIGTERM on to the command (src/flavor/cli/common/30-cli.sh)
STOPSIGNAL SIGTERM

ENTRYPOINT ["entrypoint"]

# The interactive PHP shell with docker run -it; without a terminal it reads nothing and exits
CMD ["php", "-a"]

#==============================================================================
# road-runner: RoadRunner serving HTTP on port 8080 through PHP worker processes
#==============================================================================
FROM php-env AS road-runner

ARG BUILD_TYPE
ARG PHP_VERSION
ARG ROADRUNNER_VERSION

# Layer 01: Root filesystem as one layer, the fpm and cli root filesystem plus the sockets extension
# hadolint ignore=DL3067
COPY --from=road-runner-rootfs / /

# Layer 02: RoadRunner, its own layer so that a RoadRunner update leaves the root filesystem layer as it is
COPY --from=roadrunner /usr/bin/rr /usr/local/bin/rr

# Application directory and its public directory, relative to it; the addresses of RoadRunner's HTTP server, of its
# status plugin (the health check asks the latter) and of its RPC server, the seconds RoadRunner's plugins get to stop
# and the mode of its log. The RoadRunner configuration file reads them (${VAR}): the image's /etc/rr.yaml does, an
# application's own .rr.yaml should.
ENV APP_BASE_DIR=/app \
    APP_PUBLIC_DIR=public \
    ROADRUNNER_HTTP_ADDRESS=0.0.0.0:8080 \
    ROADRUNNER_STATUS_ADDRESS=127.0.0.1:2114 \
    ROADRUNNER_RPC_ADDRESS=tcp://127.0.0.1:6001 \
    ROADRUNNER_GRACE_PERIOD=5 \
    ROADRUNNER_LOG_MODE=production

# Layer 03: PHP configuration (the variant's, then the flavor's: PHP errors go to standard error, because standard
# output of a worker is its protocol with RoadRunner) and the RoadRunner configuration of an application without one
COPY src/etc/php/${BUILD_TYPE}.ini /usr/local/etc/php/conf.d/99-app.ini
COPY src/flavor/road-runner/php/zz-road-runner.ini /usr/local/etc/php/conf.d/zz-road-runner.ini
COPY src/flavor/road-runner/rr.yaml /etc/rr.yaml

# Layer 04: Entrypoint with its library, healthcheck command and extension installer, then the script that runs
# RoadRunner and bounds its stop (ROADRUNNER_STOP_TIMEOUT, which defaults to ROADRUNNER_GRACE_PERIOD plus two)
COPY src/script/common/ src/flavor/road-runner/common/ /usr/local/lib/yii2-docker/common/
COPY --chmod=0755 src/script/entrypoint.sh /usr/local/bin/entrypoint
COPY --chmod=0755 src/flavor/road-runner/healthcheck.php /usr/local/bin/healthcheck
COPY --chmod=0755 src/script/install-extensions.sh /usr/local/bin/install-extensions
COPY --chmod=0755 src/flavor/road-runner/roadrunner.sh /usr/local/lib/yii2-docker/yii2-roadrunner

LABEL io.github.yii2-extensions.flavor="road-runner" \
    io.github.yii2-extensions.roadrunner.version="${ROADRUNNER_VERSION}" \
    org.opencontainers.image.description="Debian Trixie + PHP ${PHP_VERSION} CLI + RoadRunner ${ROADRUNNER_VERSION} for Yii2 applications. Build type: ${BUILD_TYPE}" \
    org.opencontainers.image.title="Yii2 RoadRunner Docker Image"

# Default of APP_BASE_DIR
WORKDIR /app

# RoadRunner and its workers run as www-data; --user <uid>:<gid> runs them as any user, --user root makes root
# initialize the container and run RoadRunner as www-data
# hadolint ignore=DL3066
USER www-data

# Default of ROADRUNNER_HTTP_ADDRESS
EXPOSE 8080

# Asks RoadRunner's status plugin whether an HTTP worker is ready; every second while the container starts, every 30
# seconds after
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --start-interval=1s --retries=3 CMD ["healthcheck"]

# tini, the container's main process, passes SIGTERM on to RoadRunner, which stops gracefully: it lets the requests in
# flight finish and exits with 0, or with 1 when they outlast ROADRUNNER_GRACE_PERIOD. A request still running after
# ROADRUNNER_STOP_TIMEOUT seconds is cut and the container exits with 143, within Docker's default 10-second grace
# period. A command given to docker run gets SIGTERM itself.
STOPSIGNAL SIGTERM

ENTRYPOINT ["entrypoint"]

#==============================================================================
# frankenphp: FrankenPHP serving HTTP on port 8080, in classic or worker mode
#==============================================================================
FROM php-env AS frankenphp

ARG BUILD_TYPE
ARG FRANKENPHP_VERSION
ARG PHP_BASE_TAG
ARG PHP_VERSION

# Layer 01: Root filesystem as one layer: PHP, the extensions and the FrankenPHP binary of the upstream image
# hadolint ignore=DL3067
COPY --from=frankenphp-rootfs / /

# The upstream environment FrankenPHP needs, which the flattening dropped: Go's cgo pointer check off, as upstream
# sets it, and the Caddy state directories, in /tmp, which every user can write (the autosaved configuration, the
# instance id and the locks; the image obtains no certificates).
ENV GODEBUG=cgocheck=0 \
    XDG_CONFIG_HOME=/tmp/frankenphp/config \
    XDG_DATA_HOME=/tmp/frankenphp/data

# Application directory and its public directory, relative to it; the port of the HTTP server, the mode (classic or
# worker), the requests after which FrankenPHP restarts a PHP thread (0: never), the address of Caddy's admin API (off,
# a Unix socket or a loopback address) and the seconds a stop may take before the requests still running are cut (0:
# no limit). The Caddyfile reads them ({$VAR}): the image's /etc/frankenphp/Caddyfile does, an application's own
# should. FRANKENPHP_WORKER_COUNT, the workers of the worker mode, is twice the CPUs when it is unset.
ENV APP_BASE_DIR=/app \
    APP_PUBLIC_DIR=public \
    FRANKENPHP_HTTP_PORT=8080 \
    FRANKENPHP_MODE=classic \
    FRANKENPHP_MAX_REQUESTS=0 \
    FRANKENPHP_ADMIN_ADDRESS=off \
    FRANKENPHP_STOP_TIMEOUT=7

# PHP settings of the requests FrankenPHP serves, with the names and defaults of the PHP-FPM pool of the apache and fpm
# flavors (frankenphp.d/zz-frankenphp.ini reads them); the command line reads the variant's ini file alone
ENV PHP_MAX_EXECUTION_TIME=30 \
    PHP_MAX_FILE_UPLOADS=20 \
    PHP_MAX_INPUT_TIME=60 \
    PHP_MAX_INPUT_VARS=1000 \
    PHP_MEMORY_LIMIT=256M \
    PHP_POST_MAX_SIZE=50M \
    PHP_UPLOAD_MAX_FILESIZE=50M \
    PHP_DISPLAY_ERRORS=0 \
    PHP_ERROR_REPORTING="E_ALL & ~E_DEPRECATED" \
    PHP_EXPOSE=0 \
    PHP_ALLOW_URL_FOPEN=0 \
    PHP_ALLOW_URL_INCLUDE=0 \
    PHP_DATE_TIMEZONE="UTC" \
    PHP_DISABLE_FUNCTIONS="exec,passthru,shell_exec,system,proc_open,popen"

# Layer 02: PHP configuration (the variant's, then the settings of the requests FrankenPHP serves, in a directory only
# FrankenPHP scans) and the Caddyfile of an application without one
COPY src/etc/php/${BUILD_TYPE}.ini /usr/local/etc/php/conf.d/99-app.ini
COPY src/flavor/frankenphp/php/ /usr/local/etc/php/frankenphp.d/
COPY src/flavor/frankenphp/Caddyfile /etc/frankenphp/Caddyfile

# Layer 03: Entrypoint with its library, healthcheck command and extension installer, then the script that runs
# FrankenPHP and bounds its stop (FRANKENPHP_STOP_TIMEOUT)
COPY src/script/common/ src/flavor/frankenphp/common/ /usr/local/lib/yii2-docker/common/
COPY --chmod=0755 src/script/entrypoint.sh /usr/local/bin/entrypoint
COPY --chmod=0755 src/flavor/frankenphp/healthcheck.php /usr/local/bin/healthcheck
COPY --chmod=0755 src/script/install-extensions.sh /usr/local/bin/install-extensions
COPY --chmod=0755 src/flavor/frankenphp/frankenphp.sh /usr/local/lib/yii2-docker/yii2-frankenphp

LABEL io.github.yii2-extensions.flavor="frankenphp" \
    io.github.yii2-extensions.frankenphp.version="${FRANKENPHP_VERSION}" \
    org.opencontainers.image.base.name="dunglas/frankenphp:${FRANKENPHP_VERSION}-php${PHP_BASE_TAG}-trixie" \
    org.opencontainers.image.description="Debian Trixie + PHP ${PHP_VERSION} ZTS + FrankenPHP ${FRANKENPHP_VERSION} for Yii2 applications. Build type: ${BUILD_TYPE}" \
    org.opencontainers.image.title="Yii2 FrankenPHP Docker Image"

# Default of APP_BASE_DIR
WORKDIR /app

# FrankenPHP runs as www-data; --user <uid>:<gid> runs it as any user, --user root makes root initialize the container
# and run FrankenPHP as www-data
# hadolint ignore=DL3066
USER www-data

# Default of FRANKENPHP_HTTP_PORT
EXPOSE 8080

# Asks FrankenPHP for HEALTHCHECK_PATH, which the Caddyfile answers itself; every second while the container starts,
# every 30 seconds after
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --start-interval=1s --retries=3 CMD ["healthcheck"]

# tini, the container's main process, passes SIGTERM on to FrankenPHP, which stops gracefully: it lets the requests in
# flight finish and exits with 0. A request still running after FRANKENPHP_STOP_TIMEOUT seconds is cut and the
# container exits with 143, within Docker's default 10-second grace period. A command given to docker run gets SIGTERM
# itself.
STOPSIGNAL SIGTERM

ENTRYPOINT ["entrypoint"]

#==============================================================================
# Final Stage (default target of a plain docker build)
#==============================================================================
FROM apache AS final
