#!/usr/bin/env bats
# shellcheck disable=SC2016 # configuration, hook and PHP code in single quotes, expanded inside the container
# The road-runner flavor: RoadRunner serving HTTP on port 8080 through PHP worker processes.
# docs/road-runner.md; docs/stopping.md "Health checks" and "road-runner"; docs/users.md.
#
# The application is the fixture with tests/road-runner/worker.php as its public/index.php, the entry script the
# image's RoadRunner configuration runs, and the Composer packages of a RoadRunner worker (tests/road-runner/
# composer.json) in its vendor/. Those packages are installed once per run, by the image's own Composer, so this file
# needs network access to Packagist.

load helpers

# Installs the worker packages once for the whole file, as the host user, into a directory that every test copies;
# prints Composer's output when it fails.
setup_file() {
    if [[ "$IMAGE_FLAVOR" != road-runner ]]; then
        return 0
    fi
    local log="${BATS_FILE_TMPDIR}/composer.log"
    mkdir -p "${BATS_FILE_TMPDIR}/worker"
    cp "${BATS_TEST_DIRNAME}/road-runner/composer.json" "${BATS_FILE_TMPDIR}/worker/"
    if ! docker run --rm --pull never --name "image-contract-${CONTRACT_RUN_ID}-road-runner-packages" \
        --label "image-contract.run=${CONTRACT_RUN_ID}" --user "$(id -u):$(id -g)" \
        --volume "${BATS_FILE_TMPDIR}/worker:/worker:Z" --workdir /worker --entrypoint composer "$IMAGE" \
        install --no-interaction --no-progress --prefer-dist --optimize-autoloader >"$log" 2>&1; then
        printf 'Cannot install the packages of the RoadRunner worker:\n' >&2
        cat "$log" >&2
        return 1
    fi
}

# Every test of this file checks the HTTP contract of RoadRunner, which only the road-runner flavor serves.
setup() {
    only_for_flavors road-runner
}

# Usage: prepare_worker_app
# Copies the fixture like prepare_app, with the RoadRunner worker as public/index.php and its packages in vendor/.
prepare_worker_app() {
    prepare_app
    if [[ ! -d "${APP_DIR}/vendor" ]]; then
        cp "${BATS_TEST_DIRNAME}/road-runner/worker.php" "${APP_DIR}/public/index.php"
        cp -R "${BATS_FILE_TMPDIR}/worker/vendor" "${APP_DIR}/vendor"
        chmod -R a+rX "$APP_DIR"
    fi
}

# Usage: start_worker_app [NAME=value | docker run option]...
# Starts the image like start_app with the worker application and waits until it is healthy.
start_worker_app() {
    prepare_worker_app
    start_app "$@"
}

# Usage: write_app_config <YAML>
# Writes the application's own .rr.yaml, readable by every user.
write_app_config() {
    prepare_worker_app
    printf '%s\n' "$1" >"${APP_DIR}/.rr.yaml"
    chmod a+r "${APP_DIR}/.rr.yaml"
}

# The application's .rr.yaml that docs/road-runner.md recommends: every value the image depends on read from its
# variables. FIXTURE_CONFIG tells the worker which file RoadRunner read.
recommended_config() {
    printf '%s\n' \
        'version: "3"' \
        'rpc:' \
        '  listen: "${ROADRUNNER_RPC_ADDRESS}"' \
        'server:' \
        '  command: "php -f ${APP_PUBLIC_DIR}/index.php"' \
        '  relay: pipes' \
        "  env:" \
        "    FIXTURE_CONFIG: $1" \
        'http:' \
        '  address: "${ROADRUNNER_HTTP_ADDRESS}"' \
        '  middleware: [static, compression]' \
        '  static:' \
        '    dir: "${APP_PUBLIC_DIR}"' \
        '    forbid: [".php", ".htaccess"]' \
        '  pool:' \
        '    num_workers: 2' \
        'status:' \
        '  address: "${ROADRUNNER_STATUS_ADDRESS}"' \
        'endure:' \
        '  grace_period: "${ROADRUNNER_GRACE_PERIOD}s"' \
        'logs:' \
        '  mode: "${ROADRUNNER_LOG_MODE}"' \
        '  level: info'
}

