#!/bin/bash
#==============================================================================
# rootfs - build step of src/Dockerfile: turns an extension stage into the root
# filesystem of an image
#
# Usage, as root in a RUN step that mounts this script and install-extensions.sh
# (at /mnt/install-extensions):
#   rootfs purge [package...]   purge the given build-only packages, Ghostscript,
#                               the compiler toolchain and the PHP sources,
#                               record the PHP source the image was built from,
#                               and remove the caches and logs of the build
#   rootfs verify               fail when the purge broke a binary, an extension
#                               or PHP itself
#
# Reads BUILD_TYPE (prod also drops phpdbg and the default document root) and
# the environment of the upstream PHP image. Not part of the images.
#==============================================================================
set -euo pipefail

readonly INSTALL_EXTENSIONS=/mnt/install-extensions
readonly PHP_SOURCE_FILE=/usr/local/lib/yii2-docker/php-source.env

die() {
    printf 'rootfs: %s\n' "$1" >&2
    exit 1
}

# Usage: purge [package...]
purge() {
    local -a ghostscript

    # The upstream ENV that names the PHP source is not carried into the flattened image; install-extensions reads
    # this file to download and verify the same source later
    [[ "${PHP_SHA256:-}" =~ ^[0-9a-f]{64}$ && -n "${PHP_URL:-}" && -n "${PHP_VERSION:-}" ]] ||
        die "PHP_SHA256, PHP_URL or PHP_VERSION of the upstream image is missing or malformed."
    mkdir -p "$(dirname "$PHP_SOURCE_FILE")"
    printf 'PHP_VERSION=%s\nPHP_URL=%s\nPHP_SHA256=%s\n' "${PHP_VERSION}" "${PHP_URL}" "${PHP_SHA256}" \
        >"$PHP_SOURCE_FILE"

    # Ghostscript with its fonts and data (about 22 MiB, PDF, PS and EPS support in imagick) is not shipped; the
    # installer marks these packages manual, so they are purged by name and the toolchain purge auto-removes what only
    # they needed
    mapfile -t ghostscript < <(
        dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' ghostscript 'libgs[0-9]*' libgs-common poppler-data \
            fonts-urw-base35 xfonts-utils xfonts-encodings 2>/dev/null | awk '/^ii/ { print $2 }'
    )
    if [[ ${#ghostscript[@]} -gt 0 ]]; then
        apt-get purge -y "${ghostscript[@]}"
    fi

    # Build-only packages of the flavor, such as the Apache SDK
    if [[ $# -gt 0 ]]; then
        apt-get purge -y "$@"
    fi
    bash "$INSTALL_EXTENSIONS" --purge /usr/src/apt-auto-packages.txt

    if [[ "${BUILD_TYPE:?BUILD_TYPE is required}" == prod ]]; then
        rm -f /usr/local/bin/phpdbg /usr/local/php/man/man1/phpdbg.1
        rm -rf /var/www/html/*
    fi

    # Files that record when or how the build ran and that the image does not need: ldconfig's own cache of library
    # times (the loader reads ld.so.cache; ldconfig writes this file again when it runs), the log of
    # update-alternatives, the font caches, which fontconfig would find stale anyway (it validates them against
    # directory times, which the image exporter rewrites), and the log of fc-cache, whose lines follow the order the
    # file system lists the cache directory in. Without them two builds of the same sources give the same root
    # filesystem layer.
    rm -f /var/cache/ldconfig/aux-cache /var/log/alternatives.log /var/log/fontconfig.log
    rm -rf /var/cache/fontconfig/*
}

verify() {
    local -a deps

    # Upstream environment that the image stages declare again by hand; fail on drift. PHP names pkgconf since the
    # releases of December 2026, and the FrankenPHP image still names pkg-config, which depends on it.
    read -r -a deps <<<"${PHPIZE_DEPS:-}"
    [[ "${deps[*]}" =~ ^"autoconf dpkg-dev file g++ gcc libc-dev make "(pkgconf|pkg-config)" re2c"$ ]] ||
        die "PHPIZE_DEPS of the upstream image changed: ${PHPIZE_DEPS:-}"
    [[ "${PHP_INI_DIR:-}" == /usr/local/etc/php ]] || die "PHP_INI_DIR of the upstream image changed: ${PHP_INI_DIR:-}"
    [[ "${PHP_CFLAGS:-}" == "-fstack-protector-strong -fpic -fpie -O2 -D_LARGEFILE_SOURCE -D_FILE_OFFSET_BITS=64" ]] ||
        die "PHP_CFLAGS of the upstream image changed: ${PHP_CFLAGS:-}"
    [[ "${PHP_CPPFLAGS:-}" == "${PHP_CFLAGS}" ]] || die "PHP_CPPFLAGS of the upstream image changed: ${PHP_CPPFLAGS:-}"
    [[ "${PHP_LDFLAGS:-}" == "-Wl,-O1 -pie" ]] || die "PHP_LDFLAGS of the upstream image changed: ${PHP_LDFLAGS:-}"

    # Toolchain and sources gone, every ELF file resolves its libraries, PHP and PHP-FPM start cleanly
    bash "$INSTALL_EXTENSIONS" --verify
    [[ ! -e /usr/bin/apxs && ! -d /usr/include/apache2 ]] || die "The Apache SDK is left behind."

    # Node.js tooling, when present, must run. npm turns on Node's module compile cache, whose files differ from one
    # build to the next; it is not written, so the image ships no /tmp/node-compile-cache (owned by root until now)
    if [[ -e /usr/local/bin/node ]]; then
        export NODE_DISABLE_COMPILE_CACHE=1
        node --version
        npm --version
        npx --version
    fi
}

case "${1:-}" in
purge)
    shift
    purge "$@"
    ;;
verify)
    [[ $# -eq 1 ]] || die "Usage: rootfs verify"
    verify
    ;;
*)
    die "Usage: rootfs <purge [package...]|verify>"
    ;;
esac
