#!/usr/bin/env bats
# Extending the image with install-extensions in a derived image.
# README.md "Extending the image".
#
# The first test downloads Debian packages and the PHP source, so it needs network access and takes a minute or two.

load helpers

@test "install-extensions adds an extension in a derived image and removes the toolchain again" {
    # The road-runner image already loads sockets, so it gets another extension that PHP bundles
    local extension=sockets
    if [[ "$IMAGE_FLAVOR" == road-runner ]]; then
        extension=calendar
    fi

    build_derived_image <<DOCKERFILE
FROM ${IMAGE}

USER root
RUN install-extensions ${extension}
USER www-data
DOCKERFILE

    run -0 run_in_derived_image php -r "echo extension_loaded('${extension}') ? 'loaded' : 'missing';"
    assert_equal loaded "$output"
    run -127 run_in_derived_image gcc --version
}

@test "install-extensions refuses to run without root and says what to add to the Dockerfile" {
    run -1 run_in_image install-extensions sockets

    assert_contains "$output" "Must run as root: add USER root"
}