# Prints "<program> <uid>" for tini, yii2-roadrunner, RoadRunner and its PHP workers in APP, one line per distinct pair,
# sorted. Processes that Docker starts for the healthcheck or `docker exec` are left out.
server_users() {
    docker top "$APP" -o pid,uid,comm | awk 'NR > 1 && $3 ~ /^(tini|yii2-roadrunner|rr|php)$/ { print $3, $2 }' |
        sort -u
}

# Usage: start_serving_on <port>
# Starts the image like start_app, as the host user with the application mounted at /app, without waiting for its
# health check: publishes the container port on loopback, sets APP and HTTP_URL, and waits up to 30 seconds until the
# application answers there.
# shellcheck disable=SC2034 # the tests read the variables it sets
start_serving_on() {
    local deadline=$((SECONDS + 30))
    new_container
    APP="$CONTAINER"
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" --publish "127.0.0.1::$1" "$IMAGE" >/dev/null
    HTTP_URL="http://$(docker port "$APP" "$1/tcp" | head -n 1)"
    HTTPS_URL=""
    until [[ "$(http_status /site/index)" == 200 ]]; do
        if ((SECONDS >= deadline)); then
            printf 'Nothing answered on port %s within 30 seconds.\n' "$1" >&2
            return 1
        fi
        sleep 0.25
    done
}

@test "serves the application from /app on port 8080 through a RoadRunner worker, as the --user" {
    start_worker_app

    assert_json "$(http_get /site/index?page=1)" '.fixture == "ok" and .uri == "/site/index?page=1"
        and .method == "GET" and .uid == '"$(id -u)"' and .cwd == "/app"'
    assert_equal "8080/tcp" \
        "$(docker image inspect --format '{{range $port, $_ := .Config.ExposedPorts}}{{$port}}{{end}}' "$IMAGE")"
}

@test "passes YII_ENV and YII_DEBUG of the container to the workers" {
    start_worker_app YII_ENV=dev YII_DEBUG=1

    assert_json "$(http_get /site/index)" '.env.YII_ENV == "dev" and .env.YII_DEBUG == "1"'
}

@test "serves the files of public/ itself, and passes .php and .htaccess paths to the worker instead of their source" {
    prepare_worker_app
    printf 'body { color: red; }\n' >"${APP_DIR}/public/site.css"
    chmod a+r "${APP_DIR}/public/site.css"

    start_worker_app

    assert_equal 'body { color: red; }' "$(http_get /site.css)"
    assert_json "$(http_get /responses.php)" '.fixture == "ok" and .uri == "/responses.php"'
    assert_json "$(http_get /.htaccess)" '.fixture == "ok" and .uri == "/.htaccess"'
}

@test "compresses what the workers answer with Zstandard, Brotli or gzip, as the client accepts, not the files of public/" {
    local encoding

    prepare_worker_app
    head -c 4000 /dev/zero | tr '\0' 'a' >"${APP_DIR}/public/large.css"
    chmod a+r "${APP_DIR}/public/large.css"

    start_worker_app

    for encoding in zstd br gzip; do
        assert_equal "$encoding" \
            "$(header_values Content-Encoding "$(http_headers /site/index --header "Accept-Encoding: ${encoding}")")" \
            "Content-Encoding of a worker's answer for Accept-Encoding: ${encoding}"
    done
    assert_equal "" \
        "$(header_values Content-Encoding "$(http_headers /large.css --header 'Accept-Encoding: zstd, br, gzip')")" \
        "Content-Encoding of a file of public/"
}

@test "loads the sockets extension, which the Composer packages of a RoadRunner worker require" {
    run -0 run_in_image php -r 'echo extension_loaded("sockets") ? "loaded" : "missing";'

    assert_equal loaded "$output"
}

@test "names its RoadRunner version in a label, the version of the rr it ships" {
    local version
    version="$(image_label io.github.yii2-extensions.roadrunner.version)"

    run -0 run_in_image rr --version

    assert_contains "$output" "rr version ${version} "
}

@test "runs the workers with OPcache and with PHP errors logged on standard error, never displayed" {
    start_worker_app

    assert_json "$(http_get /site/index)" '.opcache == true and .ini["opcache.enable_cli"] == "1"
        and .ini.display_errors == "0" and .ini.log_errors == "1"'
}

