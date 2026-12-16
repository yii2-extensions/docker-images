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

# Writes a global setting with Composer and, in dev, with npm, then prints where each keeps its files and the private
# home of the calling user under /run/yii2/home, if it has one
# shellcheck disable=SC2016 # expanded inside the container
HOME_REPORT='composer config --global github-oauth.github.com contract-token
    printf "composer %s %s\n" "$(composer config --global home)" "$(composer config --global github-oauth.github.com)"
    if command -v npm >/dev/null; then
        npm config set fund false
        printf "npm %s %s\n" "$(npm config get cache)" "$(npm config get fund)"
    fi
    stat -c "home %u %a" "/run/yii2/home/$(id -u)" 2>/dev/null || echo "home none"'

# Usage: assert_homes <output of HOME_REPORT> <Composer home> <npm cache> <private home line>
assert_homes() {
    assert_contains "$1" "composer $2 contract-token"
    if [[ "$IMAGE_VARIANT" == dev ]]; then
        assert_contains "$1" "npm $3 false"
    fi
    assert_contains "$1" "$4"
}

@test "gives composer and npm a private home for a --user UID, through the entrypoint and in docker exec" {
    local other=$((OTHER_UID + 1))

    run -0 run_container --user "${OTHER_UID}:${OTHER_UID}" -- bash -c "$HOME_REPORT"
    assert_homes "$output" "/run/yii2/home/${OTHER_UID}/.composer" "/run/yii2/home/${OTHER_UID}/.npm" "home ${OTHER_UID} 700"

    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "${OTHER_UID}:${OTHER_UID}" "$IMAGE" sleep 120 >/dev/null
    run -0 docker exec "$CONTAINER" bash -c "$HOME_REPORT"
    assert_homes "$output" "/run/yii2/home/${OTHER_UID}/.composer" "/run/yii2/home/${OTHER_UID}/.npm" "home ${OTHER_UID} 700"

    # A directory another user created in its place is refused
    docker exec "$CONTAINER" mkdir -m 0777 "/run/yii2/home/${other}"
    run -1 docker exec --user "$other" "$CONTAINER" composer --version
    assert_equal "composer: /run/yii2/home/${other} belongs to another user" "$output"
}

@test "keeps the Composer home of www-data, the default user, and gives its npm a private home" {
    run -0 run_container -- bash -c "$HOME_REPORT"

    assert_homes "$output" /var/www/.composer /run/yii2/home/33/.npm "home 33 700"
}

@test "keeps root's own homes in root mode, and gives www-data a private home for the Composer install at startup" {
    share_app

    run -0 run_container --user root --volume "${APP_DIR}:${APP_TARGET}:Z" SKIP_COMPOSER_INSTALL=false -- \
        bash -c "${HOME_REPORT}"$'\n''stat -c "www-data %u %a" /run/yii2/home/33'

    assert_homes "$output" /var/www/.composer /root/.npm "home none"
    assert_contains "$output" "www-data 33 700"
    assert_owner 33 "${APP_DIR}/vendor/autoload.php"
}
