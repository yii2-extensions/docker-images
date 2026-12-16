#!/usr/bin/env bats
# shellcheck disable=SC2016 # Caddyfile, hook and PHP code in single quotes, expanded inside the container
# The frankenphp flavor: FrankenPHP serving HTTP on port 8080, in classic or worker mode.
# README.md "Flavors", "Quick start" (FrankenPHP), "Health checks" and "Stopping"; docs/configuration.md "FrankenPHP",
# "Stopping" and "Users and privileges".
#
# The application is the fixture: its public/index.php as it is in the classic mode, and tests/frankenphp/worker.php
# as public/index.php in the worker mode, with the fixture's front controller moved to public/fixture.php. Both get
# tests/frankenphp/slow.php as public/slow.php, whose slow requests may outlast the grace period of docker stop.

load helpers

# Every test of this file checks the HTTP contract of FrankenPHP, which only the frankenphp flavor serves.
setup() {
    only_for_flavors frankenphp
}

# Usage: make_app <directory> <classic | worker>
# Copies the fixture into the directory, readable by every user, with the slow request of tests/frankenphp/slow.php,
# and for the worker mode the FrankenPHP worker as public/index.php.
make_app() {
    cp -R "$FIXTURE_DIR" "$1"
    mv "$1/web" "$1/public"
    cp "${BATS_TEST_DIRNAME}/frankenphp/slow.php" "$1/public/slow.php"
    if [[ "$2" == worker ]]; then
        mv "$1/public/index.php" "$1/public/fixture.php"
        cp "${BATS_TEST_DIRNAME}/frankenphp/worker.php" "$1/public/index.php"
    fi
    chmod -R a+rX "$1"
}

# Usage: prepare_long_app
# Copies the fixture like prepare_app, with the slow request of tests/frankenphp/slow.php.
prepare_long_app() {
    if [[ ! -d "$APP_DIR" ]]; then
        make_app "$APP_DIR" classic
    fi
}

# Usage: prepare_worker_app
# Copies the fixture like prepare_long_app, with the FrankenPHP worker as public/index.php.
prepare_worker_app() {
    if [[ ! -d "$APP_DIR" ]]; then
        make_app "$APP_DIR" worker
    fi
}

# Usage: start_worker_app [NAME=value | docker run option]...
# Starts the image like start_app in the worker mode, with the worker application, and waits until it is healthy.
start_worker_app() {
    prepare_worker_app
    start_app FRANKENPHP_MODE=worker "$@"
}

# Usage: write_app_caddyfile <Caddyfile> [file name]
# Writes the application's own Caddyfile (or the named file), readable by every user.
write_app_caddyfile() {
    prepare_app
    mkdir -p "$(dirname "${APP_DIR}/${2:-Caddyfile}")"
    printf '%s\n' "$1" >"${APP_DIR}/${2:-Caddyfile}"
    chmod -R a+rX "$APP_DIR"
}

# The application's Caddyfile that docs/configuration.md recommends, shortened to what the tests need: every value the
# image depends on read from its variables, and a header that tells which file FrankenPHP read.
recommended_caddyfile() {
    printf '%s\n' \
        '(frankenphp-mode-classic) {' \
        '}' \
        '(frankenphp-mode-worker) {' \
        '	worker {' \
        '		file {$APP_BASE_DIR}/{$APP_PUBLIC_DIR}/index.php' \
        '		num {$FRANKENPHP_WORKER_COUNT}' \
        '	}' \
        '}' \
        '{' \
        '	admin {$FRANKENPHP_ADMIN_ADDRESS}' \
        '	auto_https off' \
        '	frankenphp {' \
        '		max_requests {$FRANKENPHP_MAX_REQUESTS}' \
        '		import frankenphp-mode-{$FRANKENPHP_MODE}' \
        '	}' \
        '}' \
        'http://:{$FRANKENPHP_HTTP_PORT} {' \
        '	root * {$APP_BASE_DIR}/{$APP_PUBLIC_DIR}' \
        "	header X-Fixture-Caddyfile $1" \
        '	@health {' \
        '		path {$HEALTHCHECK_PATH}' \
        '		remote_ip 127.0.0.1 ::1' \
        '	}' \
        '	respond @health "OK" 200' \
        '	php_server {' \
        '		try_files {path} index.php' \
        '	}' \
        '}'
}

# Prints "<program> <uid>" for tini, yii2-frankenphp and FrankenPHP in APP, one line per distinct pair, sorted.
# Processes that Docker starts for the healthcheck or `docker exec` are left out.
server_users() {
    docker top "$APP" -o pid,uid,comm | awk 'NR > 1 && $3 ~ /^(tini|yii2-frankenphp|frankenphp)$/ { print $3, $2 }' |
        sort -u
}

# Prints what APP wrote to standard error.
container_stderr() {
    { docker logs "$APP" >/dev/null; } 2>&1
}

