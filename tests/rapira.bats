#!/usr/bin/env bats
# shellcheck disable=SC2016 # hook and PHP code in single quotes, expanded inside the container
# The rapira flavor: Rapira serving HTTP on port 8080, in classic, worker or dispatcher mode.
# docs/rapira.md; docs/stopping.md "Health checks" and "rapira"; docs/users.md.
#
# The application is the fixture: its public/index.php as it is in the classic mode; in the worker mode
# tests/rapira/worker.php as public/index.php, with the fixture's front controller moved to public/fixture.php; in the
# dispatcher mode tests/rapira/dispatcher.php as public/index.php. All get tests/rapira/slow.php as public/slow.php,
# whose slow requests may outlast the grace period of docker stop. No script needs a Composer package.

load helpers

# Every test of this file checks the HTTP contract of Rapira, which only the rapira flavor serves.
setup() {
    only_for_flavors rapira
}

# Usage: make_app <directory> <classic | worker | dispatcher>
# Copies the fixture into the directory, readable by every user, with slow.php and the entry script of the mode.
make_app() {
    cp -R "$FIXTURE_DIR" "$1"
    mv "$1/web" "$1/public"
    cp "${BATS_TEST_DIRNAME}/rapira/slow.php" "$1/public/slow.php"
    if [[ "$2" != classic ]]; then
        mv "$1/public/index.php" "$1/public/fixture.php"
        cp "${BATS_TEST_DIRNAME}/rapira/$2.php" "$1/public/index.php"
    fi
    chmod -R a+rX "$1"
}

# Usage: prepare_mode_app <classic | worker | dispatcher>
# Copies the fixture like prepare_app, with the entry script of the mode and the slow request of tests/rapira/slow.php.
prepare_mode_app() {
    if [[ ! -d "$APP_DIR" ]]; then
        make_app "$APP_DIR" "$1"
    fi
}

# Usage: start_mode_app <worker | dispatcher> [NAME=value | docker run option]...
# Starts the image like start_app in the mode, with the application of the mode, and waits until it is healthy.
start_mode_app() {
    prepare_mode_app "$1"
    start_app RAPIRA_MODE="$1" "${@:2}"
}

# Usage: write_app_config <TOML> [file name]
# Writes the application's own rapira.toml (or the named file), readable by every user.
write_app_config() {
    prepare_app
    mkdir -p "$(dirname "${APP_DIR}/${2:-rapira.toml}")"
    printf '%s\n' "$1" >"${APP_DIR}/${2:-rapira.toml}"
    chmod -R a+rX "$APP_DIR"
}

# Usage: own_config <port>
# Prints an application's own configuration file, which the entrypoint has no warning for.
own_config() {
    printf '%s\n' '[http]' "listen = \"0.0.0.0:$1\"" '[http.pool]' 'entrypoint = "/app/public/index.php"' \
        'mode = "classic"' '[observability]' 'listen = "127.0.0.1:2114"' '[observability.probes]' \
        '[log.targets]' 'php = "debug"'
}

# Prints "<program> <uid>" for tini, yii2-rapira and Rapira in APP, one line per distinct pair, sorted.
# Processes that Docker starts for the healthcheck or `docker exec` are left out.
server_users() {
    docker top "$APP" -o pid,uid,comm | awk 'NR > 1 && $3 ~ /^(tini|yii2-rapira|rapira)$/ { print $3, $2 }' | sort -u
}

# Usage: start_without_waiting <port> [NAME=value | docker run option]...
# Starts the image like start_app with the container port published on loopback, and returns at once.
# shellcheck disable=SC2034 # the tests read the variables it sets
start_without_waiting() {
    local port="$1"
    docker_options "${@:2}"
    new_container
    APP="$CONTAINER"
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" --publish "127.0.0.1::${port}" "${DOCKER_OPTIONS[@]}" \
        "$IMAGE" >/dev/null
    HTTP_URL="http://$(docker port "$APP" "${port}/tcp" | head -n 1)"
    HTTPS_URL=""
}

# Usage: start_serving_on <port>
# Starts the image like start_without_waiting and waits up to 30 seconds for the application, not the health check.
start_serving_on() {
    local deadline=$((SECONDS + 30))
    start_without_waiting "$1"
    until [[ "$(http_status /site/index)" == 200 ]]; do
        if ((SECONDS >= deadline)); then
            printf 'Nothing answered on port %s within 30 seconds.\n' "$1" >&2
            return 1
        fi
        sleep 0.25
    done
}

