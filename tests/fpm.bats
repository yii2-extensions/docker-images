#!/usr/bin/env bats
# shellcheck disable=SC2016 # hook and PHP code in single quotes, expanded inside the container
# The fpm flavor: PHP-FPM alone, answering FastCGI on port 9000 to a web server in another container.
# README.md "Flavors", "Quick start" (PHP-FPM behind nginx), "Health checks" and "Stopping"; docs/configuration.md
# "PHP-FPM status", "Stopping" and "Users and privileges".
#
# The start helpers put an nginx container with tests/fpm/nginx.conf in front of the image, on a network of the test:
# it serves the public directory of the mounted application and passes the entry script to PHP-FPM, as the nginx layer
# of yii2-framework/starter-runtime does. tests/fpm/fastcgi.php asks PHP-FPM for pages that nginx does not route.

load helpers

# Every test of this file checks the FastCGI side of PHP-FPM, which only the fpm flavor serves.
setup() {
    only_for_flavors fpm
}

# Usage: fastcgi_get <path>
# Sends one FastCGI request for the path to PHP-FPM in APP from another container of the image on the test network,
# as the web server does, and prints the answer (headers, an empty line, the body).
fastcgi_get() {
    new_container
    docker run --rm --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --network "$NETWORK" --volume "${BATS_TEST_DIRNAME}/fpm/fastcgi.php:/tmp/fastcgi.php:ro,z" \
        --entrypoint php "$IMAGE" -n /tmp/fastcgi.php "${APP}:9000" "$1" 2>&1
}

@test "serves the application from /app/public to a web server in another container, through FastCGI on port 9000" {
    start_app

    assert_json "$(http_get /site/index?page=1)" '.fixture == "ok" and .uri == "/site/index?page=1"
        and .method == "GET" and .uid == '"$(id -u)"
    assert_equal "9000/tcp" "$(docker image inspect --format '{{range $port, $_ := .Config.ExposedPorts}}{{$port}}{{end}}' "$IMAGE")"
}

@test "passes YII_ENV and YII_DEBUG of the container to PHP" {
    start_app YII_ENV=dev YII_DEBUG=1

    assert_json "$(http_get /site/index)" '.env.YII_ENV == "dev" and .env.YII_DEBUG == "1"'
}

@test "reports healthy to Docker once PHP-FPM answers its ping page over FastCGI" {
    start_app

    wait_for_docker_health healthy
    run -0 docker exec "$APP" healthcheck
}

@test "reports healthy to Docker within three seconds of answering, because it probes every second while starting" {
    # Measured from PHP-FPM's first answer, before a web tier could take time to start
    START_WEB_TIER=false start_app

    assert_less_than "$(milliseconds_until_docker_healthy)" 3000 "Milliseconds from answering to healthy"
}

@test "fails the healthcheck, and says why, when PHP-FPM does not run" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" sleep 60 >/dev/null

    run -1 docker exec "$CONTAINER" healthcheck

    assert_contains "$output" "PHP-FPM does not accept connections on tcp://127.0.0.1:9000"
}

@test "answers the ping page to FastCGI clients, and the status page only when ENABLE_FPM_STATUS is true" {
    start_container

    assert_contains "$(fastcgi_get /fpm-ping)" "pong"
    assert_not_contains "$(fastcgi_get /fpm-status)" "pool:"

    start_container ENABLE_FPM_STATUS=true

    assert_contains "$(fastcgi_get /fpm-status)" "pool:"
}

@test "refuses to start when PHP_FPM_PING_PATH is empty or not an absolute URL path, and names the remedy" {
    local value
    for value in "" relative '/fpm ping'; do
        run -1 run_app PHP_FPM_PING_PATH="$value"

        assert_contains "$output" "PHP_FPM_PING_PATH must be an absolute URL path"
        assert_contains "$output" "Remedy:"
    done
}

@test "accepts a PHP_FPM_PING_PATH of up to 1024 characters for the health check, and refuses a longer one" {
    local longest
    longest="/$(printf 'a%.0s' {1..1023})"

    START_WEB_TIER=false start_container PHP_FPM_PING_PATH="$longest"
    run -0 docker exec "$APP" healthcheck

    run -1 run_app PHP_FPM_PING_PATH="${longest}a"
    assert_contains "$output" "PHP_FPM_PING_PATH must be at most 1024 characters long (got 1025)"
    assert_contains "$output" "Remedy:"
}

@test "runs PHP-FPM as www-data by default, and as any --user UID:GID, which needs no account in the image" {
    start_container
    assert_equal "php-fpm 33" "$(stack_users)"

    start_container --user "${OTHER_UID}:${OTHER_UID}"
    run -2 docker exec "$APP" getent passwd "$OTHER_UID"
    assert_equal "php-fpm ${OTHER_UID}" "$(stack_users)"
}

@test "starts as root with --user root and runs the PHP-FPM workers as www-data" {
    start_container --user root

    assert_equal "$(lines 'php-fpm 0' 'php-fpm 33')" "$(stack_users)"
}