# Usage: wait_for_stderr <text>
# Waits up to 10 seconds until APP wrote the text to standard error.
wait_for_stderr() {
    local deadline=$((SECONDS + 10))
    until container_stderr | grep -qF -- "$1"; do
        if ((SECONDS >= deadline)); then
            printf 'Not on standard error within 10 seconds: %s\n' "$1" >&2
            return 1
        fi
        sleep 0.25
    done
}

# Usage: start_serving_on <port> [NAME=value | docker run option]...
# Starts the image like start_app, as the host user with the application mounted at /app, without waiting for its
# health check: publishes the container port on loopback, sets APP and HTTP_URL, and waits up to 30 seconds until the
# application answers there.
# shellcheck disable=SC2034 # the tests read the variables it sets
start_serving_on() {
    local port="$1" deadline=$((SECONDS + 30))
    shift
    docker_options "$@"
    new_container
    APP="$CONTAINER"
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" --publish "127.0.0.1::${port}" "${DOCKER_OPTIONS[@]}" \
        "$IMAGE" >/dev/null
    HTTP_URL="http://$(docker port "$APP" "${port}/tcp" | head -n 1)"
    HTTPS_URL=""
    until [[ "$(http_status /site/index)" == 200 ]]; do
        if ((SECONDS >= deadline)); then
            printf 'Nothing answered on port %s within 30 seconds.\n' "$port" >&2
            return 1
        fi
        sleep 0.25
    done
}

# Usage: start_without_waiting [NAME=value | docker run option]...
# Starts the image like start_app, as the host user with the application mounted at /app and port 8080 published on
# loopback, and returns at once; sets APP and HTTP_URL.
# shellcheck disable=SC2034 # the tests read the variables it sets
start_without_waiting() {
    docker_options "$@"
    new_container
    APP="$CONTAINER"
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" --publish 127.0.0.1::8080 "${DOCKER_OPTIONS[@]}" \
        "$IMAGE" >/dev/null
    HTTP_URL="http://$(docker port "$APP" 8080/tcp | head -n 1)"
    HTTPS_URL=""
}

# Usage: worker_header <path>
# Prints the X-Fixture-Worker header of an answer: the id the worker chose at boot and the requests it has served.
worker_header() {
    header_values X-Fixture-Worker "$(http_headers "$1")"
}

# Usage: stop_during_slow_request_timed <seconds> [busy]
# Like stop_during_slow_request, and sets EXIT_MILLISECONDS: how long after docker stop began the container exited, by
# its own record. docker stop itself may return seconds later on a loaded host (19 s measured for an exit at 3 s).
# shellcheck disable=SC2034 # the tests read the variables it sets
stop_during_slow_request_timed() {
    local started finished
    start_slow_request "$@"
    started="$(date +%s%N)"
    docker stop "$APP" >/dev/null
    finish_slow_request
    STOP_EXIT_CODE="$(docker inspect --format '{{.State.ExitCode}}' "$APP")"
    finished="$(date -d "$(docker inspect --format '{{.State.FinishedAt}}' "$APP")" +%s%N)"
    EXIT_MILLISECONDS=$(((finished - started) / 1000000))
}

# Usage: listening <port>
# Prints open or closed: whether something accepts connections on the port of the loopback address inside APP.
listening() {
    docker exec "$APP" bash -c "(exec 3<>/dev/tcp/127.0.0.1/$1) 2>/dev/null && echo open || echo closed"
}

#------------------------------------------------------------------------------
# Serving
#------------------------------------------------------------------------------

@test "serves the application from /app on port 8080 in the classic mode by default, as the --user" {
    start_app

    assert_json "$(http_get /site/index?page=1)" '.fixture == "ok" and .uri == "/site/index?page=1"
        and .method == "GET" and .uid == '"$(id -u)"
    assert_equal "8080/tcp" \
        "$(docker image inspect --format '{{range $port, $_ := .Config.ExposedPorts}}{{$port}}{{end}}' "$IMAGE")"
    assert_contains "$(container_stderr)" "Mode: classic (FRANKENPHP_MODE), every request runs /app/public/index.php"
}

@test "passes YII_ENV and YII_DEBUG of the container to PHP" {
    start_app YII_ENV=dev YII_DEBUG=1

    assert_json "$(http_get /site/index)" '.env.YII_ENV == "dev" and .env.YII_DEBUG == "1"'
}

@test "serves the files of public/ itself and every other path through the entry script, with path info" {
    prepare_app
    printf 'body { color: red; }\n' >"${APP_DIR}/public/site.css"
    chmod a+r "${APP_DIR}/public/site.css"

    start_app

    assert_equal 'body { color: red; }' "$(http_get /site.css)"
    assert_json "$(http_get /site/about)" '.uri == "/site/about" and .script_name == "/index.php" and .path_info == ""'
    assert_json "$(http_get /index.php/site/about)" '.path_info == "/site/about" and .script_name == "/index.php"'
}