@test "dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to the workers and docker exec" {
    only_with_xdebug
    start_worker_app PHP_XDEBUG_START_WITH_REQUEST=trigger PHP_XDEBUG_CONNECT_TIMEOUT_MS=50

    assert_json "$(http_get /site/index)" '.ini["xdebug.start_with_request"] == "trigger"
        and .ini["xdebug.connect_timeout_ms"] == "50"'
    run -0 docker exec "$APP" php -r 'echo ini_get("xdebug.start_with_request"), " ", ini_get("xdebug.connect_timeout_ms");'
    assert_equal "trigger 50" "$output" "docker exec"
}

@test "keeps serving when the application raises a PHP warning before its worker starts, and logs the warning" {
    # Printed on standard output, the warning would end the worker and RoadRunner with it
    start_worker_app FIXTURE_BOOT_WARNING=1

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    wait_for_stderr "fixture boot warning"
}

@test "reads the PHP settings of the requests in its workers, and keeps their errors on standard error, once" {
    # PHP_DISPLAY_ERRORS=1 would display on standard output, the protocol of the workers
    start_worker_app PHP_DISPLAY_ERRORS=1 PHP_MEMORY_LIMIT=192M FIXTURE_BOOT_WARNING=1

    assert_json "$(http_get '/site/index?warn=marker-once')" '.fixture == "ok" and .ini.display_errors == "0"
        and .ini.log_errors == "1" and .ini.memory_limit == "192M" and .ini.max_input_vars == "1000"
        and .ini["session.save_path"] == "/run/yii2/sessions"
        and .ini.disable_functions == "exec,passthru,shell_exec,system,proc_open,popen"'
    wait_for_stderr 'fixture warning marker-once'
    sleep 1
    # Counted by its header: with Xdebug the stack trace of the warning names its message again
    assert_equal 1 "$(container_stderr | grep -o 'PHP Warning: *fixture warning marker-once' | wc -l)" \
        "Times one warning is logged"
}

@test "writes a log line per request and the PHP errors of requests to standard error" {
    start_worker_app
    http_get '/site/index?warn=marker-1' >/dev/null

    wait_for_stderr '"URI":"/site/index?warn=marker-1"'
    wait_for_stderr 'fixture warning marker-1'
    assert_equal "" "$(container_stdout | grep -F marker-1 || true)" "Request lines on standard output"
}

@test "reports healthy to Docker once a worker is ready, asking RoadRunner's status plugin" {
    start_worker_app

    wait_for_docker_health healthy
    run -0 docker exec "$APP" healthcheck
}

@test "reports healthy to Docker within three seconds of serving, because it probes every second while starting" {
    start_worker_app

    assert_less_than "$(milliseconds_until_docker_healthy)" 3000 "Milliseconds from serving to healthy"
}

@test "asks RoadRunner's status plugin for HEALTHCHECK_PATH, and fails when the plugin does not serve it" {
    start_worker_app 'HEALTHCHECK_PATH=/ready?plugin=http'

    run -0 docker exec "$APP" healthcheck
    assert_contains "$(container_stderr)" "the health check asks the status plugin for /ready?plugin=http"

    run -1 docker exec --env HEALTHCHECK_PATH=/not-served "$APP" healthcheck
    assert_contains "$output" "RoadRunner's status plugin answered"
    assert_contains "$output" "for /not-served"
}

@test "fails the healthcheck, and says why, when RoadRunner does not run" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" sleep 60 >/dev/null

    run -1 docker exec "$CONTAINER" healthcheck

    assert_contains "$output" "RoadRunner's status plugin does not accept connections on 127.0.0.1:2114"
}