@test "creates runtime/, public/assets/, public/uploads/ and vendor/ owned by the --user in a project bind-mounted at /app" {
    start_app SKIP_COMPOSER_INSTALL=false

    assert_owner "$(id -u)" "${APP_DIR}/runtime"
    assert_owner "$(id -u)" "${APP_DIR}/public/assets"
    assert_owner "$(id -u)" "${APP_DIR}/public/uploads"
    assert_owner "$(id -u)" "${APP_DIR}/vendor/autoload.php"
}

@test "hands runtime/ and public/assets/ to www-data in root mode" {
    start_container --user root

    assert_equal www-data "$(docker exec "$APP" stat -c %U /app/runtime)"
    assert_equal www-data "$(docker exec "$APP" stat -c %U /app/public/assets)"
}

@test "serves an application moved with APP_BASE_DIR and a nested APP_PUBLIC_DIR, and prepares it there" {
    prepare_app
    mkdir -p "${APP_DIR}/frontend"
    mv "${APP_DIR}/public" "${APP_DIR}/frontend/web"

    APP_TARGET=/srv/my-app_2.0 start_app APP_BASE_DIR=/srv/my-app_2.0 APP_PUBLIC_DIR=frontend/web -w /srv/my-app_2.0

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_directory "${APP_DIR}/runtime"
    assert_directory "${APP_DIR}/frontend/web/assets"
    assert_missing "${APP_DIR}/public"
}

@test "writes the request log of PHP-FPM to standard error, without the health check's requests" {
    start_app
    http_get '/site/index?request=marker-1' >/dev/null
    docker exec "$APP" healthcheck

    local deadline=$((SECONDS + 10))
    until docker logs "$APP" 2>&1 >/dev/null | grep -qF '"GET /index.php?request=marker-1" 200'; do
        if ((SECONDS >= deadline)); then
            printf 'No request log line on standard error.\n' >&2
            return 1
        fi
        sleep 0.25
    done

    assert_not_contains "$(docker logs "$APP" 2>&1)" '"GET /fpm-ping"'
    run -0 docker exec "$APP" find /usr/local/var/log -type f -size +0c
    assert_equal "" "$output" "Non-empty log files in the container"
}

@test "writes the PHP errors of web requests to standard error" {
    known_failure "PHP_ERROR_REPORTING reaches the pool as the text 'E_ALL & ~E_DEPRECATED', which PHP-FPM reads as 0, so web requests report no error (the apache flavor too)"

    start_app
    http_get '/site/index?warn=marker-1' >/dev/null

    local deadline=$((SECONDS + 10))
    until docker logs "$APP" 2>&1 >/dev/null | grep -q 'fixture warning marker-1'; do
        if ((SECONDS >= deadline)); then
            printf 'No PHP warning on standard error.\n' >&2
            return 1
        fi
        sleep 0.25
    done
}

@test "runs the startup hooks of /etc/entrypoint.d without arguments before PHP-FPM starts" {
    local hooks="${BATS_TEST_TMPDIR}/hooks"
    mkdir -p "$hooks"
    printf '%s\n' 'echo "hook arguments: [$*] fpm running: $(cat /proc/[0-9]*/comm 2>/dev/null | grep -c php-fpm)" >/tmp/hooks.log' \
        >"${hooks}/10-record.sh"
    chmod -R a+rX "$hooks"

    start_container --volume "${hooks}:/etc/entrypoint.d:ro,Z"

    assert_equal "hook arguments: [] fpm running: 0" "$(docker exec "$APP" cat /tmp/hooks.log)"
}

@test "declares SIGQUIT, on which PHP-FPM lets the requests in flight finish, as its stop signal" {
    assert_equal SIGQUIT "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
}

@test "stops cleanly within the 10-second grace period of docker stop" {
    start_app

    local started=$SECONDS
    docker stop "$APP" >/dev/null
    local took=$((SECONDS - started))

    assert_equal 0 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code after docker stop"
    assert_less_than "$took" 10 "Seconds docker stop took"
}

@test "lets a request in flight finish before it stops, within the grace period, in each privilege mode" {
    prepare_app

    # The image's own user www-data (no --user), any user id, and root
    local user
    for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
        WEB_APP_MOUNT="${APP_DIR}:/app" start_container ${user:+--user "$user"} --volume "${APP_DIR}:/app:ro,z" \
            SKIP_COMPOSER_INSTALL=true

        # Three seconds of computing, which SIGQUIT cannot cut short as it ends sleep()
        stop_during_slow_request 3 busy

        assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
        assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}"
        assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took as ${user:-www-data}"
    done
}

@test "stops within the grace period when a request outlasts PHP_FPM_PROCESS_CONTROL_TIMEOUT" {
    prepare_app
    WEB_APP_MOUNT="${APP_DIR}:/app" start_container --volume "${APP_DIR}:/app:ro,z" SKIP_COMPOSER_INSTALL=true

    # Ten seconds of computing: longer than the five seconds PHP-FPM waits, and not cut short by a signal
    stop_during_slow_request 10 busy

    assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop"
    assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took"
}

@test "refuses to start when PHP_FPM_PROCESS_CONTROL_TIMEOUT is not a number of seconds, and names the remedy" {
    run -1 run_app PHP_FPM_PROCESS_CONTROL_TIMEOUT=5x

    assert_contains "$output" "PHP_FPM_PROCESS_CONTROL_TIMEOUT must be a number of seconds"
    assert_contains "$output" "Remedy:"
}