@test "refuses hidden files and every PHP file but the entry script, and serves /.well-known/" {
    prepare_app
    mkdir -p "${APP_DIR}/public/.git" "${APP_DIR}/public/.well-known" "${APP_DIR}/public/uploads"
    printf 'secret\n' >"${APP_DIR}/public/.git/config"
    printf 'token\n' >"${APP_DIR}/public/.well-known/acme"
    printf '<?php echo "uploaded";\n' >"${APP_DIR}/public/uploads/shell.php"
    chmod -R a+rX "$APP_DIR"

    start_app

    assert_equal 403 "$(http_status /.htaccess)" "/.htaccess"
    assert_equal 403 "$(http_status /.git/config)" "/.git/config"
    assert_equal token "$(http_get /.well-known/acme)"
    assert_equal 403 "$(http_status /responses.php)" "/responses.php"
    assert_equal 403 "$(http_status /uploads/shell.php)" "/uploads/shell.php"
    assert_equal 403 "$(http_status /index.php/../uploads/shell.php)" "/index.php/../uploads/shell.php"
    assert_equal 403 "$(http_status /responses.php/site/about)" "/responses.php/site/about"
}

@test "sends the default security headers, no Server or X-Powered-By header, and compresses what clients accept" {
    prepare_app
    head -c 4096 /dev/zero | tr '\0' 'a' >"${APP_DIR}/public/large.css"
    chmod a+r "${APP_DIR}/public/large.css"

    start_app

    local headers
    headers="$(http_headers /site/index)"
    assert_equal nosniff "$(header_values X-Content-Type-Options "$headers")"
    assert_equal SAMEORIGIN "$(header_values X-Frame-Options "$headers")"
    assert_equal strict-origin-when-cross-origin "$(header_values Referrer-Policy "$headers")"
    assert_equal "" "$(header_values Server "$headers")" "Server header"
    assert_equal "" "$(header_values X-Powered-By "$headers")" "X-Powered-By header"

    assert_equal gzip "$(header_values Content-Encoding "$(http_headers /large.css --header 'Accept-Encoding: gzip')")"
    assert_equal br "$(header_values Content-Encoding "$(http_headers /large.css --header 'Accept-Encoding: br')")"
}

@test "serves HTTP/2 without TLS to a client that asks for it with prior knowledge" {
    start_app

    assert_equal 2 "$(curl --silent --output /dev/null --write-out '%{http_version}' --http2-prior-knowledge \
        --max-time 10 "${HTTP_URL}/site/index")"
}

@test "serves on the port FRANKENPHP_HTTP_PORT names" {
    start_app FRANKENPHP_HTTP_PORT=8181

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal closed "$(listening 8080)" "Port 8080"
}

#------------------------------------------------------------------------------
# Worker mode
#------------------------------------------------------------------------------

