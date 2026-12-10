#!/usr/bin/env bats
# Logs on the container's output, and a clean stop.
# docs/configuration.md "Apache and HTTPS" (APACHE_ACCESS_LOG, JSON access logs) and "Health endpoints"; README.md
# "Upgrading from v1" (nothing is logged to files inside the container).

load helpers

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