# Usage: worker_header <path>
# Prints the X-Fixture-Worker header of an answer: the id the worker chose at boot and the requests it has served.
worker_header() {
    header_values X-Fixture-Worker "$(http_headers "$1")"
}

# Usage: milliseconds_until_exit <container> <start in nanoseconds>
# Prints when the container exited, by its own record: docker stop may return seconds later on a loaded host.
milliseconds_until_exit() {
    local finished
    finished="$(date -d "$(docker inspect --format '{{.State.FinishedAt}}' "$1")" +%s%N)"
    printf '%s\n' "$(((finished - $2) / 1000000))"
}

# Usage: stop_during_slow_request_timed <seconds> [busy]
# Like stop_during_slow_request, and sets EXIT_MILLISECONDS: how long after docker stop began the container exited.
# shellcheck disable=SC2034 # the tests read the variables it sets
stop_during_slow_request_timed() {
    local started
    start_slow_request "$@"
    started="$(date +%s%N)"
    docker stop "$APP" >/dev/null
    finish_slow_request
    STOP_EXIT_CODE="$(docker inspect --format '{{.State.ExitCode}}' "$APP")"
    EXIT_MILLISECONDS="$(milliseconds_until_exit "$APP" "$started")"
}

# Usage: listening <port>
# Prints open or closed: whether something accepts connections on the port of the loopback address inside APP.
listening() {
    docker exec "$APP" bash -c "(exec 3<>/dev/tcp/127.0.0.1/$1) 2>/dev/null && echo open || echo closed"
}

# Usage: post_status <bytes>
# Prints the status code of a POST request whose body has that size.
post_status() {
    head -c "$1" /dev/zero >"${BATS_TEST_TMPDIR}/post-body"
    http_status /site/index --header 'Content-Type: text/plain' --data-binary "@${BATS_TEST_TMPDIR}/post-body"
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
    assert_contains "$(container_stderr)" "Mode: classic (RAPIRA_MODE), every request runs /app/public/index.php"
}

@test "passes YII_ENV and YII_DEBUG of the container to PHP" {
    start_app YII_ENV=dev YII_DEBUG=1

    assert_json "$(http_get /site/index)" '.env.YII_ENV == "dev" and .env.YII_DEBUG == "1"'
}

@test "serves the files of public/ itself and every other path through the entry script" {
    prepare_app
    printf 'body { color: red; }\n' >"${APP_DIR}/public/site.css"
    chmod a+r "${APP_DIR}/public/site.css"

    start_app

    assert_equal 'body { color: red; }' "$(http_get /site.css)"
    assert_json "$(http_get /site/about)" '.uri == "/site/about" and .script_name == "/index.php"'
    assert_json "$(http_get /index.php/site/about)" '.uri == "/index.php/site/about"
        and .script_name == "/index.php"'
}

@test "hands hidden files and every PHP file to the entry script instead of serving or running them" {
    prepare_app
    mkdir -p "${APP_DIR}/public/.git" "${APP_DIR}/public/uploads"
    printf 'secret\n' >"${APP_DIR}/public/.git/config"
    printf '<?php echo "uploaded";\n' >"${APP_DIR}/public/uploads/shell.php"
    chmod -R a+rX "$APP_DIR"

    start_app

    assert_json "$(http_get /.git/config)" '.fixture == "ok" and .uri == "/.git/config"'
    assert_json "$(http_get /uploads/shell.php)" '.fixture == "ok" and .uri == "/uploads/shell.php"'
}

@test "sends no Server or X-Powered-By header, and compresses what clients accept with gzip or zstd" {
    prepare_app
    head -c 4096 /dev/zero | tr '\0' 'a' >"${APP_DIR}/public/large.css"
    chmod a+r "${APP_DIR}/public/large.css"

    start_app

    local headers
    headers="$(http_headers /site/index)"
    assert_equal "" "$(header_values Server "$headers")" "Server header"
    assert_equal "" "$(header_values X-Powered-By "$headers")" "X-Powered-By header"

    assert_equal gzip "$(header_values Content-Encoding "$(http_headers /large.css --header 'Accept-Encoding: gzip')")"
    assert_equal zstd "$(header_values Content-Encoding "$(http_headers /large.css --header 'Accept-Encoding: zstd')")"
}