@test "worker mode: boots the entry script once per worker and serves request after request with it" {
    start_worker_app FRANKENPHP_WORKER_COUNT=1

    local first second
    first="$(worker_header /site/index)"
    second="$(worker_header /site/index)"

    assert_equal "${first% *}" "${second% *}" "Boot id of the worker"
    assert_equal $((${first#* } + 1)) "${second#* }" "Requests the worker has served"
    assert_json "$(http_get /site/index?page=2)" '.fixture == "ok" and .uri == "/site/index?page=2"'
    assert_contains "$(container_stderr)" "Mode: worker (FRANKENPHP_MODE), 1 workers (FRANKENPHP_WORKER_COUNT)"
}

@test "worker mode, dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to the workers" {
    only_with_xdebug
    start_worker_app FRANKENPHP_WORKER_COUNT=1 PHP_XDEBUG_START_WITH_REQUEST=trigger PHP_XDEBUG_CONNECT_TIMEOUT_MS=50

    assert_json "$(http_get /site/index)" '.ini["xdebug.start_with_request"] == "trigger"
        and .ini["xdebug.connect_timeout_ms"] == "50"'
}

@test "worker mode: starts twice as many workers as CPUs unless FRANKENPHP_WORKER_COUNT says otherwise" {
    prepare_worker_app
    local cpus
    cpus="$(docker run --rm --pull never --entrypoint nproc "$IMAGE")"

    run -0 run_app FRANKENPHP_MODE=worker -- true

    assert_contains "$output" "Mode: worker (FRANKENPHP_MODE), $((cpus * 2)) workers (FRANKENPHP_WORKER_COUNT)"
}

@test "worker mode: answers a request that arrives while the workers boot, once they have booted" {
    prepare_worker_app
    start_without_waiting FRANKENPHP_MODE=worker FRANKENPHP_WORKER_COUNT=1 FIXTURE_WORKER_BOOT_SECONDS=4
    wait_for_stderr "FrankenPHP configured"

    # Caddy may listen before the workers have booted: such a request waits for a worker. Before Caddy listens, Docker's
    # port proxy accepts the connection and resets it, so every error is retried.
    local deadline=$((SECONDS + 20)) body
    until body="$(http_get /site/index 2>/dev/null)"; do
        if ((SECONDS >= deadline)); then
            printf 'No answer within 20 seconds.\n' >&2
            return 1
        fi
        sleep 0.1
    done
    assert_json "$body" '.fixture == "ok"'
    wait_until_ready
}

@test "worker mode: stops, and says why, when the workers cannot boot" {
    prepare_worker_app

    run -1 run_app FRANKENPHP_MODE=worker FRANKENPHP_WORKER_COUNT=1 FIXTURE_WORKER_FAILS=1

    assert_contains "$output" "fixture worker fails at boot"
}

@test "worker mode: refuses to start without the entry script, and names the remedy" {
    prepare_app
    rm "${APP_DIR}/public/index.php"

    run -1 run_app FRANKENPHP_MODE=worker

    assert_contains "$output" "FRANKENPHP_MODE=worker needs the entry script /app/public/index.php"
    assert_contains "$output" "Remedy:"
}

@test "worker mode: restarts the workers through the admin API on the Unix socket FRANKENPHP_ADMIN_ADDRESS names" {
    start_worker_app FRANKENPHP_WORKER_COUNT=1 FRANKENPHP_ADMIN_ADDRESS=unix//tmp/frankenphp-admin.sock

    local before after
    http_get /site/index >/dev/null
    before="$(worker_header /site/index)"
    run -0 docker exec "$APP" curl --silent --fail --max-time 10 --unix-socket /tmp/frankenphp-admin.sock \
        --request POST http://localhost/frankenphp/workers/restart
    wait_until_ready
    after="$(worker_header /site/index)"

    assert_equal 2 "${before#* }" "Requests the worker had served"
    assert_equal 1 "${after#* }" "Requests the restarted worker has served"
    assert_not_contains "${after% *}" "${before% *}"
}

@test "worker mode: restarts a worker after FRANKENPHP_MAX_REQUESTS requests" {
    start_worker_app FRANKENPHP_WORKER_COUNT=1 FRANKENPHP_MAX_REQUESTS=2

    local -a served=()
    local _
    for _ in 1 2 3; do
        served+=("$(worker_header /site/index)")
    done

    assert_equal "1 2 1" "${served[0]#* } ${served[1]#* } ${served[2]#* }" "Requests served by the worker"
}

@test "classic mode: a worker script answers 500, because frankenphp_handle_request() needs the worker mode" {
    prepare_worker_app

    start_app

    assert_equal 500 "$(http_status /site/index)"
}

#------------------------------------------------------------------------------
# Health
#------------------------------------------------------------------------------

@test "reports healthy to Docker, answering HEALTHCHECK_PATH to the container itself, without PHP" {
    start_app

    wait_for_docker_health healthy
    run -0 docker exec "$APP" healthcheck
    # From outside the container the path is a hidden path like any other
    assert_equal 403 "$(http_status /.healthz)"
    assert_equal "" "$(container_stderr | grep -F '"remote_ip":"127.0.0.1"' | grep -F '"uri":"/.healthz"' || true)" \
        "Health checks in the access log"
}

@test "reports healthy to Docker within three seconds of serving, because it probes every second while starting" {
    start_app

    assert_less_than "$(milliseconds_until_docker_healthy)" 3000 "Milliseconds from serving to healthy"
}

@test "answers the HEALTHCHECK_PATH it is given, and passes the path to the application for other clients" {
    start_app HEALTHCHECK_PATH=/ping

    run -0 docker exec "$APP" healthcheck
    assert_json "$(http_get /ping)" '.fixture == "ok" and .uri == "/ping"'
    # A path the Caddyfile refuses, like every PHP file but the entry script
    run -1 docker exec --env HEALTHCHECK_PATH=/missing.php "$APP" healthcheck
    assert_contains "$output" "FrankenPHP answered 403 for /missing.php"
    # A dot segment, which Caddy removes from the request path but not from the path the Caddyfile matches
    run -1 docker exec --env HEALTHCHECK_PATH=/probe/../ping "$APP" healthcheck
    assert_contains "$output" "without a . or .. segment: /probe/../ping"
}

@test "fails the healthcheck, and says why, when FrankenPHP does not run" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" sleep 60 >/dev/null

    run -1 docker exec "$CONTAINER" healthcheck

    assert_contains "$output" "FrankenPHP does not accept connections on 127.0.0.1:8080"
}

#------------------------------------------------------------------------------
# Users and privileges
#------------------------------------------------------------------------------

@test "runs FrankenPHP as www-data by default, and as any --user UID:GID" {
    prepare_app

    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    assert_equal "$(lines 'frankenphp 33' 'tini 33' 'yii2-frankenphp 33')" "$(server_users)"
    assert_json "$(http_get /site/index)" '.uid == 33'

    start_container --user "${OTHER_UID}:${OTHER_UID}" --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    run -2 docker exec "$APP" getent passwd "$OTHER_UID"
    assert_equal "$(lines "frankenphp ${OTHER_UID}" "tini ${OTHER_UID}" "yii2-frankenphp ${OTHER_UID}")" \
        "$(server_users)"
}

@test "starts as root with --user root and runs FrankenPHP as www-data" {
    prepare_app

    start_container --user root --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    assert_equal "$(lines 'frankenphp 33' 'tini 0' 'yii2-frankenphp 33')" "$(server_users)"
    assert_json "$(http_get /site/index)" '.uid == 33'
}

@test "serves read-only as any user, logging no error, without capabilities and with no-new-privileges when not root" {
    prepare_app

    # The image's own user www-data (no --user) and any user id, which need no capability
    local user
    for user in "" "${OTHER_UID}:${OTHER_UID}"; do
        start_container ${user:+--user "$user"} --volume "${APP_DIR}:/app:ro,Z" --read-only --tmpfs /tmp \
            --cap-drop ALL --security-opt no-new-privileges SKIP_COMPOSER_INSTALL=true

        assert_json "$(http_get /site/index)" '.fixture == "ok"'
        assert_equal "" "$(container_stderr | grep -F '"level":"error"' || true)" \
            "Error lines as ${user:-www-data}"
    done

    # Root, which needs its capabilities to hand FrankenPHP to www-data
    start_container --user root --volume "${APP_DIR}:/app:ro,Z" --read-only --tmpfs /tmp SKIP_COMPOSER_INSTALL=true

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .uid == 33'
    assert_equal "" "$(container_stderr | grep -F '"level":"error"' || true)" "Error lines as root"
}

@test "keeps the FrankenPHP binary free of file capabilities" {
    run -0 run_in_image getcap /usr/local/bin/frankenphp

    assert_equal "" "$output"
}

#------------------------------------------------------------------------------
# Configuration
#------------------------------------------------------------------------------

@test "uses the image's Caddyfile without one of the application, and says so" {
    start_app

    assert_contains "$(container_stderr)" "FrankenPHP configuration: /etc/frankenphp/Caddyfile (the image's"
    assert_not_contains "$(container_stderr)" "does not read"
}

@test "uses the application's Caddyfile, which reads the image's variables, and logs which file it uses" {
    write_app_caddyfile "$(recommended_caddyfile application)"

    start_app FRANKENPHP_HTTP_PORT=8181 HEALTHCHECK_PATH=/ready

    assert_equal application "$(header_values X-Fixture-Caddyfile "$(http_headers /site/index)")"
    run -0 docker exec "$APP" healthcheck
    assert_contains "$(container_stderr)" "FrankenPHP configuration: /app/Caddyfile (the application's)"
    assert_not_contains "$(container_stderr)" "does not read"
}

@test "uses an application's Caddyfile as it is: a hardcoded port stays, and the healthcheck says why it fails" {
    write_app_caddyfile "$(recommended_caddyfile hardcoded | sed -e 's/{$FRANKENPHP_HTTP_PORT}/9999/' \
        -e 's/{$HEALTHCHECK_PATH}/\/ready/')"
    start_serving_on 9999

    assert_equal hardcoded "$(header_values X-Fixture-Caddyfile "$(http_headers /site/index)")"
    assert_equal closed "$(listening 8080)" "Port 8080"
    run -1 docker exec "$APP" healthcheck
    assert_contains "$output" 'or the Caddyfile does not serve http://:{$FRANKENPHP_HTTP_PORT}'
    assert_contains "$(container_stderr)" "/app/Caddyfile does not read FRANKENPHP_HTTP_PORT HEALTHCHECK_PATH"
}

@test "uses the Caddyfile FRANKENPHP_CADDYFILE names, and refuses to start when it names no file" {
    write_app_caddyfile "$(recommended_caddyfile custom)" config/frankenphp.caddy

    start_app FRANKENPHP_CADDYFILE=config/frankenphp.caddy

    assert_equal custom "$(header_values X-Fixture-Caddyfile "$(http_headers /site/index)")"
    assert_contains "$(container_stderr)" \
        "FrankenPHP configuration: /app/config/frankenphp.caddy (FRANKENPHP_CADDYFILE)"

    run -1 run_app FRANKENPHP_CADDYFILE=config/missing.caddy
    assert_contains "$output" "FRANKENPHP_CADDYFILE names no readable file: /app/config/missing.caddy"
    assert_contains "$output" "Remedy:"
}

@test "ignores the variables of the upstream image that its Caddyfile does not read, and says what to set instead" {
    start_app SERVER_NAME=localhost SERVER_ROOT=web FRANKENPHP_CONFIG='worker ./public/index.php'

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    local log
    log="$(container_stderr)"
    assert_contains "$log" "SERVER_NAME is set, but /etc/frankenphp/Caddyfile does not read it: it is ignored"
    assert_contains "$log" "SERVER_ROOT is set, but /etc/frankenphp/Caddyfile does not read it"
    assert_contains "$log" "FRANKENPHP_CONFIG is set, but /etc/frankenphp/Caddyfile does not read it"
    assert_contains "$log" "set FRANKENPHP_MODE=worker for the worker mode"
}

@test "keeps the defaults of its variables when they are removed from the container environment" {
    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    local -a names=(FRANKENPHP_HTTP_PORT FRANKENPHP_MODE FRANKENPHP_WORKER_COUNT FRANKENPHP_MAX_REQUESTS
        FRANKENPHP_ADMIN_ADDRESS FRANKENPHP_STOP_TIMEOUT HEALTHCHECK_PATH PHP_MEMORY_LIMIT PHP_DISPLAY_ERRORS
        PHP_ERROR_REPORTING PHP_MAX_EXECUTION_TIME PHP_DISABLE_FUNCTIONS)
    local -a options=()
    local name
    for name in "${names[@]}"; do
        unset "$name"
        options+=(--env "$name")
    done

    start_app "${options[@]}"

    # the HTTP server on port 8080, which the test publishes, and each other default by what it leaves behind
    assert_json "$(http_get /site/index)" '.fixture == "ok" and .ini.memory_limit == "256M"
        and .ini.display_errors == "0" and .ini.error_reporting == (.constants.E_ALL - .constants.E_DEPRECATED)
        and .exec_available == false'
    local log
    log="$(container_stderr)"
    assert_contains "$log" '{$FRANKENPHP_HTTP_PORT} (8080) and {$HEALTHCHECK_PATH} (/.healthz)'
    assert_contains "$log" 'Mode: classic (FRANKENPHP_MODE)'
    assert_contains "$log" 'requests in flight get up to 7 seconds (FRANKENPHP_STOP_TIMEOUT)'
    assert_equal closed "$(listening 2019)" "Admin port 2019"
}

@test "restores the defaults of the image environment, the values its Caddyfile and PHP settings read" {
    # The defaults the entrypoint restores must be those of the image, so the two cannot drift apart
    local environment name expected
    environment="$(docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$IMAGE")"
    for name in FRANKENPHP_HTTP_PORT FRANKENPHP_MODE FRANKENPHP_MAX_REQUESTS FRANKENPHP_ADMIN_ADDRESS \
        FRANKENPHP_STOP_TIMEOUT PHP_MAX_EXECUTION_TIME PHP_MAX_FILE_UPLOADS PHP_MAX_INPUT_TIME PHP_MAX_INPUT_VARS \
        PHP_MEMORY_LIMIT PHP_POST_MAX_SIZE PHP_UPLOAD_MAX_FILESIZE PHP_DISPLAY_ERRORS PHP_EXPOSE PHP_ALLOW_URL_FOPEN \
        PHP_ALLOW_URL_INCLUDE PHP_DATE_TIMEZONE PHP_DISABLE_FUNCTIONS; do
        if ! grep -q "^${name}=" <<<"$environment"; then
            printf 'The image environment does not set %s.\n' "$name" >&2
            return 1
        fi
        expected="$(sed -n "s/^${name}=//p" <<<"$environment")"

        run -0 run_container "${name}=" -- bash -c "printf 'value=[%s]\n' \"\${${name}}\""

        if [[ "$name" == PHP_DISABLE_FUNCTIONS ]]; then
            # empty disables no function, a value of its own; removed, the variable gets the image's default back
            assert_equal "value=[]" "$(grep -E '^value=\[' <<<"$output")" "Empty ${name}"
            unset PHP_DISABLE_FUNCTIONS
            run -0 run_container --env PHP_DISABLE_FUNCTIONS -- bash -c 'printf "value=[%s]\n" "$PHP_DISABLE_FUNCTIONS"'
        fi
        assert_equal "value=[${expected}]" "$(grep -E '^value=\[' <<<"$output")" "Restored ${name}"
    done
}

@test "refuses an invalid port, mode, worker count, restart count, admin address, stop bound or HEALTHCHECK_PATH" {
    prepare_app

    local setting
    for setting in FRANKENPHP_HTTP_PORT=0 FRANKENPHP_HTTP_PORT=70000 FRANKENPHP_HTTP_PORT=:8080 FRANKENPHP_MODE=fast \
        FRANKENPHP_WORKER_COUNT=0 FRANKENPHP_WORKER_COUNT=two FRANKENPHP_MAX_REQUESTS=-1 \
        FRANKENPHP_ADMIN_ADDRESS=0.0.0.0:2019 FRANKENPHP_ADMIN_ADDRESS=localhost:8080 \
        FRANKENPHP_ADMIN_ADDRESS=unix/tmp/admin.sock FRANKENPHP_STOP_TIMEOUT=7s HEALTHCHECK_PATH=health \
        'HEALTHCHECK_PATH=/health?full=1' 'HEALTHCHECK_PATH=/health*' HEALTHCHECK_PATH=/probe/../.healthz \
        HEALTHCHECK_PATH=/./health; do
        run -1 run_app "$setting"

        assert_contains "$output" "${setting%%=*}"
        assert_contains "$output" "Remedy:"
    done
}

@test "keeps Caddy's admin API off by default and serves it on a loopback address FRANKENPHP_ADMIN_ADDRESS names" {
    start_app

    assert_equal closed "$(listening 2019)" "Admin port 2019 by default"

    start_app FRANKENPHP_ADMIN_ADDRESS=localhost:2019

    assert_equal open "$(listening 2019)" "Admin port 2019"
    run -0 docker exec "$APP" curl --silent --fail --max-time 10 http://localhost:2019/config/
}

@test "runs the startup hooks of /etc/entrypoint.d without arguments before FrankenPHP starts" {
    local hooks="${BATS_TEST_TMPDIR}/hooks"
    mkdir -p "$hooks"
    printf '%s\n' 'running="$(cat /proc/[0-9]*/comm 2>/dev/null | grep -c "^frankenphp$")"' \
        'echo "hook arguments: [$*] frankenphp running: ${running}" >/tmp/hooks.log' >"${hooks}/10-record.sh"
    chmod -R a+rX "$hooks"

    start_app --volume "${hooks}:/etc/entrypoint.d:ro,Z"

    assert_equal "hook arguments: [] frankenphp running: 0" "$(docker exec "$APP" cat /tmp/hooks.log)"
}

#------------------------------------------------------------------------------
# PHP
#------------------------------------------------------------------------------

@test "names its FrankenPHP version and upstream image in labels, the version of the frankenphp it ships" {
    local version
    version="$(image_label io.github.yii2-extensions.frankenphp.version)"

    run -0 run_in_image frankenphp version

    assert_contains "$output" "FrankenPHP v${version} PHP ${IMAGE_PHP_VERSION}."
    assert_equal "dunglas/frankenphp:${version}-php${IMAGE_PHP_VERSION}-trixie" \
        "$(image_label org.opencontainers.image.base.name)"
}

@test "runs a thread-safe PHP, and starts with no warning but the one that says the admin API is off" {
    run -0 run_in_image php -r 'echo PHP_ZTS ? "zts" : "nts";'
    assert_equal zts "$output"

    start_app
    assert_equal '"msg":"admin endpoint disabled"' \
        "$(container_stderr | grep -E '"level":"(warn|error)"' | grep -oE '"msg":"[^"]*"' || true)" "Warnings at start"
}

@test "writes the PHP errors of requests to the log as JSON lines, not into the answer" {
    start_app
    local body
    body="$(http_get '/site/index?warn=marker-1')"

    assert_json "$body" '.fixture == "ok"'
    assert_not_contains "$body" "fixture warning"
    wait_for_stderr 'fixture warning marker-1'
    assert_contains "$(container_stderr | grep -F 'fixture warning marker-1')" '"level":"'
}

@test "applies the PHP settings of the requests to FrankenPHP only, and keeps the variant's on the command line" {
    prepare_app
    printf '%s\n' '<?php' 'header("Content-Type: application/json");' \
        'echo json_encode(["max_execution_time" => ini_get("max_execution_time"),' \
        '    "jit" => ini_get("opcache.jit"), "imagick_single_thread" => ini_get("imagick.set_single_thread"),' \
        '    "post_max_size" => ini_get("post_max_size"), "timezone" => ini_get("date.timezone")]);' \
        >"${APP_DIR}/public/index.php"

    start_app PHP_MAX_EXECUTION_TIME=45 PHP_POST_MAX_SIZE=20M PHP_DATE_TIMEZONE=Europe/Madrid

    assert_json "$(http_get /)" '.max_execution_time == "45" and .jit == "disable" and .post_max_size == "20M"
        and .timezone == "Europe/Madrid"'
    run -0 docker exec "$APP" php -r 'echo ini_get("max_execution_time"), " ", ini_get("post_max_size");'
    assert_equal "0 8M" "$output" "Settings of the command line"
}

@test "runs an Imagick operation in a request, with one ImageMagick thread" {
    if ! run_in_image php -r 'exit(extension_loaded("imagick") ? 0 : 1);'; then
        skip "imagick is not part of this build"
    fi
    prepare_app
    printf '%s\n' '<?php' '$image = new Imagick();' '$image->newImage(64, 48, new ImagickPixel("red"));' \
        '$image->blurImage(2, 1);' '$image->resizeImage(32, 24, Imagick::FILTER_LANCZOS, 1);' \
        '$image->setImageFormat("png");' '$copy = new Imagick();' '$copy->readImageBlob($image->getImageBlob());' \
        'echo $copy->getImageWidth(), "x", $copy->getImageHeight(), " ", ini_get("imagick.set_single_thread");' \
        >"${APP_DIR}/public/index.php"

    start_app

    assert_equal "32x24 1" "$(http_get /)"
}

#------------------------------------------------------------------------------
# Stopping
#------------------------------------------------------------------------------

@test "runs FrankenPHP under tini, declares SIGTERM as its stop signal and probes its health every second at start" {
    start_app

    assert_equal tini "$(docker exec "$APP" cat /proc/1/comm)"
    assert_equal SIGTERM "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
    assert_equal "40s 1s" "$(docker image inspect \
        --format '{{.Config.Healthcheck.StartPeriod}} {{.Config.Healthcheck.StartInterval}}' "$IMAGE")"
}

@test "stops cleanly within the 10-second grace period of docker stop" {
    start_app

    local started finished
    started="$(date +%s%N)"
    docker stop "$APP" >/dev/null
    finished="$(date -d "$(docker inspect --format '{{.State.FinishedAt}}' "$APP")" +%s%N)"

    assert_equal 0 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code after docker stop"
    assert_less_than $(((finished - started) / 1000000)) 9000 "Milliseconds until the exit"
}

@test "lets a request in flight finish before it stops, in each privilege mode and in both modes" {
    make_app "${BATS_TEST_TMPDIR}/classic" classic
    make_app "${BATS_TEST_TMPDIR}/worker" worker

    # The image's own user www-data (no --user), any user id, and root; the classic and the worker mode
    local user mode
    for mode in classic worker; do
        for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
            start_container ${user:+--user "$user"} --volume "${BATS_TEST_TMPDIR}/${mode}:/app:ro,Z" \
                FRANKENPHP_MODE="$mode" FRANKENPHP_WORKER_COUNT=2 SKIP_COMPOSER_INSTALL=true

            # Three seconds of computing, which a signal cannot cut short
            stop_during_slow_request_timed 3 busy

            assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
            assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}, ${mode}"
            assert_less_than "$EXIT_MILLISECONDS" 9000 "Milliseconds until the exit as ${user:-www-data}, ${mode}"
        done
    done
}

@test "lets a request that ends just before FRANKENPHP_STOP_TIMEOUT finish, and exits with 0" {
    prepare_long_app
    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    # Five seconds of computing, two less than the seven a stop may take by default
    stop_during_slow_request 5 busy

    assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 5'
    assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop"
}

@test "cuts a request that outlasts FRANKENPHP_STOP_TIMEOUT, says so and exits with 143, in each privilege mode" {
    make_app "${BATS_TEST_TMPDIR}/classic" classic
    make_app "${BATS_TEST_TMPDIR}/worker" worker

    # The image's own user www-data (no --user), any user id, and root; the classic and the worker mode
    local user mode
    for mode in classic worker; do
        for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
            start_container ${user:+--user "$user"} --volume "${BATS_TEST_TMPDIR}/${mode}:/app:ro,Z" \
                FRANKENPHP_MODE="$mode" FRANKENPHP_WORKER_COUNT=2 SKIP_COMPOSER_INSTALL=true

            # Twenty seconds of computing, the worst case: no signal cuts it short, and it outlasts the seven seconds a
            # stop may take by default
            stop_during_slow_request_timed 20 busy

            assert_equal "" "$REQUEST_BODY" "Answer to the cut request as ${user:-www-data}, ${mode}"
            # 52 (no answer) or 56 (connection reset), whichever the port proxy of the host makes of the cut; never 28,
            # the deadline of the client itself
            assert_contains " 52 56 " " ${REQUEST_STATUS} "
            assert_equal 143 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}, ${mode}"
            assert_less_than 6500 "$EXIT_MILLISECONDS" "Milliseconds until the exit as ${user:-www-data}, ${mode}"
            assert_less_than "$EXIT_MILLISECONDS" 9000 "Milliseconds until the exit as ${user:-www-data}, ${mode}"
            assert_contains "$(container_stderr)" \
                "FrankenPHP was still running 7 seconds after the stop signal (FRANKENPHP_STOP_TIMEOUT)"
        done
    done
}

