#!/usr/bin/env bats
# Users and privileges: who runs the stack, and who owns the files the container creates.
# README.md "Quick start" and "Users and privileges"; docs/configuration.md "Users and privileges".

load helpers

@test "runs the whole stack as www-data by default" {
    only_for_flavors apache

    start_container

    assert_equal "$(lines 'apache2 33' 'php-fpm 33' 'supervisord 33')" "$(stack_users)"
}

@test "runs the whole stack as any --user UID:GID, which needs no account in the image" {
    only_for_flavors apache

    start_container --user "${OTHER_UID}:${OTHER_UID}"

    run -2 docker exec "$APP" getent passwd "$OTHER_UID"
    assert_equal "$(lines "apache2 ${OTHER_UID}" "php-fpm ${OTHER_UID}" "supervisord ${OTHER_UID}")" "$(stack_users)"
}

@test "creates runtime/, web/assets/ and vendor/ owned by the --user in a bind-mounted project" {
    only_for_flavors apache

    start_app SKIP_COMPOSER_INSTALL=false

    assert_owner "$(id -u)" "${APP_DIR}/runtime"
    assert_owner "$(id -u)" "${APP_DIR}/web/assets"
    assert_owner "$(id -u)" "${APP_DIR}/vendor/autoload.php"
}

@test "names the remedy when the --user cannot write the application directory" {
    run -0 run_app --user "${OTHER_UID}:${OTHER_UID}" -- true

    assert_contains "$output" "not writable by uid=${OTHER_UID}"
    assert_contains "$output" "Remedy:"
}

@test "starts as root with --user root and runs the Apache and PHP-FPM workers as www-data" {
    only_for_flavors apache

    start_container --user root

    assert_equal "$(lines 'apache2 0' 'apache2 33' 'php-fpm 0' 'php-fpm 33' 'supervisord 0')" "$(stack_users)"
}

@test "hands runtime/ and web/assets/ to www-data in root mode" {
    only_for_flavors apache

    start_container --user root

    assert_equal www-data "$(docker exec "$APP" stat -c %U /var/www/app/runtime)"
    assert_equal www-data "$(docker exec "$APP" stat -c %U /var/www/app/web/assets)"
}

@test "keeps the generated private key readable by root only in root mode" {
    only_for_flavors apache

    start_container --user root

    run -0 docker exec "$APP" test -s /run/yii2/ssl/key.pem
    run ! docker exec --user www-data "$APP" cat /run/yii2/ssl/key.pem
}

@test "stops with the remedy when a non-root user cannot bind the configured port" {
    only_for_flavors apache

    run -1 run_app --sysctl net.ipv4.ip_unprivileged_port_start=1024

    assert_contains "$output" "Port 80 is privileged here"
    assert_contains "$output" "Remedy: set APACHE_HTTP_PORT"
}

@test "ships without sudo or gosu" {
    run -127 run_in_image sudo --version
    run -127 run_in_image gosu --version
}

@test "keeps everything under /etc/apache2 owned by root" {
    only_for_flavors apache

    run -0 run_in_image find /etc/apache2 ! -user root

    assert_equal "" "$output" "Paths under /etc/apache2 not owned by root"
}