@test "fails the healthcheck while no worker can start, and passes it again once one can" {
    start_worker_app

    # From now on a new worker fails at boot; end the running ones, which RoadRunner then tries to replace
    docker exec "$APP" bash -c 'touch /tmp/fixture-worker-fails
        for process in /proc/[0-9]*; do
            if [[ "$(tr "\0" " " <"${process}/cmdline" 2>/dev/null)" == "php -f public/index.php"* ]]; then
                kill -KILL "${process#/proc/}"
            fi
        done'

    local deadline=$((SECONDS + 10))
    until ! docker exec "$APP" healthcheck >/dev/null 2>&1; do
        if ((SECONDS >= deadline)); then
            printf 'The healthcheck still passed 10 seconds after the workers ended.\n' >&2
            return 1
        fi
        sleep 0.25
    done
    run -1 docker exec "$APP" healthcheck
    assert_contains "$output" "RoadRunner's status plugin answered 503 for /health?plugin=http"

    docker exec "$APP" rm /tmp/fixture-worker-fails
    wait_until_ready
}

@test "stops at startup, and says why, when its workers cannot start" {
    prepare_worker_app

    run -1 run_app FIXTURE_WORKER_FAILS=1

    assert_contains "$output" "fixture worker fails at boot"
}

@test "runs RoadRunner and its workers as www-data by default, and as any --user UID:GID" {
    prepare_worker_app

    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    assert_equal "$(lines 'php 33' 'rr 33' 'tini 33' 'yii2-roadrunner 33')" "$(server_users)"

    start_container --user "${OTHER_UID}:${OTHER_UID}" --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true
    run -2 docker exec "$APP" getent passwd "$OTHER_UID"
    assert_equal "$(lines "php ${OTHER_UID}" "rr ${OTHER_UID}" "tini ${OTHER_UID}" "yii2-roadrunner ${OTHER_UID}")" \
        "$(server_users)"
}

@test "starts as root with --user root and runs RoadRunner and its workers as www-data" {
    prepare_worker_app

    start_container --user root --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

    assert_equal "$(lines 'php 33' 'rr 33' 'tini 0' 'yii2-roadrunner 33')" "$(server_users)"
    assert_json "$(http_get /site/index)" '.uid == 33'
}

@test "serves with a read-only root filesystem, writing nothing outside the application but /tmp and /run/yii2" {
    start_worker_app --read-only --tmpfs /tmp --tmpfs /run/yii2:mode=1777

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
}

@test "runs the workers of a public directory whose name starts with a hyphen" {
    prepare_worker_app
    mv "${APP_DIR}/public" "${APP_DIR}/-public"

    start_app APP_PUBLIC_DIR=-public

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
}

@test "uses the image's configuration without a .rr.yaml, listening where ROADRUNNER_HTTP_ADDRESS says" {
    start_worker_app ROADRUNNER_HTTP_ADDRESS=0.0.0.0:8181

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .env.FIXTURE_CONFIG == false'
    assert_contains "$(container_stderr)" "RoadRunner configuration: /etc/rr.yaml (the image's"
}

@test "serves its RPC on port 6001 of the loopback address and logs JSON lines, the defaults of its variables" {
    start_worker_app
    http_get /site/index >/dev/null

    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/6001) 2>/dev/null && echo open || echo closed'
    assert_equal open "$output" "RPC port 6001"
    assert_contains "$(container_stderr)" '"logger":'
}

@test "serves its RPC where ROADRUNNER_RPC_ADDRESS says and logs in the mode ROADRUNNER_LOG_MODE names" {
    start_worker_app ROADRUNNER_RPC_ADDRESS=tcp://127.0.0.1:6002 ROADRUNNER_LOG_MODE=development
    http_get /site/index >/dev/null

    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/6002) 2>/dev/null && echo open || echo closed'
    assert_equal open "$output" "RPC port 6002"
    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/6001) 2>/dev/null && echo open || echo closed'
    assert_equal closed "$output" "RPC port 6001"
    assert_not_contains "$(container_stderr)" '"logger":'
}

@test "uses the application's .rr.yaml, which reads the image's variables, and logs which file it uses" {
    write_app_config "$(recommended_config application)"

    start_worker_app ROADRUNNER_HTTP_ADDRESS=0.0.0.0:8181 ROADRUNNER_STATUS_ADDRESS=127.0.0.1:2115

    assert_json "$(http_get /site/index)" '.env.FIXTURE_CONFIG == "application"'
    run -0 docker exec "$APP" healthcheck
    assert_contains "$(container_stderr)" "RoadRunner configuration: /app/.rr.yaml (the application's)"
    assert_not_contains "$(container_stderr)" "does not read"
}

