#!/usr/bin/env bats
# Where the application lives: APP_BASE_DIR and APP_PUBLIC_DIR, and how they relate to APACHE_DOCUMENT_ROOT.
# docs/configuration.md "Application directory"; README.md "Configuration".
#
# The tests that move the application mount it at /app with its public directory renamed to public/, the layout every
# image of the family shares and the default of the fpm and cli flavors. The image's defaults (/var/www/app and web/ for
# apache) are what every other test file uses.

load helpers

# Usage: prepare_public_app
# Copies the fixture with its public directory named public/, so nothing can be served from web/ by mistake.
prepare_public_app() {
    prepare_app
    if [[ "$APP_PUBLIC" != public ]]; then
        mv "${APP_DIR}/${APP_PUBLIC}" "${APP_DIR}/public"
    fi
}

@test "serves the application from APP_PUBLIC_DIR under APP_BASE_DIR, with its published assets" {
    only_for_flavors apache

    prepare_public_app
    mkdir -p "${APP_DIR}/public/assets/abc123"
    echo 'app();' >"${APP_DIR}/public/assets/abc123/app.js"
    chmod -R a+rX "${APP_DIR}/public/assets"

    APP_TARGET=/app start_app APP_BASE_DIR=/app APP_PUBLIC_DIR=public

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .uri == "/site/index"'
    assert_equal 'app();' "$(http_get /assets/abc123/app.js)"
}

@test "serves the application from APP_PUBLIC_DIR under APP_BASE_DIR as www-data by default" {
    only_for_flavors apache

    prepare_public_app

    start_container --volume "${APP_DIR}:/app:ro,Z" APP_BASE_DIR=/app APP_PUBLIC_DIR=public \
        SKIP_COMPOSER_INSTALL=true

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .uid == 33'
}

@test "prepares APP_BASE_DIR as the --user: runtime/, assets/ and uploads/ of APP_PUBLIC_DIR, Composer, migrations" {
    prepare_public_app

    APP_TARGET=/app run -0 run_app APP_BASE_DIR=/app APP_PUBLIC_DIR=public SKIP_COMPOSER_INSTALL=false \
        YII_RUN_MIGRATIONS=true -- true

    assert_owner "$(id -u)" "${APP_DIR}/runtime"
    assert_owner "$(id -u)" "${APP_DIR}/public/assets"
    assert_owner "$(id -u)" "${APP_DIR}/public/uploads"
    assert_owner "$(id -u)" "${APP_DIR}/vendor/autoload.php"
    assert_contains "$output" "fixture yii migrate --interactive=0 (uid $(id -u))"
    assert_missing "${APP_DIR}/web"
}

@test "prepares APP_BASE_DIR as www-data by default: runtime/, assets/ and uploads/ of APP_PUBLIC_DIR, Composer, migrations" {
    share_app
    prepare_public_app

    run -0 run_container --volume "${APP_DIR}:/app:Z" APP_BASE_DIR=/app APP_PUBLIC_DIR=public \
        SKIP_COMPOSER_INSTALL=false YII_RUN_MIGRATIONS=true -- true

    assert_owner 33 "${APP_DIR}/runtime"
    assert_owner 33 "${APP_DIR}/public/assets"
    assert_owner 33 "${APP_DIR}/public/uploads"
    assert_owner 33 "${APP_DIR}/vendor/autoload.php"
    assert_contains "$output" "fixture yii migrate --interactive=0 (uid 33)"
    assert_missing "${APP_DIR}/web"
}

@test "keeps /var/www/app and web/ when APP_BASE_DIR and APP_PUBLIC_DIR are removed from the container environment" {
    only_for_flavors apache

    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    unset APP_BASE_DIR APP_PUBLIC_DIR
    start_app --env APP_BASE_DIR --env APP_PUBLIC_DIR

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_directory "${APP_DIR}/web/assets"
}

@test "keeps /app and public/ when APP_BASE_DIR and APP_PUBLIC_DIR are removed from the container environment" {
    only_for_flavors fpm cli road-runner frankenphp

    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    unset APP_BASE_DIR APP_PUBLIC_DIR
    run -0 run_app --env APP_BASE_DIR --env APP_PUBLIC_DIR -- true

    assert_directory "${APP_DIR}/runtime"
    assert_directory "${APP_DIR}/public/assets"
}

@test "serves APACHE_DOCUMENT_ROOT instead of APP_PUBLIC_DIR when it is set to another directory" {
    only_for_flavors apache

    prepare_public_app

    APP_TARGET=/app start_app APP_BASE_DIR=/app APP_PUBLIC_DIR=missing APACHE_DOCUMENT_ROOT=/app/public

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
}

@test "refuses to start when APP_BASE_DIR is not an absolute path, and names the remedy" {
    run -1 run_app APP_BASE_DIR=app -- true

    assert_contains "$output" "APP_BASE_DIR must be an absolute path"
    assert_contains "$output" "Remedy:"
}

@test "refuses to start when APP_PUBLIC_DIR leads outside APP_BASE_DIR, and names the remedy" {
    local public
    for public in ../outside /var/www/public; do
        run -1 run_app APP_PUBLIC_DIR="$public" -- true

        assert_contains "$output" "APP_PUBLIC_DIR must"
        assert_contains "$output" "Remedy:"
    done
}

@test "serves an application whose paths use dots, underscores, hyphens and a nested public directory" {
    only_for_flavors apache

    prepare_app
    mkdir -p "${APP_DIR}/frontend"
    mv "${APP_DIR}/web" "${APP_DIR}/frontend/web"

    APP_TARGET=/srv/my-app_2.0 start_app APP_BASE_DIR=/srv/my-app_2.0 APP_PUBLIC_DIR=frontend/web

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_directory "${APP_DIR}/frontend/web/assets"
}

@test "refuses to start when APP_BASE_DIR or APP_PUBLIC_DIR has a character other than letters, digits, . _ - and /" {
    local value
    # shellcheck disable=SC2016 # a literal $ is one of the refused characters
    for value in '/srv/app[1]' '/srv/app*' '/srv/app?' "/srv/app'blue" '/srv/my app' '/srv/$app' '/srv/app%x' '/srv/app~'; do
        run -1 run_app APP_BASE_DIR="$value" -- true

        assert_contains "$output" "APP_BASE_DIR must contain only letters, digits, dots, underscores, hyphens and slashes"
    done
    for value in 'public[1]' 'pub*' 'my public'; do
        run -1 run_app APP_PUBLIC_DIR="$value" -- true

        assert_contains "$output" "APP_PUBLIC_DIR must contain only letters, digits, dots, underscores, hyphens and slashes"
    done
}