@test "serves on the port RAPIRA_HTTP_PORT names" {
    start_app RAPIRA_HTTP_PORT=8181

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal closed "$(listening 8080)" "Port 8080"
}

@test "accepts request bodies up to PHP_POST_MAX_SIZE, 50M by default" {
    start_app

    assert_equal 200 "$(post_status 9000000)" "9 MB by default, more than Rapira's own 8 MiB"

    start_app PHP_POST_MAX_SIZE=2M

    assert_equal 200 "$(post_status 1000000)" "1 MB with PHP_POST_MAX_SIZE=2M"
    assert_equal 413 "$(post_status 3000000)" "3 MB with PHP_POST_MAX_SIZE=2M"
}

@test "limits no request body with PHP_POST_MAX_SIZE=0, PHP's value for no limit" {
    prepare_app
    printf '<?php echo $_SERVER["CONTENT_LENGTH"];\n' >"${APP_DIR}/public/index.php"

    start_app PHP_POST_MAX_SIZE=0

    assert_equal 200 "$(post_status 60000000)" "60 MB, more than the default"
}

#------------------------------------------------------------------------------
# Worker and dispatcher mode
#------------------------------------------------------------------------------

@test "worker mode: boots the entry script once per worker and serves request after request with it" {
    start_mode_app worker RAPIRA_WORKER_COUNT=1

    local first second
    first="$(worker_header /site/index)"
    second="$(worker_header /site/index)"

    assert_equal "${first% *}" "${second% *}" "Boot id of the worker"
    assert_equal $((${first#* } + 1)) "${second#* }" "Requests the worker has served"
    assert_json "$(http_get /site/index?page=2)" '.fixture == "ok" and .uri == "/site/index?page=2"'
    assert_contains "$(container_stderr)" "Mode: worker (RAPIRA_MODE)"
}

@test "dispatcher mode: boots the entry script once per worker and serves request after request with it" {
    start_mode_app dispatcher RAPIRA_WORKER_COUNT=1

    local first second
    first="$(worker_header /site/index)"
    second="$(worker_header /site/index)"

    assert_equal "${first% *}" "${second% *}" "Boot id of the worker"
    assert_equal $((${first#* } + 1)) "${second#* }" "Requests the worker has served"
    assert_json "$(http_get /site/index?page=2)" '.fixture == "ok" and .uri == "/site/index?page=2"'
    assert_contains "$(container_stderr)" "Mode: dispatcher (RAPIRA_MODE)"
}

@test "dispatcher mode: accepts uploads up to PHP_UPLOAD_MAX_FILESIZE and PHP_MAX_FILE_UPLOADS" {
    start_mode_app dispatcher PHP_UPLOAD_MAX_FILESIZE=3M PHP_MAX_FILE_UPLOADS=2
    head -c 2500000 /dev/zero >"${BATS_TEST_TMPDIR}/upload"
    head -c 4000000 /dev/zero >"${BATS_TEST_TMPDIR}/large-upload"

    # 2.5 MB is more than Rapira's own 2 MiB
    assert_json "$(http_get /upload --form "a=@${BATS_TEST_TMPDIR}/upload")" \
        '.files == [{name: "upload", size: 2500000}]'
    assert_equal 413 "$(http_status /upload --form "a=@${BATS_TEST_TMPDIR}/large-upload")" "A file of 4 MB"
    assert_equal 413 "$(http_status /upload --form 'a=1;filename=a' --form 'b=2;filename=b' --form 'c=3;filename=c')" \
        "Three files"
}

@test "dispatcher mode: refuses to start with PHP_MAX_FILE_UPLOADS=0, which Rapira has no value for" {
    prepare_mode_app dispatcher

    run -1 run_app RAPIRA_MODE=dispatcher PHP_MAX_FILE_UPLOADS=0

    assert_contains "$output" "PHP_MAX_FILE_UPLOADS must be at least 1 with RAPIRA_MODE=dispatcher"
    assert_contains "$output" "Remedy:"
}

@test "worker mode, dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to the workers" {
    only_with_xdebug
    start_mode_app worker RAPIRA_WORKER_COUNT=1 PHP_XDEBUG_START_WITH_REQUEST=trigger PHP_XDEBUG_CONNECT_TIMEOUT_MS=50

    assert_json "$(http_get /site/index)" '.ini["xdebug.start_with_request"] == "trigger"
        and .ini["xdebug.connect_timeout_ms"] == "50"'
}

@test "runs RAPIRA_WORKER_COUNT workers, one per CPU when it is unset" {
    # Rapira logs one line per worker on SIGUSR1
    start_app RAPIRA_WORKER_COUNT=3
    docker kill --signal USR1 "$APP" >/dev/null
    wait_for_stderr "pool=http workers=3 "

    start_app --cpus 2
    docker kill --signal USR1 "$APP" >/dev/null
    wait_for_stderr "pool=http workers=2 "
}

@test "worker mode: is not healthy while the workers boot, and serves once they have booted" {
    prepare_mode_app worker
    touch "${APP_DIR}/boot-gate"
    start_without_waiting 8080 RAPIRA_MODE=worker RAPIRA_WORKER_COUNT=1 FIXTURE_WORKER_BOOT_GATE=/app/boot-gate
    wait_for_stderr '"message":"listening on 127.0.0.1:2114"'

    run -1 docker exec "$APP" healthcheck
    assert_contains "$output" "Rapira answered 503 for /readyz"

    # The worker boots once the gate is gone
    rm "${APP_DIR}/boot-gate"
    wait_until_ready
    assert_json "$(http_get /site/index)" '.fixture == "ok"'
}

@test "worker mode: stops, and says why, when the workers cannot boot" {
    prepare_mode_app worker

    run -70 run_app RAPIRA_MODE=worker RAPIRA_WORKER_COUNT=1 FIXTURE_WORKER_FAILS=1

    assert_contains "$output" "fixture worker fails at boot"
}

@test "refuses to start without the entry script, and names the remedy" {
    prepare_app
    rm "${APP_DIR}/public/index.php"

    run -1 run_app

    assert_contains "$output" "Rapira needs the entry script /app/public/index.php"
    assert_contains "$output" "Remedy:"
}

@test "worker mode: boots the application of a worker again after RAPIRA_MAX_REQUESTS requests" {
    start_mode_app worker RAPIRA_WORKER_COUNT=1 RAPIRA_MAX_REQUESTS=2

    # Rapira adds up to half of the number, so the fourth request reaches an application booted again
    local first fourth
    first="$(worker_header /site/index)"
    http_get /site/index >/dev/null
    http_get /site/index >/dev/null
    fourth="$(worker_header /site/index)"

    assert_not_contains "${fourth% *}" "${first% *}"
}

@test "classic mode: a worker script answers 500, because Rapira\\handle_request() needs the worker mode" {
    prepare_mode_app worker

    start_app

    assert_equal 500 "$(http_status /site/index)"
}

#------------------------------------------------------------------------------
# Health
#------------------------------------------------------------------------------

@test "reports healthy to Docker, asking Rapira's readiness probe, which only the container itself reaches" {
    start_app

    wait_for_docker_health healthy
    run -0 docker exec "$APP" healthcheck
    assert_json "$(http_get /readyz)" '.fixture == "ok" and .uri == "/readyz"'
}

@test "reports healthy to Docker within three seconds of serving, because it probes every second while starting" {
    start_app

    assert_less_than "$(milliseconds_until_docker_healthy)" 3000 "Milliseconds from serving to healthy"
}

@test "serves the probes on the loopback address RAPIRA_STATUS_ADDRESS names" {
    start_app RAPIRA_STATUS_ADDRESS=127.0.0.1:9180

    run -0 docker exec "$APP" healthcheck
    assert_equal open "$(listening 9180)" "Port 9180"
    assert_equal closed "$(listening 2114)" "Port 2114"
}

@test "fails the healthcheck, and says why, when Rapira does not run" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" sleep 60 >/dev/null

    run -1 docker exec "$CONTAINER" healthcheck

    assert_contains "$output" "Rapira's probes do not accept connections on 127.0.0.1:2114"
}

#------------------------------------------------------------------------------
# Users and privileges
#------------------------------------------------------------------------------

@test "runs Rapira as www-data by default, and as any --user UID:GID, storing PHP sessions in /run/yii2/sessions" {
    local sessions='.session == {started: true, written: true, save_path: "/run/yii2/sessions"}'
    prepare_app

    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    assert_equal "$(lines 'rapira 33' 'tini 33' 'yii2-rapira 33')" "$(server_users)"
    assert_json "$(http_get /site/index)" '.uid == 33'
    assert_json "$(http_get '/site/index?session=1')" "$sessions"

    start_container --user "${OTHER_UID}:${OTHER_UID}" --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    run -2 docker exec "$APP" getent passwd "$OTHER_UID"
    assert_equal "$(lines "rapira ${OTHER_UID}" "tini ${OTHER_UID}" "yii2-rapira ${OTHER_UID}")" "$(server_users)"
    assert_json "$(http_get '/site/index?session=1')" "$sessions"
}

@test "starts as root with --user root and runs Rapira as www-data, storing PHP sessions in /run/yii2/sessions" {
    prepare_app

    start_container --user root --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    assert_equal "$(lines 'rapira 33' 'tini 0' 'yii2-rapira 33')" "$(server_users)"
    assert_json "$(http_get /site/index)" '.uid == 33'
    assert_json "$(http_get '/site/index?session=1')" \
        '.session == {started: true, written: true, save_path: "/run/yii2/sessions"}'
}

@test "writes its configuration file as root in root mode, where www-data cannot change it" {
    prepare_app

    start_container --user root --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    assert_equal "$(lines 'root 755' 'root 644')" \
        "$(docker exec "$APP" stat --format '%U %a' /run/yii2/rapira /run/yii2/rapira/rapira.toml)"
}

@test "serves read-only as any user, logging no error, without capabilities and with no-new-privileges when not root" {
    prepare_app

    # The image's own user www-data (no --user) and any user id, which need no capability
    local user
    for user in "" "${OTHER_UID}:${OTHER_UID}"; do
        start_container ${user:+--user "$user"} --volume "${APP_DIR}:/app:ro,Z" --read-only --tmpfs /tmp \
            --tmpfs /run/yii2:mode=1777 --cap-drop ALL --security-opt no-new-privileges SKIP_COMPOSER_INSTALL=true

        assert_json "$(http_get /site/index)" '.fixture == "ok"'
        assert_equal "" "$(container_stderr | grep -F '"level":"ERROR"' || true)" \
            "Error lines as ${user:-www-data}"
    done

    # Root, which needs its capabilities to hand Rapira to www-data
    start_container --user root --volume "${APP_DIR}:/app:ro,Z" --read-only --tmpfs /tmp \
        --tmpfs /run/yii2:mode=1777 SKIP_COMPOSER_INSTALL=true

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .uid == 33'
    assert_equal "" "$(container_stderr | grep -F '"level":"ERROR"' || true)" "Error lines as root"
}

#------------------------------------------------------------------------------
# Configuration
#------------------------------------------------------------------------------

@test "writes a configuration file for an application without one, and says so" {
    start_app

    assert_contains "$(container_stderr)" \
        "Rapira configuration: /run/yii2/rapira/rapira.toml (written by the entrypoint"
}

@test "uses the application's rapira.toml as it is, and says that the variables do not reach it" {
    write_app_config "$(own_config 9999)"

    start_serving_on 9999

    assert_equal closed "$(listening 8080)" "Port 8080"
    run -0 docker exec "$APP" healthcheck
    assert_contains "$(container_stderr)" "Rapira configuration: /app/rapira.toml (the application's), used as it is"
    assert_not_contains "$(container_stderr)" "WARNING"
}

@test "warns about a rapira.toml without the probes, and the healthcheck says why it fails" {
    write_app_config "$(own_config 8080 | sed '/observability/,$d')"

    start_serving_on 8080

    assert_contains "$(container_stderr)" "/app/rapira.toml has no [observability.probes] table"
    assert_contains "$(container_stderr)" 'Remedy: add the tables [observability], with listen = "127.0.0.1:2114"'
    run -1 docker exec "$APP" healthcheck
    assert_contains "$output" "does not serve [observability.probes] on RAPIRA_STATUS_ADDRESS"
}

@test "accepts the default port of RAPIRA_HTTP_PORT in RAPIRA_STATUS_ADDRESS with a rapira.toml that serves another" {
    write_app_config "$(own_config 9999 | sed 's/127\.0\.0\.1:2114/127.0.0.1:8080/')"

    start_without_waiting 9999 RAPIRA_STATUS_ADDRESS=127.0.0.1:8080
    wait_until_ready

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
}

@test "warns about a rapira.toml that serves HTTP on a loopback address, which a published port does not reach" {
    write_app_config "$(own_config 8080 | sed 's/0\.0\.0\.0:8080/127.0.0.1:8080/')"

    start_without_waiting 8080
    wait_until_ready

    assert_contains "$(container_stderr)" "/app/rapira.toml serves HTTP on 127.0.0.1:8080, a loopback address"
    assert_contains "$(container_stderr)" 'Remedy: set listen = "0.0.0.0:8080" in the [http] table'
}

@test "warns about a rapira.toml that logs at the level error, which hides PHP warnings" {
    write_app_config "$(own_config 8080 | sed '/log.targets/,$d')"

    start_serving_on 8080

    assert_contains "$(container_stderr)" "/app/rapira.toml logs at the level error"
    assert_contains "$(container_stderr)" 'Remedy: add the table [log.targets] with php = "debug"'
}

@test "warns about a rapira.toml whose own stop deadline comes too close to RAPIRA_STOP_TIMEOUT" {
    write_app_config "$(own_config 8080)"$'\n[server]\nstop_timeout_secs = 12'

    start_serving_on 8080

    assert_contains "$(container_stderr)" "stops Rapira after 12 seconds (server.stop_timeout_secs)"
    assert_contains "$(container_stderr)" "Remedy: set stop_timeout_secs = 17 or more in the [server] table"
}

@test "uses the file RAPIRA_CONFIG names, and refuses to start when it names no file" {
    write_app_config "$(own_config 8080)" config/server.toml

    start_app RAPIRA_CONFIG=config/server.toml

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_contains "$(container_stderr)" "Rapira configuration: /app/config/server.toml (RAPIRA_CONFIG)"

    run -1 run_app RAPIRA_CONFIG=config/missing.toml
    assert_contains "$output" "RAPIRA_CONFIG names no readable file: /app/config/missing.toml"
    assert_contains "$output" "Remedy:"
}

@test "keeps the defaults of its variables when they are removed from the container environment" {
    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    local -a names=(RAPIRA_HTTP_PORT RAPIRA_STATUS_ADDRESS RAPIRA_MODE RAPIRA_WORKER_COUNT RAPIRA_MAX_REQUESTS
        RAPIRA_STOP_TIMEOUT RAPIRA_LOG_LEVEL RAPIRA_CONFIG PHP_MEMORY_LIMIT PHP_DISPLAY_ERRORS PHP_ERROR_REPORTING
        PHP_MAX_EXECUTION_TIME PHP_DISABLE_FUNCTIONS)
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
    assert_contains "$log" 'port 8080 (RAPIRA_HTTP_PORT), probes on 127.0.0.1:2114 (RAPIRA_STATUS_ADDRESS)'
    assert_contains "$log" 'Mode: classic (RAPIRA_MODE)'
    assert_contains "$log" 'requests in flight get up to 7 seconds (RAPIRA_STOP_TIMEOUT)'
}

@test "restores the defaults of the image environment, the values it writes into the configuration file" {
    # The defaults the entrypoint restores must be those of the image, so the two cannot drift apart
    local environment name expected
    environment="$(docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$IMAGE")"
    for name in RAPIRA_HTTP_PORT RAPIRA_STATUS_ADDRESS RAPIRA_MODE RAPIRA_MAX_REQUESTS RAPIRA_STOP_TIMEOUT \
        RAPIRA_LOG_LEVEL; do
        if ! grep -q "^${name}=" <<<"$environment"; then
            printf 'The image environment does not set %s.\n' "$name" >&2
            return 1
        fi
        expected="$(sed -n "s/^${name}=//p" <<<"$environment")"

        run -0 run_container "${name}=" -- bash -c "printf 'value=[%s]\n' \"\${${name}}\""

        assert_equal "value=[${expected}]" "$(grep -E '^value=\[' <<<"$output")" "Restored ${name}"
    done
}

@test "refuses an invalid port, status address, mode, worker count, restart count, stop bound or log level" {
    prepare_app

    local setting
    for setting in RAPIRA_HTTP_PORT=0 RAPIRA_HTTP_PORT=70000 RAPIRA_HTTP_PORT=:8080 \
        RAPIRA_STATUS_ADDRESS=0.0.0.0:2114 RAPIRA_STATUS_ADDRESS=127.0.0.1:8080 RAPIRA_STATUS_ADDRESS=localhost:2114 \
        RAPIRA_MODE=fast RAPIRA_WORKER_COUNT=0 RAPIRA_WORKER_COUNT=two RAPIRA_MAX_REQUESTS=-1 RAPIRA_STOP_TIMEOUT=7s \
        RAPIRA_STOP_TIMEOUT=86400 'RAPIRA_LOG_LEVEL=info"'; do
        run -1 run_app "$setting"

        assert_contains "$output" "${setting%%=*}"
        assert_contains "$output" "Remedy:"
    done
}

@test "runs the startup hooks of /etc/entrypoint.d without arguments before Rapira starts" {
    local hooks="${BATS_TEST_TMPDIR}/hooks"
    mkdir -p "$hooks"
    printf '%s\n' 'running="$(cat /proc/[0-9]*/comm 2>/dev/null | grep -c "^rapira$")"' \
        'echo "hook arguments: [$*] rapira running: ${running}" >/tmp/hooks.log' >"${hooks}/10-record.sh"
    chmod -R a+rX "$hooks"

    start_app --volume "${hooks}:/etc/entrypoint.d:ro,Z"

    assert_equal "hook arguments: [] rapira running: 0" "$(docker exec "$APP" cat /tmp/hooks.log)"
}

#------------------------------------------------------------------------------
# PHP
#------------------------------------------------------------------------------

@test "names its Rapira version and upstream image in labels, the version of the rapira it ships" {
    local version
    version="$(image_label io.github.yii2-extensions.rapira.version)"

    run -0 run_in_image rapira --version

    assert_equal "rapira ${version}" "$output"
    assert_equal "ghcr.io/rapira-rs/rapira:${version}-php${IMAGE_PHP_VERSION}-trixie" \
        "$(image_label org.opencontainers.image.base.name)"
}

@test "loads no extension that only the upstream image adds" {
    run -0 run_in_image php -r 'echo implode(" ", array_filter(["igbinary", "pgsql"], "extension_loaded"));'

    assert_equal "" "$output"
}

@test "runs a thread-safe PHP, and starts without a warning" {
    run -0 run_in_image php -r 'echo PHP_ZTS ? "zts" : "nts";'
    assert_equal zts "$output"

    start_app
    assert_equal "" "$(container_stderr | grep -E '"level":"(WARN|ERROR)"' || true)" "Warnings at start"
}

@test "writes the PHP errors of requests to the log as JSON lines, not into the answer" {
    start_app
    local body
    body="$(http_get '/site/index?warn=marker-1')"

    assert_json "$body" '.fixture == "ok"'
    assert_not_contains "$body" "fixture warning"
    wait_for_stderr 'fixture warning marker-1'
    assert_contains "$(container_stderr | grep -F 'fixture warning marker-1')" '"target":"php"'
}

@test "logs every PHP error that PHP_ERROR_REPORTING allows, whatever RAPIRA_LOG_LEVEL says" {
    prepare_app
    printf '%s\n' '<?php' 'trigger_error("fixture notice", E_USER_NOTICE);' \
        'trigger_error("fixture deprecation", E_USER_DEPRECATED);' >"${APP_DIR}/public/index.php"

    start_app RAPIRA_LOG_LEVEL=error PHP_ERROR_REPORTING=E_ALL
    http_get / >/dev/null

    wait_for_stderr 'fixture notice'
    wait_for_stderr 'fixture deprecation'
    assert_not_contains "$(container_stderr)" '"target":"rapira"'
}

@test "applies the PHP settings of the requests to Rapira only, and keeps the variant's on the command line" {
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

@test "runs Rapira under tini, declares SIGTERM as its stop signal and probes its health every second at start" {
    start_app

    assert_equal tini "$(docker exec "$APP" cat /proc/1/comm)"
    assert_equal SIGTERM "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
    assert_equal "40s 1s" "$(docker image inspect \
        --format '{{.Config.Healthcheck.StartPeriod}} {{.Config.Healthcheck.StartInterval}}' "$IMAGE")"
}

@test "stops cleanly within the 10-second grace period of docker stop" {
    start_app

    local started
    started="$(date +%s%N)"
    docker stop "$APP" >/dev/null

    assert_equal 0 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code after docker stop"
    assert_less_than "$(milliseconds_until_exit "$APP" "$started")" 9000 "Milliseconds until the exit"
}

@test "lets a request in flight finish before it stops, in each privilege mode and in every mode" {
    # The image's own user www-data (no --user), any user id, and root; each mode of Rapira
    local user mode
    for mode in classic worker dispatcher; do
        make_app "${BATS_TEST_TMPDIR}/${mode}" "$mode"
        for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
            start_container ${user:+--user "$user"} --volume "${BATS_TEST_TMPDIR}/${mode}:/app:ro,Z" \
                RAPIRA_MODE="$mode" RAPIRA_WORKER_COUNT=2 SKIP_COMPOSER_INSTALL=true

            # Three seconds of computing, which a signal cannot cut short
            stop_during_slow_request_timed 3 busy

            assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
            assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}, ${mode}"
            assert_less_than "$EXIT_MILLISECONDS" 9000 "Milliseconds until the exit as ${user:-www-data}, ${mode}"
        done
    done
}

@test "lets a request that ends just before RAPIRA_STOP_TIMEOUT finish, and exits with 0" {
    prepare_mode_app classic
    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    # Five seconds of computing, two less than the seven a stop may take by default
    stop_during_slow_request 5 busy

    assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 5'
    assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop"
}

@test "cuts a request that outlasts RAPIRA_STOP_TIMEOUT, says so and exits with 143, in each privilege mode" {
    # The image's own user www-data (no --user), any user id, and root; each mode of Rapira
    local user mode
    for mode in classic worker dispatcher; do
        make_app "${BATS_TEST_TMPDIR}/${mode}" "$mode"
        for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
            start_container ${user:+--user "$user"} --volume "${BATS_TEST_TMPDIR}/${mode}:/app:ro,Z" \
                RAPIRA_MODE="$mode" RAPIRA_WORKER_COUNT=2 SKIP_COMPOSER_INSTALL=true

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
                "Rapira was still running 7 seconds after the stop signal (RAPIRA_STOP_TIMEOUT)"
        done
    done
}

@test "waits for a running request with RAPIRA_STOP_TIMEOUT=0, until docker stop kills it" {
    prepare_mode_app classic
    start_container --volume "${APP_DIR}:/app:ro,Z" RAPIRA_STOP_TIMEOUT=0 SKIP_COMPOSER_INSTALL=true

    # Twenty seconds of computing, longer than the 10-second grace period of docker stop
    stop_during_slow_request 20 busy

    assert_equal "" "$REQUEST_BODY" "Answer to the request the runtime killed"
    # 52 (no answer) or 56 (connection reset), whichever the port proxy of the host makes of the cut; never 28, the
    # deadline of the client itself
    assert_contains " 52 56 " " ${REQUEST_STATUS} "
    assert_equal 137 "$STOP_EXIT_CODE" "Exit code after docker stop"
}

@test "cuts a running request at once on a second stop signal, and exits with 143" {
    prepare_mode_app classic
    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    start_slow_request 20 busy

    docker kill --signal TERM "$APP" >/dev/null
    wait_for_stderr '"message":"stopping server"'
    docker kill --signal TERM "$APP" >/dev/null

    assert_equal 143 "$(timeout 20 docker wait "$APP")" "Exit code after the second signal"
    finish_slow_request
    assert_equal "" "$REQUEST_BODY" "Answer to the cut request"
    assert_not_contains "$(container_stderr)" "Rapira was still running"
}

@test "runs Rapira in a session of its own, so the Ctrl+C of a terminal reaches it once, through yii2-rapira" {
    start_app --tty

    # A second SIGINT, the terminal's own beside the one yii2-rapira passes on, would cut the requests in flight
    local processes
    processes="$(docker top "$APP" -o pid,sid,comm)"
    assert_equal "$(awk '$3 == "rapira" { print $1 }' <<<"$processes")" \
        "$(awk '$3 == "rapira" { print $2 }' <<<"$processes")" "Session of Rapira"
}

@test "runs a one-off command under tini, without the stop bound of Rapira, so SIGTERM ends it at once" {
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

    local started
    started="$(date +%s%N)"
    docker stop "$CONTAINER" >/dev/null

    assert_equal 143 "$(docker inspect --format '{{.State.ExitCode}}' "$CONTAINER")" "Exit code after docker stop"
    assert_less_than "$(milliseconds_until_exit "$CONTAINER" "$started")" 3000 "Milliseconds until the exit"
}