@test "uses an application's .rr.yaml as it is: a hardcoded address stays, and the healthcheck says why it fails" {
    write_app_config "$(recommended_config hardcoded | sed -e 's/"${ROADRUNNER_HTTP_ADDRESS}"/0.0.0.0:9999/' \
        -e '/^status:/,/^  address/d')"
    start_serving_on 9999

    assert_json "$(http_get /site/index)" '.env.FIXTURE_CONFIG == "hardcoded"'
    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/8080) 2>/dev/null && echo open || echo closed'
    assert_equal closed "$output" "Port 8080"

    run -1 docker exec "$APP" healthcheck
    assert_contains "$output" 'does not set status.address to ${ROADRUNNER_STATUS_ADDRESS}'
    assert_contains "$(container_stderr)" \
        "/app/.rr.yaml does not read ROADRUNNER_HTTP_ADDRESS ROADRUNNER_STATUS_ADDRESS"
}

@test "uses the file ROADRUNNER_CONFIG names, and refuses to start when it names no file" {
    prepare_worker_app
    mkdir -p "${APP_DIR}/config"
    recommended_config custom >"${APP_DIR}/config/roadrunner.yaml"
    chmod -R a+rX "${APP_DIR}/config"

    start_worker_app ROADRUNNER_CONFIG=config/roadrunner.yaml

    assert_json "$(http_get /site/index)" '.env.FIXTURE_CONFIG == "custom"'

    run -1 run_app ROADRUNNER_CONFIG=config/missing.yaml
    assert_contains "$output" "ROADRUNNER_CONFIG names no readable file: /app/config/missing.yaml"
    assert_contains "$output" "Remedy:"
}

@test "keeps the defaults of its variables when they are removed from the container environment" {
    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    unset ROADRUNNER_HTTP_ADDRESS ROADRUNNER_STATUS_ADDRESS ROADRUNNER_RPC_ADDRESS ROADRUNNER_GRACE_PERIOD \
        ROADRUNNER_STOP_TIMEOUT ROADRUNNER_LOG_MODE HEALTHCHECK_PATH PHP_MEMORY_LIMIT PHP_LOG_ERRORS PHP_DISPLAY_ERRORS
    start_worker_app --env ROADRUNNER_HTTP_ADDRESS --env ROADRUNNER_STATUS_ADDRESS --env ROADRUNNER_RPC_ADDRESS \
        --env ROADRUNNER_GRACE_PERIOD --env ROADRUNNER_STOP_TIMEOUT --env ROADRUNNER_LOG_MODE --env HEALTHCHECK_PATH \
        --env PHP_MEMORY_LIMIT --env PHP_LOG_ERRORS --env PHP_DISPLAY_ERRORS

    # the HTTP server on port 8080, which the test publishes, and each other default by what it leaves behind
    assert_json "$(http_get /site/index)" '.fixture == "ok" and .ini.memory_limit == "256M" and .ini.log_errors == "1"'
    local log
    log="$(container_stderr)"
    assert_contains "$log" '${ROADRUNNER_HTTP_ADDRESS} (0.0.0.0:8080)'
    assert_contains "$log" '${ROADRUNNER_STATUS_ADDRESS} (127.0.0.1:2114)'
    assert_contains "$log" '${ROADRUNNER_GRACE_PERIOD} (5)'
    assert_contains "$log" 'requests in flight get up to 7 seconds (ROADRUNNER_STOP_TIMEOUT)'
    assert_contains "$log" 'asks the status plugin for /health?plugin=http'
    assert_contains "$log" '"logger":'
    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/2114) 2>/dev/null && echo open || echo closed'
    assert_equal open "$output" "Status port 2114"
    run docker exec "$APP" bash -c '(exec 3<>/dev/tcp/127.0.0.1/6001) 2>/dev/null && echo open || echo closed'
    assert_equal open "$output" "RPC port 6001"
}

