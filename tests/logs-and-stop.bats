#!/usr/bin/env bats
# Logs on the container's output, and a clean, graceful stop.
# docs/configuration.md "Apache and HTTPS" (APACHE_ACCESS_LOG, JSON access logs), "Health endpoints" and "Stopping";
# README.md "Upgrading from v1" (nothing is logged to files inside the container) and "Stopping".

load helpers

# Every test of this file checks Apache, which only the apache flavor has.
setup() {
    only_for_flavors apache
}

@test "writes every request to standard output as one JSON access log line" {
    start_app
    http_get '/contract/log-marker?step=1' >/dev/null

    local access_line
    access_line="$(wait_for_access_log /contract/log-marker)"

    assert_json "$access_line" '.method == "GET" and .url == "/contract/log-marker" and .query == "?step=1"
        and .status == 200 and (.response_time_us | type == "number") and (.request_id | length > 0)'
}

@test "keeps served health requests out of the access log" {
    start_app
    http_get /health >/dev/null
    docker exec "$APP" healthcheck >/dev/null
    http_get /contract/after-health >/dev/null
    wait_for_access_log /contract/after-health >/dev/null

    assert_not_contains "$(container_stdout)" '"url":"/health"'
    assert_not_contains "$(container_stdout)" '"url":"/__health"'
}

@test "discards the request log of PHP-FPM by default, and writes it to standard error with PHP_FPM_ACCESS_LOG" {
    start_app
    http_get '/site/index?request=fpm-default' >/dev/null
    wait_for_access_log /site/index >/dev/null
    assert_not_contains "$(docker logs "$APP" 2>&1 >/dev/null)" 'request=fpm-default'

    start_app PHP_FPM_ACCESS_LOG=/proc/self/fd/2
    http_get '/site/index?request=fpm-stderr' >/dev/null
    local deadline=$((SECONDS + 10))
    until docker logs "$APP" 2>&1 >/dev/null | grep -qF 'request=fpm-stderr" 200'; do
        if ((SECONDS >= deadline)); then
            printf 'No PHP-FPM request log line on standard error.\n' >&2
            return 1
        fi
        sleep 0.25
    done
}

@test "writes no log files inside the container, even as root" {
    # Root mode is the one where Apache could write to /var/log/apache2
    start_container --user root
    http_get /contract/log-marker >/dev/null
    wait_for_access_log /contract/log-marker >/dev/null

    run -0 docker exec "$APP" find /var/log/apache2 -type f -size +0c

    assert_equal "" "$output" "Non-empty files under /var/log/apache2"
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
        start_container ${user:+--user "$user"} --volume "${APP_DIR}:/var/www/app:ro,Z" SKIP_COMPOSER_INSTALL=true

        stop_during_slow_request 3

        assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
        assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}"
        assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took as ${user:-www-data}"
    done
}

@test "stops within the grace period when a request outlasts APACHE_GRACEFUL_SHUTDOWN_TIMEOUT" {
    prepare_app
    start_container --volume "${APP_DIR}:/var/www/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    # Ten seconds of computing: longer than the four seconds Apache waits, and not cut short by a signal
    stop_during_slow_request 10 busy

    assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop"
    assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took"
}

@test "lets a running request finish when PHP-FPM alone is stopped while Apache serves" {
    start_app

    start_slow_request 3 busy
    docker exec "$APP" supervisorctl stop php-fpm >/dev/null
    finish_slow_request

    assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
}

@test "declares SIGTERM, on which supervisord stops Apache and PHP-FPM gracefully, as its stop signal" {
    assert_equal SIGTERM "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
}
