#!/usr/bin/env bats
# Extending the image with install-extensions in a derived image.
# docs/extensions.md "Install an extension" and "Optional extensions".
#
# The first test downloads Debian packages, the PHP source and a PECL release, so it needs network access and takes a
# minute or two.

load helpers

@test "install-extensions adds optional extensions, bundled and from PECL, and removes the toolchain again" {
    # tidy is bundled with PHP, yaml comes from PECL; both load a Debian library the image does not ship, which the purge
    # must keep. yaml 2.3.0 does not build on PHP 8.6 (docs/extensions.md), so an 8.6 image gets tidy only.
    # CONTRACT_OPTIONAL_EXTENSIONS replaces them, as the weekly workflow optional-extensions.yml does for the drivers.
    local -a extensions=(tidy yaml)
    if [[ -n "${CONTRACT_OPTIONAL_EXTENSIONS:-}" ]]; then
        read -r -a extensions <<<"$CONTRACT_OPTIONAL_EXTENSIONS"
    elif [[ "$IMAGE_PHP_VERSION" == 8.6 ]]; then
        extensions=(tidy)
    fi

    build_derived_image <<DOCKERFILE
FROM ${IMAGE}

USER root
RUN install-extensions ${extensions[*]}
USER www-data
DOCKERFILE

    # shellcheck disable=SC2016 # PHP code, its variables are not shell variables
    run -0 run_in_derived_image php -d display_startup_errors=1 -d error_reporting=-1 -r '
        foreach (array_slice($argv, 1) as $extension) {
            echo $extension, " ", extension_loaded($extension) ? "loaded" : "missing", "\n";
        }' "${extensions[@]}"
    assert_equal "$(printf '%s loaded\n' "${extensions[@]}")" "$output" "Extensions of the derived image, and PHP warnings"
    if [[ "$IMAGE_FLAVOR" == apache || "$IMAGE_FLAVOR" == fpm ]]; then
        run -0 run_in_derived_image php-fpm --test
        assert_equal "" "$output" "PHP-FPM warnings"
    fi
    run -127 run_in_derived_image gcc --version
    run -1 run_in_derived_image test -e /usr/src/php.tar.xz
}

@test "install-extensions refuses to run without root and says what to add to the Dockerfile" {
    run -1 run_in_image install-extensions tidy

    assert_contains "$output" "Must run as root: add USER root"
}