@test "refuses an invalid address, grace period, log mode or HEALTHCHECK_PATH at startup, and names the remedy" {
    prepare_worker_app

    local setting
    for setting in ROADRUNNER_HTTP_ADDRESS=8080 'ROADRUNNER_HTTP_ADDRESS=0.0.0.0:$PORT' \
        ROADRUNNER_STATUS_ADDRESS=127.0.0.1:70000 ROADRUNNER_STATUS_ADDRESS=0.0.0.0:8080 \
        ROADRUNNER_RPC_ADDRESS=127.0.0.1:6001 ROADRUNNER_RPC_ADDRESS=tcp://127.0.0.1 \
        ROADRUNNER_RPC_ADDRESS=tcp://127.0.0.1:2114 ROADRUNNER_LOG_MODE=json; do
        run -1 run_app "$setting"

        assert_contains "$output" "${setting%%=*}"
        assert_contains "$output" "Remedy:"
    done
    for setting in 5s 0; do
        run -1 run_app ROADRUNNER_GRACE_PERIOD="$setting"

        assert_contains "$output" "ROADRUNNER_GRACE_PERIOD must be a positive number of seconds"
        assert_contains "$output" "Remedy:"
    done
    for setting in health '/health?plugin=http#x' '/health page'; do
        run -1 run_app HEALTHCHECK_PATH="$setting"

        assert_contains "$output" "HEALTHCHECK_PATH must be an absolute URL path with an optional query"
        assert_contains "$output" "Remedy:"
    done
}

@test "bounds a stop at ROADRUNNER_GRACE_PERIOD plus two seconds unless ROADRUNNER_STOP_TIMEOUT says otherwise" {
    prepare_worker_app

    run -0 run_app ROADRUNNER_GRACE_PERIOD=20 -- true
    assert_contains "$output" "requests in flight get up to 22 seconds (ROADRUNNER_STOP_TIMEOUT)"

    run -0 run_app ROADRUNNER_STOP_TIMEOUT= -- true
    assert_contains "$output" "requests in flight get up to 7 seconds (ROADRUNNER_STOP_TIMEOUT)"

    run -0 run_app ROADRUNNER_GRACE_PERIOD=20 ROADRUNNER_STOP_TIMEOUT=20 -- true
    assert_contains "$output" "requests in flight get up to 20 seconds (ROADRUNNER_STOP_TIMEOUT)"

    run -0 run_app ROADRUNNER_STOP_TIMEOUT=0 -- true
    assert_contains "$output" "RoadRunner waits for the requests in flight however long they take"
}

@test "refuses a ROADRUNNER_STOP_TIMEOUT that is not a number of seconds or shorter than ROADRUNNER_GRACE_PERIOD" {
    prepare_worker_app

    run -1 run_app ROADRUNNER_STOP_TIMEOUT=8s
    assert_contains "$output" "ROADRUNNER_STOP_TIMEOUT must be a number of seconds (got '8s')"
    assert_contains "$output" "Remedy:"

    run -1 run_app ROADRUNNER_GRACE_PERIOD=6 ROADRUNNER_STOP_TIMEOUT=5
    assert_contains "$output" "ROADRUNNER_STOP_TIMEOUT (5) must not be shorter than ROADRUNNER_GRACE_PERIOD (6)"
    assert_contains "$output" "Remedy:"
}

@test "derives the bound of the stop from the longest grace period it accepts" {
    start_worker_app ROADRUNNER_GRACE_PERIOD=9999

    assert_contains "$(container_stderr)" "requests in flight get up to 10001 seconds"
}

@test "runs the startup hooks of /etc/entrypoint.d without arguments before RoadRunner starts" {
    local hooks="${BATS_TEST_TMPDIR}/hooks"
    mkdir -p "$hooks"
    printf '%s\n' 'running="$(cat /proc/[0-9]*/comm 2>/dev/null | grep -c "^rr$")"' \
        'echo "hook arguments: [$*] rr running: ${running}" >/tmp/hooks.log' >"${hooks}/10-record.sh"
    chmod -R a+rX "$hooks"

    start_worker_app --volume "${hooks}:/etc/entrypoint.d:ro,Z"

    assert_equal "hook arguments: [] rr running: 0" "$(docker exec "$APP" cat /tmp/hooks.log)"
}

@test "runs RoadRunner under tini, declares SIGTERM as its stop signal and probes its health every second at start" {
    start_worker_app

    assert_equal tini "$(docker exec "$APP" cat /proc/1/comm)"
    assert_equal SIGTERM "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
    assert_equal "40s 1s" "$(docker image inspect \
        --format '{{.Config.Healthcheck.StartPeriod}} {{.Config.Healthcheck.StartInterval}}' "$IMAGE")"
}

