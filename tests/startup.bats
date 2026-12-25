#!/usr/bin/env bats
# Startup preparation: directories, Composer, migrations and service waits, before the stack or a command starts.
# docs/configuration.md "Startup sequence", "Service wait", "Composer" and "Yii migrations"; UPGRADE.md "Upgrading
# from v1" (`prod` skips `composer install`, `FAIL_ON_*` flags).

load helpers

@test "creates runtime/ and web/assets/ before it runs a command, and web/uploads/ only through CUSTOM_DIRECTORIES" {
    only_for_flavors apache

    run -0 run_app -- true
    assert_directory "${APP_DIR}/runtime"
    assert_directory "${APP_DIR}/web/assets"
    assert_missing "${APP_DIR}/web/uploads"

    run -0 run_app CUSTOM_DIRECTORIES=/var/www/app/web/uploads -- true
    assert_directory "${APP_DIR}/web/uploads"
}

@test "says in its banner that YII_ENV and YII_DEBUG are not set, and names their values when they are" {
    shopt -s extglob
    run -0 run_container -- true
    assert_contains "${output//$'\e['*([0-9;])m/}" "Environment: not set | Debug: not set"

    run -0 run_container YII_ENV=dev YII_DEBUG=1 -- true
    assert_contains "${output//$'\e['*([0-9;])m/}" "Environment: dev | Debug: 1"
}

@test "dev: runs composer install at startup when vendor/ is missing" {
    only_for_flavors apache fpm road-runner frankenphp rapira
    only_for_variants dev

    run -0 run_app -- true

    assert_file "${APP_DIR}/vendor/autoload.php"
}

@test "prod: skips composer install at startup unless SKIP_COMPOSER_INSTALL is false" {
    only_for_variants prod

    run -0 run_app -- true
    assert_missing "${APP_DIR}/vendor"

    run -0 run_app SKIP_COMPOSER_INSTALL=false -- true
    assert_file "${APP_DIR}/vendor/autoload.php"
}

@test "continues after a failed composer install unless FAIL_ON_COMPOSER_ERROR is true" {
    prepare_app
    echo '{"require": {"yii2-extensions/package-that-does-not-exist": "1.0"}}' >"${APP_DIR}/composer.json"

    run -0 run_app SKIP_COMPOSER_INSTALL=false -- true
    assert_contains "$output" "Composer install failed"

    run -1 run_app SKIP_COMPOSER_INSTALL=false FAIL_ON_COMPOSER_ERROR=true -- true
}

@test "runs no migrations unless YII_RUN_MIGRATIONS is true" {
    run -0 run_app -- true

    assert_not_contains "$output" "fixture yii migrate"
}

@test "runs yii migrate as the container user when YII_RUN_MIGRATIONS is true" {
    run -0 run_app YII_RUN_MIGRATIONS=true -- true

    assert_contains "$output" "fixture yii migrate --interactive=0 (uid $(id -u))"
}

@test "runs yii migrate as www-data in root mode" {
    prepare_app

    run -0 run_container --user root --volume "${APP_DIR}:${APP_TARGET}:ro,Z" SKIP_COMPOSER_INSTALL=true \
        YII_RUN_MIGRATIONS=true -- true

    assert_contains "$output" "fixture yii migrate --interactive=0 (uid 33)"
}

@test "stops when a migration fails, because FAIL_ON_MIGRATION_ERROR defaults to true" {
    run -1 run_app YII_RUN_MIGRATIONS=true FIXTURE_MIGRATION_FAILS=1 -- true

    assert_contains "$output" "Migration failed"
}

@test "waits for a DB_*_HOST service and continues after the timeout unless FAIL_ON_SERVICE_TIMEOUT is true" {
    local -a unreachable=(WAIT_FOR_SERVICES=true DB_MYSQL_HOST=127.0.0.1 DB_MYSQL_PORT=1 SERVICE_WAIT_TIMEOUT=1)

    run -0 run_app "${unreachable[@]}" -- true
    assert_contains "$output" "MYSQL is not reachable; continuing"

    run -1 run_app "${unreachable[@]}" FAIL_ON_SERVICE_TIMEOUT=true -- true
    assert_contains "$output" "MYSQL is not reachable; exiting"
}
