#!/usr/bin/env bats
# Health checks: the Docker HEALTHCHECK, the public endpoint and the loopback-only endpoints.
# docs/stopping.md "Health checks"; docs/apache.md "Health endpoints"; docs/fpm.md "PHP-FPM status".

load helpers

# Every test of this file checks Apache, which only the apache flavor has.
setup() {
    only_for_flavors apache
}

@test "reports healthy to Docker once Apache and PHP-FPM answer" {
    start_app

    wait_for_docker_health healthy
}

@test "reports healthy to Docker within three seconds of answering, because it probes every second while starting" {
    start_app

    assert_less_than "$(milliseconds_until_docker_healthy)" 3000 "Milliseconds from answering to healthy"
}

@test "answers /health with a JSON status document, with or without a trailing slash" {
    start_app

    for path in /health /health/; do
        assert_json "$(http_get "$path")" '.status == "healthy" and has("timestamp") and has("service")
            and has("version") and has("environment") and has("php_version") and has("checks")'
    done
}

@test "reports the PDO, intl and OPcache extensions as loaded in the health document" {
    start_app

    assert_json "$(http_get /health)" '.checks == {"ext_pdo": "ok", "ext_intl": "ok", "ext_opcache": "ok"}'
}

@test "moves the public health endpoint to HEALTHCHECK_PATH" {
    start_app HEALTHCHECK_PATH=/ready

    assert_json "$(http_get /ready)" '.status == "healthy"'
    assert_json "$(http_get /health)" '.fixture == "ok"'
}

@test "refuses to start when HEALTHCHECK_PATH is not an absolute URL path" {
    run -1 run_app HEALTHCHECK_PATH=relative/path -- true

    assert_contains "$output" "HEALTHCHECK_PATH must be an absolute URL path"
}

@test "hands /health to the application when ENABLE_HEALTH_ENDPOINT is false" {
    start_app ENABLE_HEALTH_ENDPOINT=false

    assert_json "$(http_get /health)" '.fixture == "ok"'
}

@test "refuses the internal /__health endpoint to clients outside the container" {
    start_app

    assert_equal 403 "$(http_status /__health)"
    run -0 docker exec "$APP" healthcheck
}

@test "fails the healthcheck while PHP-FPM is stopped and passes it again once PHP-FPM is back" {
    start_app

    docker exec "$APP" supervisorctl stop php-fpm
    run ! docker exec "$APP" healthcheck

    docker exec "$APP" supervisorctl start php-fpm
    run -0 docker exec "$APP" healthcheck
}

@test "serves the PHP-FPM status and ping pages to loopback only when ENABLE_FPM_STATUS is true" {
    start_app ENABLE_FPM_STATUS=true

    assert_equal pong "$(docker exec "$APP" curl --silent http://127.0.0.1/fpm-ping)"
    assert_contains "$(docker exec "$APP" curl --silent http://127.0.0.1/fpm-status)" "pool:"
    assert_equal 403 "$(http_status /fpm-ping)"
}