@test "stops cleanly within the 10-second grace period of docker stop" {
    start_worker_app

    local started=$SECONDS
    docker stop "$APP" >/dev/null
    local took=$((SECONDS - started))

    assert_equal 0 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code after docker stop"
    assert_less_than "$took" 10 "Seconds docker stop took"
}

@test "lets a request in flight finish before it stops, within the grace period, in each privilege mode" {
    prepare_worker_app

    # The image's own user www-data (no --user), any user id, and root
    local user
    for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
        start_container ${user:+--user "$user"} --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

        # Three seconds of computing, which a signal cannot cut short
        stop_during_slow_request 3 busy

        assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 3'
        assert_equal 0 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}"
        assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took as ${user:-www-data}"
    done
}

@test "lets a request that outlasts ROADRUNNER_GRACE_PERIOD, not ROADRUNNER_STOP_TIMEOUT, finish, then exits with 1" {
    # A stop may take three seconds: the grace period plus two
    start_worker_app ROADRUNNER_GRACE_PERIOD=1

    # Two seconds of computing: RoadRunner does not end a running request when its grace period expires
    stop_during_slow_request 2 busy

    assert_json "$REQUEST_BODY" '.fixture == "ok" and .slept == 2'
    assert_equal 1 "$STOP_EXIT_CODE" "Exit code after docker stop"
    assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took"
}

@test "cuts a request that outlasts ROADRUNNER_STOP_TIMEOUT, says so and exits with 143, in each privilege mode" {
    prepare_worker_app

    # The image's own user www-data (no --user), any user id, and root
    local user
    for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
        start_container ${user:+--user "$user"} --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true

        # Twenty seconds of computing, the worst case: no signal cuts it short, and it outlasts the seven seconds a stop
        # may take by default
        stop_during_slow_request 20 busy

        assert_equal "" "$REQUEST_BODY" "Answer to the cut request as ${user:-www-data}"
        assert_equal 143 "$STOP_EXIT_CODE" "Exit code after docker stop as ${user:-www-data}"
        assert_less_than 6 "$STOP_SECONDS" "Seconds docker stop took as ${user:-www-data}"
        assert_less_than "$STOP_SECONDS" 10 "Seconds docker stop took as ${user:-www-data}"
        assert_contains "$(container_stderr)" \
            "RoadRunner was still running 7 seconds after the stop signal (ROADRUNNER_STOP_TIMEOUT)"
    done
}

@test "waits for a running request however long it takes with ROADRUNNER_STOP_TIMEOUT=0, until docker stop kills it" {
    prepare_worker_app
    start_container --volume "${APP_DIR}:/app:ro,Z" SKIP_COMPOSER_INSTALL=true ROADRUNNER_STOP_TIMEOUT=0

    # Twenty seconds of computing, longer than the 10-second grace period of docker stop
    stop_during_slow_request 20 busy

    assert_equal "" "$REQUEST_BODY" "Answer to the request the runtime killed"
    assert_equal 137 "$STOP_EXIT_CODE" "Exit code after docker stop"
}

@test "runs a one-off command under tini, without the stop bound of RoadRunner, so SIGTERM ends it at once" {
    new_container
    docker run --detach --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        "$IMAGE" sleep 60 >/dev/null

    # The entrypoint prepares the container first, then runs the command under tini
    local deadline=$((SECONDS + 10))
    until [[ "$(docker top "$CONTAINER" -o pid,comm | awk 'NR > 1 { print $2 }' | sort)" == "$(lines sleep tini)" ]]; do
        if ((SECONDS >= deadline)); then
            printf 'Not running sleep under tini alone within 10 seconds:\n%s\n' "$(docker top "$CONTAINER")" >&2
            return 1
        fi
        sleep 0.25
    done

    local started=$SECONDS
    docker stop "$CONTAINER" >/dev/null
    local took=$((SECONDS - started))

    assert_equal 143 "$(docker inspect --format '{{.State.ExitCode}}' "$CONTAINER")" "Exit code after docker stop"
    assert_less_than "$took" 3 "Seconds docker stop took"
}
