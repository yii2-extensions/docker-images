#!/usr/bin/env bats
# Image labels: the OCI annotation keys and the namespaced labels of the image, the flavor among them.
# docs/tags.md "Image labels".

load helpers

@test "carries the OCI title, description, source, documentation, licenses, vendor, version and base image labels" {
    local key
    for key in title description source documentation licenses vendor version base.name; do
        if [[ -z "$(image_label "org.opencontainers.image.${key}")" ]]; then
            printf 'Missing or empty label: org.opencontainers.image.%s\n' "$key" >&2
            return 1
        fi
    done

    assert_equal BSD-3-Clause "$(image_label org.opencontainers.image.licenses)"
    assert_equal https://github.com/yii2-extensions/docker-images "$(image_label org.opencontainers.image.source)"
}

@test "names its PHP version and variant under the io.github.yii2-extensions namespace and under the earlier keys" {
    only_for_flavors apache

    assert_equal "$IMAGE_PHP_VERSION" "$(image_label io.github.yii2-extensions.php.version)"
    assert_equal "$IMAGE_PHP_VERSION" "$(image_label php.version)"
    assert_equal "$IMAGE_VARIANT" "$(image_label io.github.yii2-extensions.build.type)"
    assert_equal "$IMAGE_VARIANT" "$(image_label build.type)"
}

@test "names its Apache and Debian versions under the io.github.yii2-extensions namespace and under the earlier keys" {
    only_for_flavors apache

    assert_equal 2.4 "$(image_label io.github.yii2-extensions.apache.version)"
    assert_equal 2.4 "$(image_label apache.version)"
    assert_equal trixie "$(image_label io.github.yii2-extensions.debian.version)"
    assert_equal trixie "$(image_label debian.version)"
}

@test "names its flavor, PHP version, variant and Debian version under the io.github.yii2-extensions namespace" {
    # Images built before the flavors carry no flavor label and are all apache images; any other image names its flavor
    local flavor
    flavor="$(image_label io.github.yii2-extensions.flavor)"
    if [[ -n "$flavor" || "$IMAGE_FLAVOR" != apache ]]; then
        assert_equal "$IMAGE_FLAVOR" "$flavor" "io.github.yii2-extensions.flavor"
    fi
    assert_equal "$IMAGE_PHP_VERSION" "$(image_label io.github.yii2-extensions.php.version)"
    assert_equal "$IMAGE_VARIANT" "$(image_label io.github.yii2-extensions.build.type)"
    assert_equal trixie "$(image_label io.github.yii2-extensions.debian.version)"
}

@test "names the exact PHP release it runs, which every image built by CI is given" {
    local labels release
    labels="$(docker image inspect --format '{{json .Config.Labels}}' "$IMAGE")"
    # An image from before the label lacks the key; a build that was not given PHP_RELEASE carries it empty
    if ! jq -e 'has("io.github.yii2-extensions.php.release")' <<<"$labels" >/dev/null; then
        skip "the image predates the label"
    fi
    release="$(image_label io.github.yii2-extensions.php.release)"
    if [[ -z "$release" && -z "$(image_label org.opencontainers.image.revision)" ]]; then
        skip "built without PHP_RELEASE"
    fi

    run -0 run_in_image php -n -r 'echo PHP_VERSION;'
    assert_equal "$output" "$release" "io.github.yii2-extensions.php.release"
}

@test "names the thread model of its PHP, zts or nts" {
    local labels
    labels="$(docker image inspect --format '{{json .Config.Labels}}' "$IMAGE")"
    if ! jq -e 'has("io.github.yii2-extensions.php.thread-safety")' <<<"$labels" >/dev/null; then
        skip "the image predates the label"
    fi

    run -0 run_in_image php -n -r 'echo PHP_ZTS ? "zts" : "nts";'
    assert_equal "$output" "$(image_label io.github.yii2-extensions.php.thread-safety)" \
        "io.github.yii2-extensions.php.thread-safety"
}