@test "waits for a running request however long it takes with FRANKENPHP_STOP_TIMEOUT=0, until docker stop kills it" {
    prepare_long_app
    start_container --volume "${APP_DIR}:/app:ro,Z" FRANKENPHP_STOP_TIMEOUT=0 SKIP_COMPOSER_INSTALL=true

    # Twenty seconds of computing, longer than the 10-second grace period of docker stop
    stop_during_slow_request 20 busy

    assert_equal "" "$REQUEST_BODY" "Answer to the request the runtime killed"
    # 52 (no answer) or 56 (connection reset), whichever the port proxy of the host makes of the cut; never 28, the
    # deadline of the client itself
    assert_contains " 52 56 " " ${REQUEST_STATUS} "
    assert_equal 137 "$STOP_EXIT_CODE" "Exit code after docker stop"
    assert_contains "$(container_stderr)" "FrankenPHP waits for the requests in flight however long they take"
}

@test "runs a one-off command under tini, without the stop bound of FrankenPHP, so SIGTERM ends it at once" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" php -r 'sleep(60);' >/dev/null

    # The entrypoint prepares the container first, then runs the command under tini
    local deadline=$((SECONDS + 10))
    until [[ "$(docker top "$CONTAINER" -o pid,comm | awk 'NR > 1 { print $2 }' | sort)" == "$(lines php tini)" ]]; do
        if ((SECONDS >= deadline)); then
            printf 'Not running php under tini alone within 10 seconds:\n%s\n' "$(docker top "$CONTAINER")" >&2
            return 1
        fi
        sleep 0.25
    done

    # Timed by the container's own record of its exit, which docker stop may report seconds later on a loaded host
    local started finished
    started="$(date +%s%N)"
    docker stop "$CONTAINER" >/dev/null
    finished="$(date -d "$(docker inspect --format '{{.State.FinishedAt}}' "$CONTAINER")" +%s%N)"

    assert_equal 143 "$(docker inspect --format '{{.State.ExitCode}}' "$CONTAINER")" "Exit code after docker stop"
    assert_less_than $(((finished - started) / 1000000)) 3000 "Milliseconds until the exit"
}
